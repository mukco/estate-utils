# frozen_string_literal: true

require "websocket/driver"
require "net/http"

module Estate
  module Live
    # The live connection ESPN's own scoreboard page opens. Not documented, so
    # everything here expects it to change or go: whatever goes wrong raises, the
    # feed waits and tries again, and the pages carry on asking as they always did.
    class Espn
      HOST = URI("https://fastcast.semfs.engsvc.go.com/public/websockethost").freeze
      FEEDS = ".fastcast.semfs.engsvc.go.com".freeze
      COPIES = "fcast.espncdn.com".freeze
      BOARDS = { "scoreboard-basketball-nba" => "nba", "scoreboard-football-nfl" => "nfl" }.freeze
      GAMES = { "nba" => "gp-basketball-nba-", "nfl" => "gp-football-nfl-" }.freeze
      # One game out of step this often is left to asking until we connect again.
      TRIES = 3
      # It says something at least every thirty seconds, if only that it is there.
      QUIET = 75
      # A whole football week is a quarter of a megabyte. This shares its process
      # with every request, so nothing from outside gets to grow past this.
      LARGEST = 8.megabytes

      class Gone < StandardError; end

      FAILURES = [Gone, Lost, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, IOError, Net::ProtocolError, Net::HTTPBadResponse, JSON::ParserError, Zlib::Error].freeze

      attr_reader :url

      # Yields { sport:, rows:, whole: } for every first copy and every change to a
      # board, and { sport:, id:, game: } for one to a game in `games`, which is
      # asked about every turn (game: nil when we no longer follow it).
      # Returns when `stop` says so; raises one of FAILURES otherwise.
      def listen(stop:, games: -> { [] }, &heard)
        @heard = heard
        @boards = {}
        @games = {}
        @lost = Hash.new(0)
        @sid = nil
        address = JSON.parse(get(HOST))
        host, port = address["ip"].to_s, address["securePort"].to_i
        raise Gone, "an address that isn't ESPN's" unless host.end_with?(FEEDS) && port.positive?

        @url = "wss://#{host}:#{port}/FastcastService/pubsub/profiles/12000?TrafficManager-Token=#{address["token"]}"
        connect(host, port)
        @driver.start
        last = Time.current
        until stop.call
          follow(games.call) if @sid
          if @socket.pending.zero? && !@socket.to_io.wait_readable(1)
            raise Gone, "quiet for #{QUIET} seconds" if last < QUIET.seconds.ago
            next
          end
          @driver.parse(@socket.readpartial(64.kilobytes))
          last = Time.current
          raise @wrong if @wrong
        end
      ensure
        @socket&.close
      end

      # What the driver writes goes straight out.
      def write(bytes) = @socket.write(bytes)

      private

      def connect(host, port)
        tcp = Socket.tcp(host, port, connect_timeout: 8)
        tls = OpenSSL::SSL::SSLContext.new.tap(&:set_params)
        @socket = OpenSSL::SSL::SSLSocket.new(tcp, tls)
        @socket.sync_close = true
        @socket.hostname = host
        Timeout.timeout(8) { @socket.connect }
        @driver = WebSocket::Driver.client(self, max_length: LARGEST)
        @driver.on(:open) { say(op: "C") }
        @driver.on(:message) { |e| guard { message(JSON.parse(e.data)) } }
        @driver.on(:error) { |e| @wrong = Gone.new(e.message) }
        @driver.on(:close) { |e| @wrong = Gone.new("closed (#{e.code})") }
      end

      # Kept for the loop, which raises it once the driver is done with what it
      # was reading; anything else in that is left unread.
      def guard
        yield
      rescue *FAILURES => e
        @wrong = e
      end

      def say(**words) = @driver.text(words.to_json)

      def message(m)
        return if @wrong

        case m["op"]
        when "C"
          raise Gone, "refused (#{m["rc"]})" unless m["rc"] == 200

          @sid = m["sid"]
          BOARDS.each_key { |topic| say(op: "S", sid: @sid, tc: topic) }
        when "H"
          BOARDS.key?(m["tc"]) ? first_board(m) : of_game(m["tc"]) { |key| first_game(key, m) }
        when "P", "R"
          BOARDS.key?(m["tc"]) ? board_patches(m) : of_game(m["tc"]) { |key| game_patches(key, m) }
        end
      end

      def first_board(m)
        sport = BOARDS.fetch(m["tc"])
        @boards[sport] = Board.new(sport, copy(m))
        @heard.call(sport: sport, rows: @boards[sport].rows, whole: true)
      end

      def board_patches(m)
        sport = BOARDS.fetch(m["tc"])
        board = @boards[sport] or return
        changed = board.apply(list_in(m))
        @heard.call(sport: sport, rows: changed, whole: false) if changed.any?
      end

      def first_game(key, m)
        @games[key] = Whole.new(key.first, copy(m))
        @heard.call(sport: key.first, id: key.last, game: @games[key])
      end

      def game_patches(key, m)
        game = @games[key] or return
        @heard.call(sport: key.first, id: key.last, game: game) if game.apply(list_in(m))
      end

      # Starts and stops following games as pages open and close. One we have
      # asked for and not heard of yet is in @games as nil.
      def follow(wanted)
        (@games.keys - wanted).each do |key|
          say(op: "U", sid: @sid, tc: topic(key))
          @games.delete(key)
        end
        (wanted - @games.keys).each do |key|
          next if @lost[key] >= TRIES

          @games[key] = nil
          say(op: "S", sid: @sid, tc: topic(key))
        end
      end

      def topic(key) = "#{GAMES.fetch(key.first)}#{key.last}"

      # One game going wrong is no reason to lose every score: let go of it, and
      # the next turn asks for a new copy.
      def of_game(name)
        key = @games.keys.find { |k| topic(k) == name } or return
        yield key
      rescue *FAILURES => e
        @lost[key] += 1
        Live.warn("[Live] #{name}: #{e.class}: #{e.message}")
        say(op: "U", sid: @sid, tc: name)
        @games.delete(key)
        @heard.call(sport: key.first, id: key.last, game: nil)
      end

      def copy(m)
        from = URI(m["pl"].to_s)
        raise Gone, "a copy that isn't ESPN's" unless from.is_a?(URI::HTTPS) && from.host == COPIES

        JSON.parse(get(from))
      end

      def list_in(m)
        list = unpack(JSON.parse(m["pl"].to_s))
        list.is_a?(Array) ? list : []
      end

      # Longer lists come packed ("~c": 1), short ones as they are ("~c": 0).
      def unpack(body)
        return body unless body.is_a?(Hash)

        list = body["~c"].to_i.zero? ? body["pl"] : inflate(body["pl"].to_s.unpack1("m"))
        list.is_a?(String) ? JSON.parse(list) : list
      end

      def inflate(bytes)
        zip = Zlib::Inflate.new
        capped { |keep| zip.inflate(bytes) { |part| keep.call(part) } }
      ensure
        zip&.close
      end

      def get(uri)
        ask = Net::HTTP::Get.new(uri.request_uri, "Accept-Encoding" => "identity")
        Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 8) do |http|
          http.request(ask) do |res|
            raise Gone, "#{uri.host} answered #{res.code}" unless res.is_a?(Net::HTTPSuccess)

            return capped { |keep| res.read_body { |part| keep.call(part) } }
          end
        end
      end

      def capped
        whole = +""
        yield ->(part) { (whole << part).bytesize > LARGEST and raise Gone, "more than #{LARGEST} bytes" }
        whole.force_encoding(Encoding::UTF_8)
      end
    end
  end
end
