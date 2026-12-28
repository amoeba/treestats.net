require_relative '../spec_helper'

describe "Character.patch_garbled_vitals" do
  UPDATED_AT = Time.utc(2025, 2, 19)

  before do
    Character.unscoped.destroy_all
  end

  def store(name, vitals, extra = {})
    Character.collection.insert_one({ s: "test", n: name, ar: false, vi: vitals, u_at: UPDATED_AT }.merge(extra))
  end

  def stored(name)
    Character.unscoped.find_by(name: name, server: "test")
  end

  def patch(save:)
    seen = {}
    Character.patch_garbled_vitals(save: save) { |character, vitals| seen[character.name] = vitals }
    seen
  end

  after do
    Character.unscoped.destroy_all
  end

  it "patches only when one vital is garbled and the others are present" do
    good = { "health" => { "base" => 1 }, "stamina" => { "base" => 2 }, "mana" => { "base" => 3 } }
    unclear = { "??" => { "name" => "??", "base" => 28 }, "mana" => { "base" => 10 } }
    store("Dad", { "??" => { "name" => "??", "base" => 28 }, "stamina" => { "base" => 55 }, "mana" => { "base" => 10 } })
    store("Archived", { "health" => { "base" => 5 }, "??" => { "base" => 6 }, "mana" => { "base" => 7 } }, ar: true)
    store("Unclear", unclear)
    store("Good", good)

    seen = patch(save: true)

    assert_equal %w[Archived Dad Unclear], seen.keys.sort
    assert_nil seen["Unclear"]
    assert_equal({ "name" => "Health", "base" => 28 }, stored("Dad").vitals["health"])
    refute stored("Dad").vitals.key?("??")
    assert_equal 6, stored("Archived").vitals["stamina"]["base"]
    assert_equal unclear, stored("Unclear").vitals
    assert_equal good, stored("Good").vitals
    assert_equal UPDATED_AT, stored("Dad").updated_at
  end

  it "changes nothing unless asked to save" do
    garbled = { "??" => { "base" => 28 }, "stamina" => { "base" => 55 }, "mana" => { "base" => 10 } }
    store("Dad", garbled)

    assert_equal 28, patch(save: false)["Dad"]["health"]["base"]
    assert_equal garbled, stored("Dad").vitals
  end
end
