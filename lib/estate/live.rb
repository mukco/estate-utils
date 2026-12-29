# frozen_string_literal: true

require "active_support"
require "active_support/core_ext"

module Estate
  # Live NBA and NFL games as ESPN pushes them to its own scoreboard page: one
  # connection per app, open while one of its pages shows a game that is on.
  #
  #   Estate::Live.readers = { "nba" => ->(summary) { … }, "nfl" => ->(summary) { … } }
  #   Estate::Live::Feed.instance.join       # a page is listening; answers with the games on now
  #   Estate::Live::Feed.instance.watch("nba", id)
  #
  # The app brings the ActionCable channels and what it reads from a whole game
  # (the reader is given ESPN's summary document). The feed isn't documented and
  # may change or go, so everything on it must also be asked for the ordinary way.
  module Live
    autoload :Board, "estate/live/board"
    autoload :Espn, "estate/live/espn"
    autoload :Feed, "estate/live/feed"
    autoload :Lost, "estate/live/lost"
    autoload :Patch, "estate/live/patch"
    autoload :Whole, "estate/live/whole"

    class << self
      # What an app reads from one whole game, by sport.
      attr_writer :readers

      def readers = @readers || {}

      def warn(line) = (Rails.logger.warn(line) if defined?(Rails) && Rails.respond_to?(:logger) && Rails.logger)

      def report(error) = (Rails.error.report(error, handled: true) if defined?(Rails) && Rails.respond_to?(:error))
    end
  end
end
