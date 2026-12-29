# frozen_string_literal: true

require "spec_helper"

# One app holding several apps' work: each keeps its own answers and its own bill.
RSpec.describe "a scope inside one app" do # rubocop:disable RSpec/DescribeClass
  let(:own) { ActiveSupport::Cache::MemoryStore.new }
  let(:job) { Class.new { def self.enqueue_once(*) = true } }

  it "keeps its answers apart, and gives the app its own back" do
    Estate::Cache::Answers.write("daily", { sport: "nba" })
    Estate::Cache.with(store: -> { own }, refresh_job: job) do
      expect(Estate::Cache::Answers.read("daily")).to be_nil
      Estate::Cache::Answers.write("daily", { sport: "nfl" })
      expect(Estate::Cache.refresh_job).to eq(job)
      Thread.new { expect(Estate::Cache::Answers.read("daily")[:value]).to eq(sport: "nba") }.join
    end
    expect(Estate::Cache::Answers.read("daily")[:value]).to eq(sport: "nba")
    expect(Estate::Cache.refresh_job).to eq(Estate::Cache::NullRefreshJob)
  end

  it "restores what was there when the work inside breaks" do
    expect { Estate::Cache.with(store: own, refresh_job: job) { raise "x" } }.to raise_error("x")
    expect(Estate::Cache.store).not_to eq(own)
    expect { Estate::Llm.with(client_id: "a", api_key: "b") { raise "x" } }.to raise_error("x")
    expect(Estate::Llm.client_id).to eq(ENV["LLM_CLIENT_ID"])
  end

  it "takes no half a scope, which would act on the app's own" do
    expect { Estate::Cache.with(store: own, refresh_job: nil) { nil } }.to raise_error(ArgumentError)
    expect { Estate::Cache.with(store: nil, refresh_job: job) { nil } }.to raise_error(ArgumentError)
  end

  it "asks the gateway on its own account, and never with the app's token" do
    stub_const("ENV", ENV.to_h.merge("LLM_CLIENT_ID" => "app", "LLM_API_KEY" => "app-token", "LLM_GATEWAY_URL" => "http://gateway"))
    answer = { choices: [{ message: { content: "{}" } }] }.to_json
    asked = []
    stub_request(:post, "http://gateway/v1/chat/completions").to_return do |r|
      asked << r.headers.slice("X-Client-Id", "Authorization")
      { body: answer }
    end
    # The retry middleware is the app's to load.
    allow(Estate::Llm::Service).to receive(:connection) { Faraday.new(url: "http://gateway") }
    ask = -> { Estate::Llm::Service.json_completion(system_prompt: "", user_payload: {}, interaction_type: "t") }
    ask.call
    Estate::Llm.with(client_id: "football", api_key: "football-token") { ask.call }
    Estate::Llm.with(client_id: "football", api_key: nil) { ask.call }
    expect(asked).to eq([{ "X-Client-Id" => "app", "Authorization" => "Bearer app-token" },
                         { "X-Client-Id" => "football", "Authorization" => "Bearer football-token" },
                         { "X-Client-Id" => "football" }])
  end
end
