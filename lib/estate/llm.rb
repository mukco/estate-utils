# frozen_string_literal: true

require "active_support/isolated_execution_state"
require_relative "llm/service"

module Estate
  # The gateway HTTP client — extracted from baseball and football the same
  # way Estate::Cache was: one file, byte-identical except for which app it
  # named itself to the gateway as.
  module Llm
    class << self
      attr_writer :instrumentation

      # Wraps every gateway call, for a timing source that is not this app's
      # own request/job instrumentation — the gateway's mean completion is
      # 14s and some endpoints sit past 20s, which would otherwise read as
      # this app simply being slow.
      #
      # Unset, the call just runs. A missing timer is not a correctness risk
      # the way an unset Estate::Cache.refresh_job is — nothing silently
      # stops working, so this does not warn the way that one does.
      def instrumentation
        @instrumentation || ->(&blk) { blk.call }
      end

      # Whose account at the gateway a call goes on. One per app, from its
      # environment, unless the work inside the block is another's: Sports
      # holds several sports, each with its own token and monthly cap. For this
      # thread: one started inside opens its own.
      def with(client_id:, api_key:)
        before = ActiveSupport::IsolatedExecutionState[:estate_llm]
        ActiveSupport::IsolatedExecutionState[:estate_llm] = { client_id: client_id, api_key: api_key }
        yield
      ensure
        ActiveSupport::IsolatedExecutionState[:estate_llm] = before
      end

      # Both or neither: a scope without its token must not spend on the app's.
      def client_id = (scope = ActiveSupport::IsolatedExecutionState[:estate_llm]) ? scope[:client_id] : ENV["LLM_CLIENT_ID"]
      def api_key = (scope = ActiveSupport::IsolatedExecutionState[:estate_llm]) ? scope[:api_key].presence : ENV["LLM_API_KEY"].presence

      # For specs and for a boot that reconfigures.
      def reset!
        @instrumentation = nil
      end
    end
  end
end
