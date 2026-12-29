require "spec_helper"

RSpec.describe Estate::Live::Feed do
  # Stands in for ESPN: does the next thing it was given each time it is opened.
  let(:script) { Queue.new }
  let(:told) { Queue.new }
  let(:feed) { described_class.new(source: -> { source }, out: ->(to, news) { told << (to == "live" ? news : [to, news]) }) }
  let(:source) do
    turns = script
    Class.new { define_method(:listen) { |stop:, games:, &heard| turns.pop.call(stop, heard, games) } }.new
  end

  def game(id, state = "in", score = 1) = { sport: "nba", id: id, state: state, home: { score: score } }
  def hear(rows, whole: false) = ->(_stop, heard, _games) { heard.call(sport: "nba", rows: rows, whole: whole) }

  before { allow(feed).to receive(:sleep) }

  after { feed.instance_variable_get(:@thread)&.kill }

  it "passes on what changes, and tells a newcomer only the games that are on" do
    script << hear([game("1"), game("2", "pre"), game("3", "post")], whole: true)
    expect(feed.join).to eq([])
    expect(told.pop(timeout: 2)).to eq({ games: [game("1")] })

    script << hear([game("1", "post", 9)])
    expect(told.pop(timeout: 2)).to eq({ games: [game("1", "post", 9)] })
    expect(feed.join).to eq([])
  end

  it "tells everyone it is lost when ESPN fails, forgets the scores, and tries again" do
    script << hear([game("1")], whole: true)
    script << ->(*) { raise Estate::Live::Espn::Gone, "closed" }
    stub_const("Estate::Live::Feed::WAITS", [0.01])
    feed.join
    expect([told.pop(timeout: 2), told.pop(timeout: 2)]).to eq([{ games: [game("1")] }, { lost: true }])
    expect(feed.join).to eq([])

    script << hear([game("1", "in", 5)], whole: true)
    expect(told.pop(timeout: 2)).to eq({ games: [game("1", "in", 5)] })
  end

  it "survives and reports something it never expected" do
    allow(Estate::Live).to receive(:report)
    stub_const("Estate::Live::Feed::WAITS", [0.01])
    script << ->(*) { raise NoMethodError, "ours" }
    script << hear([game("1")], whole: true)
    feed.join

    expect([told.pop(timeout: 2), told.pop(timeout: 2)]).to eq([{ lost: true }, { games: [game("1")] }])
    expect(Estate::Live).to have_received(:report).with(an_instance_of(NoMethodError))
  end

  describe "one game in full" do
    let(:whole) { instance_double(Estate::Live::Whole, answer: { plays: [1] }) }

    it "is followed only while a page shows it and ESPN has it on, and is told of" do
      asked = Queue.new
      script << lambda { |_stop, heard, games|
        heard.call(sport: "nba", rows: [game("1"), game("2", "pre")], whole: true)
        asked << games.call
        heard.call(sport: "nba", id: "1", game: whole)
        games.call
      }
      feed.watch("nba", "1")
      feed.watch("nba", "2")
      feed.watch("nfl", "999")
      feed.join

      expect(asked.pop(timeout: 2)).to eq([%w[nba 1]])
      expect([told.pop(timeout: 2), told.pop(timeout: 2)]).to eq([{ games: [game("1")] }, ["live:nba:1", { moved: true }]])
      expect(feed.whole("nba", "1")).to eq({ plays: [1] })
      expect(feed.whole("nba", "2")).to be_nil
    end

    it "tells a page of many changes once, then again when it is due" do
      allow(feed).to receive(:now).and_return(0, 0, 100, 100)
      3.times { feed.hear(sport: "nba", id: "1", game: whole) }
      feed.send(:turn)
      feed.hear(sport: "nba", id: "1", game: whole)
      expect(told.size).to eq(1)
      allow(feed).to receive(:now).and_return(103)
      feed.send(:turn)
      expect(told.size).to eq(2)
    end

    it "holds only so many, however many are asked for, connected or not" do
      stub_const("Estate::Live::Feed::MOST", 2)
      expect([feed.watch("nba", "1"), feed.watch("nba", "2"), feed.watch("nba", "3"), feed.watch("nba", "1")]).to eq([true, true, false, true])
      feed.unwatch("nba", "2")
      stub_const("Estate::Live::Feed::LINGER", -1)
      expect(feed.watch("nba", "3")).to be(true)
    end

    it "is let go a while after its last page leaves, and when the feed is lost" do
      feed.hear(sport: "nba", rows: [game("1")], whole: true)
      2.times { feed.watch("nba", "1") }
      feed.unwatch("nba", "1")
      expect(feed.send(:turn)).to eq([%w[nba 1]])
      stub_const("Estate::Live::Feed::LINGER", -1)
      feed.unwatch("nba", "1")
      expect(feed.send(:turn)).to eq([])

      feed.hear(sport: "nba", id: "1", game: whole)
      feed.hear(sport: "nba", id: "1", game: nil)
      expect(feed.whole("nba", "1")).to be_nil
      expect(Array.new(told.size) { told.pop }.last).to eq(["live:nba:1", { lost: true }])
    end

    it "says so to the pages showing it when ESPN is lost" do
      stub_const("Estate::Live::Feed::WAITS", [0.01])
      feed.watch("nba", "1")
      script << ->(*) { raise Estate::Live::Espn::Gone, "closed" }
      feed.join
      expect([told.pop(timeout: 2), told.pop(timeout: 2)]).to eq([{ lost: true }, ["live:nba:1", { lost: true }]])
    end
  end

  it "hangs up a while after the last page leaves, and starts again for the next" do
    stub_const("Estate::Live::Feed::LINGER", 0.05)
    script << ->(stop, *) { Thread.pass until stop.call }
    feed.join
    thread = feed.instance_variable_get(:@thread)
    expect(thread).to be_alive
    feed.leave
    expect(thread.join(2)).to eq(thread)

    script << hear([game("1")], whole: true)
    feed.join
    expect(told.pop(timeout: 2)).to eq({ games: [game("1")] })
  end
end
