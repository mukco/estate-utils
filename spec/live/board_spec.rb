require "spec_helper"

RSpec.describe Estate::Live::Board do
  subject(:board) { described_class.new("nba", doc) }

  let(:uid) { "s:40~l:46~e:9" }
  let(:status) { { "clock" => 130, "displayClock" => "2:10", "period" => 4, "type" => { "state" => "in", "name" => "STATUS_IN_PROGRESS", "description" => "In Progress", "shortDetail" => "2:10 - 4th", "completed" => false } } }
  let(:doc) do
    { "events" => [{ "uid" => uid, "id" => "9", "competitions" => [{ "status" => status, "competitors" => [
      { "homeAway" => "home", "score" => "90", "linescores" => [{ "value" => 90.0 }] },
      { "homeAway" => "away", "score" => "88", "linescores" => [{ "value" => 88.0 }] }
    ] }] }] }
  end

  def patch(path, value = nil, op: "replace") = { "op" => op, "path" => "#{uid}/competitions/0/#{path}", "value" => value }

  it "says a game the way the pages need it" do
    expect(board.rows).to eq([{ sport: "nba", id: "9", state: "in", name: "STATUS_IN_PROGRESS", text: "In Progress", detail: "2:10 - 4th", completed: false,
                                clock: "2:10", period: 4, home: { score: 90, lines: [90] }, away: { score: 88, lines: [88] }, last: nil, play: nil, situation: nil }])
  end

  it "follows a free throw and a new period, and names each changed game once" do
    changed = board.apply([patch("competitors/0/score", "91"), patch("status/period", 5), patch("competitors/0/linescores/-", { "value" => 1 }, op: "add")])

    expect(changed.size).to eq(1)
    expect(changed.first).to include(period: 5, home: { score: 91, lines: [90, 1] })
  end

  it "says nothing when a patch changes nothing a score line shows, or isn't about a game" do
    expect(board.apply([patch("weather", { "temp" => 40 }, op: "add"), { "op" => "replace", "path" => "day/date", "value" => "x" }])).to eq([])
  end

  it "says football's down, spot and ball, and no down between plays that have one" do
    game = doc.deep_dup
    game["events"][0]["competitions"][0]["situation"] = { "down" => 2, "shortDownDistanceText" => "2nd & 2", "possessionText" => "NYG 18", "possession" => "19", "isRedZone" => false,
                                                          "homeTimeouts" => 3, "awayTimeouts" => 1, "lastPlay" => { "text" => " Pass to I.Likely for 8 yards. " } }
    football = described_class.new("nfl", game)
    expect(football.rows.first[:situation]).to eq({ down: "2nd & 2", spot: "NYG 18", ball: 19, redZone: false, timeouts: { home: 3, away: 1 }, last: "Pass to I.Likely for 8 yards." })

    kickoff = football.apply([{ "op" => "replace", "path" => "#{uid}/competitions/0/situation/down", "value" => -1 }])
    expect(kickoff.first[:situation]).to include(down: nil, spot: nil, ball: 19)
    expect(football.apply([{ "op" => "replace", "path" => "#{uid}/competitions/0/situation", "value" => {} }]).first[:situation]).to be_nil
  end

  it "leaves whole games coming and going to the next first copy" do
    expect(board.apply([{ "op" => "add", "path" => "s:40~l:46~e:77", "value" => {} }, { "op" => "remove", "path" => uid }])).to eq([])
    expect(board.rows.size).to eq(1)
  end

  it "says basketball's last play, and no down" do
    row = board.apply([patch("situation", { "lastPlay" => { "text" => "Rudy Gobert defensive rebound " } }, op: "add")]).first
    expect(row).to include(last: "Rudy Gobert defensive rebound", situation: nil)
  end

  it "says the play with whom it is about" do
    said = { "id" => "7", "type" => { "text" => "Bad Pass\nTurnover" }, "text" => " Jerami Grant lost ball turnover (Carter Bryant steals)", "scoreValue" => 0, "team" => { "id" => "29" },
             "athletesInvolved" => [{ "id" => "2991070", "displayName" => "Jerami Grant", "shortName" => "J. Grant", "headshot" => "https://a.espncdn.com/x.png", "team" => { "id" => "29" } }] }
    row = board.apply([patch("situation", { "lastPlay" => said }, op: "add")]).first
    expect(row[:play]).to eq({ id: "7", text: row[:last], type: "Bad Pass Turnover", value: 0, team: "29",
                               players: [{ id: "2991070", name: "Jerami Grant", short: "J. Grant", team: "29" }] })
  end

  it "says a timeout with its team, the end of a quarter with nobody, and nothing between plays" do
    timeout = { "lastPlay" => { "id" => "8", "type" => { "text" => "Full Timeout" }, "text" => "Magic Full timeout", "team" => { "id" => "19" } } }
    expect(described_class.play(timeout)).to include(team: "19", players: [], value: 0)
    expect(described_class.play({ "lastPlay" => { "text" => "End of the 2nd Quarter" } })).to include(id: nil, type: nil, team: nil, players: [])
    expect([nil, {}, { "lastPlay" => { "text" => " " } }, { "lastPlay" => { "team" => { "id" => "1" } } }].map { described_class.play(_1) }).to all(be_nil)
  end

  it "removes from lists and objects" do
    board.apply([patch("competitors/0/linescores/0", op: "remove"), patch("status/displayClock", op: "remove")])
    expect(board.rows.first).to include(clock: nil, home: { score: 90, lines: [] })
  end

  it "is lost when a patch doesn't fit, so the feed starts over" do
    expect { board.apply([patch("competitors/7/score", "1")]) }.to raise_error(Estate::Live::Lost)
    expect { board.apply([patch("nowhere/at/all", "1")]) }.to raise_error(Estate::Live::Lost)
  end
end
