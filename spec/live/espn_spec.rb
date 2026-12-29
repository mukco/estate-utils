require "spec_helper"

RSpec.describe Estate::Live::Espn do
  subject(:espn) { described_class.new }

  let(:said) { [] }
  let(:heard) { [] }
  let(:copy) { "https://fcast.espncdn.com/x/checkpoint" }
  let(:doc) do
    { events: [{ uid: "s:40~l:46~e:9", id: "9", competitions: [{ status: { period: 1, displayClock: "9:00", type: { state: "in" } },
                                                                 competitors: [{ homeAway: "home", score: "2" }, { homeAway: "away", score: "0" }] }] }] }
  end

  before do
    espn.instance_variable_set(:@driver, instance_double(WebSocket::Driver::Client).tap { |d| allow(d).to receive(:text) { said << JSON.parse(_1) } })
    espn.instance_variable_set(:@heard, ->(**news) { heard << news })
    espn.instance_variable_set(:@boards, {})
    espn.instance_variable_set(:@games, {})
    espn.instance_variable_set(:@lost, Hash.new(0))
  end

  def message(**m) = espn.send(:message, m.deep_stringify_keys)

  def patches(*list, packed: true)
    pl = packed ? { "~c": 1, pl: [Zlib::Deflate.deflate(list.to_json)].pack("m0") } : { "~c": 0, pl: list }
    message(op: "P", tc: "scoreboard-basketball-nba", pl: pl.to_json)
  end

  it "asks for both leagues once connected" do
    message(op: "C", rc: 200, sid: "s1")
    expect(said).to eq([{ "op" => "S", "sid" => "s1", "tc" => "scoreboard-basketball-nba" }, { "op" => "S", "sid" => "s1", "tc" => "scoreboard-football-nfl" }])
  end

  it "takes the first copy, then packed and plain patches" do
    stub_request(:get, copy).to_return(body: doc.to_json)
    message(op: "H", tc: "scoreboard-basketball-nba", pl: copy)
    score = { op: "replace", path: "s:40~l:46~e:9/competitions/0/competitors/0/score" }
    patches(score.merge(value: "3"))
    patches(score.merge(value: "4"), packed: false)

    expect(heard.map { [_1[:whole], _1[:rows].first[:home][:score]] }).to eq([[true, 2], [false, 3], [false, 4]])
  end

  it "gives up on anything far bigger than a scoreboard, packed or not" do
    stub_const("Estate::Live::Espn::LARGEST", 2_000)
    stub_request(:get, copy).to_return(body: doc.to_json)
    message(op: "H", tc: "scoreboard-basketball-nba", pl: copy)
    expect { patches({ op: "add", path: "x", value: "0" * 5_000 }) }.to raise_error(described_class::Gone, /more than/)

    stub_request(:get, copy).to_return(body: "0" * 5_000)
    expect { message(op: "H", tc: "scoreboard-basketball-nba", pl: copy) }.to raise_error(described_class::Gone, /more than/)
  end

  it "ignores patches before a first copy, and messages it doesn't know" do
    patches({ op: "replace", path: "s:40~l:46~e:9/x", value: 1 })
    message(op: "I", tc: "scoreboard-basketball-nba")
    message(op: "B")
    expect(heard).to eq([])
  end

  describe "one game in full" do
    let(:topic) { "gp-basketball-nba-401" }
    let(:key) { %w[nba 401] }

    def follow(*keys) = espn.send(:follow, keys)

    before do
      stub_request(:get, copy).to_return(body: { header: { id: "401", competitions: [{}] }, plays: [], odds: [] }.to_json)
      follow(key)
    end

    it "is asked for once, and let go when no page shows it" do
      follow(key)
      expect(said.map { _1.values_at("op", "tc") }).to eq([["S", topic]])
      follow
      expect(said.last).to include("op" => "U", "tc" => topic)
      message(op: "H", tc: topic, pl: copy)
      expect(heard).to eq([])
    end

    it "is told of when something a page draws has changed, not for the odds" do
      message(op: "H", tc: topic, pl: copy)
      message(op: "P", tc: topic, pl: [{ op: "add", path: "/odds/-", value: 1 }].to_json)
      expect(heard.size).to eq(1)
      message(op: "P", tc: topic, pl: [{ op: "add", path: "/plays/-", value: { "$key": "1" } }].to_json)
      expect(heard.last).to include(sport: "nba", id: "401", game: an_instance_of(Estate::Live::Whole))
      expect(heard.size).to eq(2)
    end

    it "going wrong lets go of that game alone, tries again, then leaves it to asking" do
      stub_request(:get, copy).to_return(status: 404)
      3.times do
        expect { message(op: "H", tc: topic, pl: copy) }.not_to raise_error
        follow(key)
      end
      expect(heard).to all(eq({ sport: "nba", id: "401", game: nil }))
      expect(said.count { _1["op"] == "S" }).to eq(3)
    end
  end

  it "won't fetch a copy from anywhere but ESPN's own host" do
    ["https://evil.example/x", "http://fcast.espncdn.com/x", "https://fcast.espncdn.com.evil.example/x"].each do |url|
      expect { message(op: "H", tc: "scoreboard-basketball-nba", pl: url) }.to raise_error(described_class::Gone)
    end
  end

  it "won't connect to an address that isn't ESPN's" do
    stub_request(:get, described_class::HOST.to_s).to_return(body: { ip: "10.0.0.1", securePort: 9573, token: "t" }.to_json)
    allow(Socket).to receive(:tcp)
    expect { espn.listen(stop: -> { false }) { nil } }.to raise_error(described_class::Gone, /isn't ESPN's/)
    expect(Socket).not_to have_received(:tcp)
  end

  it "raises something the feed knows when ESPN is down or refuses" do
    stub_request(:get, described_class::HOST.to_s).to_return(status: 503)
    expect { espn.listen(stop: -> { false }) { nil } }.to raise_error(described_class::Gone)
    expect { message(op: "C", rc: 403) }.to raise_error(described_class::Gone)
  end
end
