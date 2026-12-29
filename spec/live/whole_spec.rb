require "spec_helper"

RSpec.describe Estate::Live::Whole do
  let(:entities) do
    { "teams" => { "8" => { "id" => "8", "abbreviation" => "DET", "displayName" => "Detroit Lions" } },
      "athletes" => { "8" => { "id" => "8", "displayName" => "Not a team" } },
      "plays" => { "p1" => { "id" => "p1", "text" => "J.Gibbs left tackle for 20 yards, TOUCHDOWN.", "shortText" => "Jahmyr Gibbs 20 Yd Rush ", "team" => { "$key" => "8" }, "scoringPlay" => true,
                             "period" => { "number" => 4 }, "clock" => { "displayValue" => "3:19" }, "awayScore" => 10, "homeScore" => 17 } } }
  end
  let(:header) { { "id" => "401", "competitions" => [{ "status" => { "period" => 4, "displayClock" => "3:10", "type" => { "state" => "in" } } }] } }
  let(:drive) { { "id" => "d1", "team" => { "$key" => "8" }, "plays" => [{ "$key" => "p1" }], "displayResult" => "Touchdown", "isScore" => true } }

  # What an app reads is its own; here, the document as it is handed over.
  before { Estate::Live.readers = { "nba" => ->(summary) { summary }, "nfl" => ->(summary) { summary } } }

  after { Estate::Live.readers = nil }

  it "hands an app ESPN's own document, with plays, teams and players back in place" do
    game = described_class.new("nfl", { "header" => header, "entities" => entities, "drives" => { "previous" => [], "current" => drive }, "scoringPlays" => [{ "$key" => "p1" }] })
    read = game.answer

    expect(read).not_to have_key("entities")
    expect(read["scoringPlays"].first).to include("shortText" => "Jahmyr Gibbs 20 Yd Rush ", "team" => include("abbreviation" => "DET"))
    expect(read["drives"]["current"]["plays"].first).to include("id" => "p1", "team" => include("displayName" => "Detroit Lions"))
  end

  it "shows a new play once it is patched in, and only counts what a page draws" do
    game = described_class.new("nba", { "header" => header, "plays" => [], "entities" => { "teams" => {}, "athletes" => {}, "plays" => {} }, "pickcenter" => [{}] })
    expect(game.answer["plays"]).to eq([])
    expect(game.apply([{ "op" => "replace", "path" => "/pickcenter/0/spread", "value" => 3 }])).to be(false)

    changed = game.apply([{ "op" => "add", "path" => "/entities/plays/p9", "value" => { "id" => "p9", "team" => { "$key" => "7" } } }, { "op" => "add", "path" => "/plays/-", "value" => { "$key" => "p9" } }])
    expect(changed).to be(true)
    expect(game.answer["plays"]).to eq([{ "id" => "p9", "team" => { "id" => "7" } }])
  end

  it "is lost when it isn't a game, or a patch doesn't fit" do
    expect { described_class.new("nba", { "error" => 1 }) }.to raise_error(Estate::Live::Lost)
    game = described_class.new("nba", { "header" => header, "plays" => [] })
    expect { game.apply([{ "op" => "replace", "path" => "/plays/4/text", "value" => "" }]) }.to raise_error(Estate::Live::Lost)
  end
end
