# frozen_string_literal: true

module Estate
  module Live
    # One game in full, as ESPN's own game page keeps it: the same document its
    # summary endpoint answers with, except that plays, teams and players are kept
    # once under "entities" and pointed to. Patched on the feed's thread and read
    # on a request's, hence the lock.
    class Whole
      # What a page draws. Odds and tickets change all the time and aren't it.
      PARTS = %w[boxscore plays drives scoringPlays header winprobability entities].freeze
      KINDS = { "team" => "teams", "athlete" => "athletes" }.freeze

      def initialize(sport, doc)
        raise Lost, "not a game" unless doc.is_a?(Hash) && doc["header"].is_a?(Hash)

        @sport = sport
        @doc = doc
        @lock = Mutex.new
      end

      # Whether anything a page draws has changed.
      def apply(patches)
        @lock.synchronize do
          changed = patches.count do |patch|
            steps = Patch.steps(patch["path"])
            next if steps.empty?

            Patch.apply(@doc, steps, patch)
            PARTS.include?(steps.first)
          end
          @answer = nil if changed.positive?
          changed.positive?
        end
      end

      def answer = @lock.synchronize { @answer ||= Live.readers.fetch(@sport).call(summary) }

      private

      def summary
        entities = @doc["entities"] || {}
        plays = (entities["plays"] || {}).transform_values { |play| filled(play, entities) }
        list = ->(refs) { Array(refs).filter_map { |ref| ref["$key"] ? plays[ref["$key"]] : ref } }
        drive = ->(d) { d && filled(d, entities).merge("plays" => list.(d["plays"])) }
        @doc.except("entities").merge(
          "plays" => list.(@doc["plays"]), "scoringPlays" => list.(@doc["scoringPlays"]),
          "drives" => { "previous" => Array(@doc.dig("drives", "previous")).map(&drive), "current" => drive.(@doc.dig("drives", "current")) }
        )
      end

      # A play or a drive with its team, and whoever made the play, in place.
      def filled(node, entities)
        out = node.to_h { |k, v| [k, pointed(k, v, entities)] }
        out["participants"] = node["participants"].map { |p| p.to_h { |k, v| [k, pointed(k, v, entities)] } } if node["participants"].is_a?(Array)
        out
      end

      def pointed(name, value, entities)
        return value unless KINDS.key?(name) && value.is_a?(Hash) && value["$key"]

        entities.dig(KINDS[name], value["$key"]) || { "id" => value["$key"] }
      end
    end
  end
end
