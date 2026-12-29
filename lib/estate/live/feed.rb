# frozen_string_literal: true

module Estate
  module Live
    # Listens to ESPN while somebody here is listening to us, on a thread of its
    # own in the one Puma process, and passes on what changes: scores to everyone,
    # and word that a game has moved on to the pages showing that game.
    class Feed
      STREAM = "live".freeze
      # A page that reloads, or a phone back from another app, finds it still on.
      LINGER = 60
      WAITS = [2, 5, 15, 30, 60, 120, 300].freeze
      # A game changes several times a second; a page is told this often at most.
      EVERY = 2
      # More games than are ever on at once; past it a page only asks.
      MOST = 40

      FIRST = Mutex.new

      def self.instance = FIRST.synchronize { @instance ||= new }

      def self.stream(sport, id) = "#{STREAM}:#{sport}:#{id}"

      def initialize(source: -> { Espn.new }, out: ->(to, news) { ActionCable.server.broadcast(to, news) })
        @source = source
        @out = out
        @lock = Mutex.new
        @listeners = 0
        @games = {}
        @watched = {}
        @wholes = {}
        @told = {}
        @untold = {}
      end

      # Another listener. Answers with every live game as it stands.
      def join
        @lock.synchronize do
          @listeners += 1
          @left = nil
          @thread = Thread.new { run } unless @thread&.alive?
          @games.values.select { _1[:state] == "in" }
        end
      end

      def leave
        @lock.synchronize do
          @listeners = [@listeners - 1, 0].max
          @left = now if @listeners.zero?
        end
      end

      # A page showing one game, on top of joining. Only a game ESPN's own board
      # has on now is followed, so nobody can make us ask for anything else.
      # False when there is no room.
      def watch(sport, id)
        @lock.synchronize do
          forget_unwatched
          next false if @watched.size >= MOST && !@watched.key?([sport, id])

          w = @watched[[sport, id]] ||= { pages: 0 }
          w[:pages] += 1
          w[:left] = nil
          true
        end
      end

      def unwatch(sport, id)
        @lock.synchronize do
          w = @watched[[sport, id]] or next
          w[:pages] -= 1
          w[:left] = now if w[:pages] < 1
        end
      end

      # The game in full as it stands, or nil when we don't have it.
      def whole(sport, id) = @lock.synchronize { @wholes[[sport, id]] }&.answer

      def done? = @lock.synchronize { over? }

      def run
        Thread.current.name = "live-feed"
        failed = 0
        until retire
          began = now
          begin
            @source.call.listen(stop: -> { done? }, games: -> { turn }) { |news| hear(**news) }
          rescue StandardError => e
            Live.report(e) unless Espn::FAILURES.any? { _1 === e }
            # What was heard is getting old: everyone goes back to asking.
            pages = forget
            pass_on(STREAM, { lost: true })
            pages.each { |key| pass_on(self.class.stream(*key), { lost: true }) }
            failed = now - began > 120 ? 1 : failed + 1
            Live.warn("[Live] #{e.class}: #{e.message}; again in #{WAITS[[failed, WAITS.size].min - 1]}s")
            rest(WAITS[[failed, WAITS.size].min - 1])
          end
        end
      end

      def hear(sport:, rows: nil, whole: false, id: nil, game: nil)
        return hear_game([sport, id], game) if id

        @lock.synchronize do
          @games.delete_if { |_, g| g[:sport] == sport } if whole
          rows.each { |g| @games["#{sport}:#{g[:id]}"] = g }
        end
        # Games to come and games long over are the page's own business; one that
        # has just ended is news.
        tell = whole ? rows.select { _1[:state] == "in" } : rows.reject { _1[:state] == "pre" }
        pass_on(STREAM, { games: tell }) if tell.any?
      end

      private

      def hear_game(key, game)
        @lock.synchronize { game ? @wholes[key] = game : @wholes.delete(key) }
        return @untold[key] = true if game

        @untold.delete(key)
        pass_on(self.class.stream(*key), { lost: true })
      end

      # Once a turn of the listening: tells pages what is due, and answers with
      # the games to follow.
      def turn
        @untold.keys.each do |key|
          next if now - @told.fetch(key, -EVERY) < EVERY

          @untold.delete(key)
          @told[key] = now
          pass_on(self.class.stream(*key), { moved: true })
        end
        @lock.synchronize do
          forget_unwatched
          keys = @watched.keys.select { |sport, id| @games.dig("#{sport}:#{id}", :state) == "in" || @wholes.key?([sport, id]) }
          @wholes.keep_if { |key, _| keys.include?(key) }
          keys
        end
      end

      def forget_unwatched = @watched.delete_if { |_, w| w[:left] && now - w[:left] > LINGER }

      # Answers with the games pages were showing, which have to be told.
      def forget
        @told.clear
        @untold.clear
        @lock.synchronize do
          @games = {}
          @wholes = {}
          @watched.keys
        end
      end

      # Outside the loop's own rescue: failing to say so mustn't end the loop.
      def pass_on(to, news)
        @out.call(to, news)
      rescue StandardError => e
        Live.report(e)
      end

      def over? = @listeners.zero? && !@left.nil? && now - @left > LINGER

      # Under the lock, so somebody joining just now either finds this thread
      # staying or starts another.
      def retire
        @lock.synchronize do
          next false unless over?

          @games = {}
          @wholes = {}
          @thread = nil
          true
        end
      end

      def rest(seconds)
        till = now + seconds
        sleep 0.5 until now > till || done?
      end

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
