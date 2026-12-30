# frozen_string_literal: true

module Estate
  module Live
    # One league's scoreboard as ESPN's own page keeps it: a full copy to start
    # with, then patches. A patch names its game first ("s:40~l:46~e:401910209/
    # competitions/0/status/period"), then the way down to what changed.
    class Board
      def initialize(sport, doc)
        @sport = sport
        @events = Array(doc["events"]).to_h { |e| [e["uid"].to_s, e] }
        raise Lost, "no games in the first copy" if @events.empty? && !doc.key?("events")

        @rows = @events.transform_values { |e| row(e) }
      end

      # What just happened, from a game's situation: the sentence with whom it is
      # about, all from the one play, so nobody's face goes beside another's. Only
      # who ESPN lists, in its order: on a block that is the shooter, though the
      # sentence opens with the blocker. nil between plays.
      def self.play(now)
        play = now&.dig("lastPlay")
        text = play && play["text"].to_s.strip.presence or return

        { id: play["id"]&.to_s, text:, type: play.dig("type", "text")&.squish, value: play["scoreValue"].to_i, team: play.dig("team", "id")&.to_s,
          players: Array(play["athletesInvolved"]).filter_map do |a|
            { id: a["id"].to_s, name: a["displayName"] || a["fullName"], short: a["shortName"], team: a.dig("team", "id")&.to_s } if a["id"].present?
          end }
      end

      def rows = @rows.values.compact

      # Applies a message's patches and returns the games they changed. A patch
      # that doesn't fit means a message was missed: start over from a new copy.
      def apply(patches)
        touched = patches.filter_map do |patch|
          uid, *steps = Patch.steps(patch["path"])
          event = @events[uid]
          # Leagues, days and calendars are patched too, and aren't scores. A whole
          # game added or taken away waits for the next first copy; until then the
          # page has it from asking.
          next unless event && steps.any?

          Patch.apply(event, steps, patch)
          uid
        end
        touched.uniq.filter_map do |uid|
          fresh = row(@events[uid])
          @rows[uid] = fresh unless fresh == @rows[uid]
        end
      end

      private

      # What a score line needs, the same for every sport.
      def row(event)
        game = Array(event["competitions"]).first or return
        status = game["status"] || event["status"] || {}
        type = status["type"] || {}
        sides = Array(game["competitors"]).to_h { |c| [c["homeAway"], c] }
        return unless sides["home"] && sides["away"]

        { sport: @sport, id: event["id"].to_s, state: type["state"], name: type["name"], text: type["description"], detail: type["shortDetail"], completed: type["completed"] == true,
          clock: status["displayClock"], period: status["period"].to_i, home: side(sides["home"]), away: side(sides["away"]), last: last(game["situation"]), play: self.class.play(game["situation"]), situation: situation(game["situation"]) }
      end

      def last(now) = now&.dig("lastPlay", "text")&.strip.presence

      # Football's down, spot and ball. Between plays that have one (a kickoff, a
      # break) ESPN sends a down of 0 or less, or none.
      def situation(now)
        return unless now.present? && @sport == "nfl"

        down = now["down"].to_i.positive?
        { down: (now["shortDownDistanceText"] if down), spot: (now["possessionText"].presence if down), ball: now["possession"]&.to_i, redZone: down && now["isRedZone"] == true,
          timeouts: { home: now["homeTimeouts"], away: now["awayTimeouts"] }, last: last(now) }
      end

      def side(team) = { score: team["score"].to_s.to_i, lines: Array(team["linescores"]).map { _1["value"].to_i } }
    end
  end
end
