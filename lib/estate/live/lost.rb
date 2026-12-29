# frozen_string_literal: true

module Estate
  module Live
    # The feed fell out of step with what we hold: start over from a new copy.
    class Lost < StandardError; end
  end
end
