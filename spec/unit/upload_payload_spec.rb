require_relative '../spec_helper'
require "./helpers/upload_payload"

describe UploadPayload do
  def sanitize(hash)
    UploadPayload.sanitize(hash, source: :plugin)
  end

  it "requires string server and name" do
    assert_raises(UploadPayload::Invalid) { sanitize("server" => {"$ne" => nil}, "name" => "x") }
    assert_raises(UploadPayload::Invalid) { sanitize("server" => "s", "name" => {"$ne" => nil}) }
    assert_raises(UploadPayload::Invalid) { sanitize("server" => "s") }
    assert_raises(UploadPayload::Invalid) { sanitize("name" => "x") }
    assert_raises(UploadPayload::Invalid) { sanitize("server" => "", "name" => "x") }
  end

  it "allows an empty name so the level-1 message still works" do
    result = sanitize("server" => "s", "name" => "")

    assert_equal "", result.payload["name"]
  end

  it "ignores unknown keys" do
    result = sanitize(
      "server" => "s",
      "name" => "n",
      "_id" => "0" * 24,
      "ip_address" => "1.2.3.4",
      "plugin_version" => "3"
    )

    assert_equal({"server" => "s", "name" => "n"}, result.payload)
  end

  it "coerces numeric scalars and integer strings" do
    result = sanitize("server" => "s", "name" => "n", "race" => 1, "level" => "50")

    assert_equal "1", result.payload["race"]
    assert_equal 50, result.payload["level"]
  end

  it "rejects wrong types on known fields" do
    assert_raises(UploadPayload::Invalid) { sanitize("server" => "s", "name" => "n", "level" => "max") }
    assert_raises(UploadPayload::Invalid) { sanitize("server" => "s", "name" => "n", "race" => {}) }
    assert_raises(UploadPayload::Invalid) { sanitize("server" => "s", "name" => "n", "patron" => "Bob") }
    assert_raises(UploadPayload::Invalid) { sanitize("server" => "s", "name" => "n", "vassals" => "nope") }
    assert_raises(UploadPayload::Invalid) { sanitize("server" => "s", "name" => "n", "titles" => "nope") }
  end

  it "rejects non-string names inside patron and monarch" do
    assert_raises(UploadPayload::Invalid) do
      sanitize("server" => "s", "name" => "n", "patron" => {"name" => {"$ne" => nil}})
    end
    assert_raises(UploadPayload::Invalid) do
      sanitize("server" => "s", "name" => "n", "monarch" => {"name" => 5})
    end
  end

  it "treats the population as best effort" do
    assert_equal 5, sanitize("server" => "s", "name" => "n", "server_population" => 5).population
    assert_equal 1_000_000, sanitize("server" => "s", "name" => "n", "server_population" => 1_000_000).population
    assert_nil sanitize("server" => "s", "name" => "n", "server_population" => 0).population
    assert_nil sanitize("server" => "s", "name" => "n", "server_population" => -1).population
    assert_nil sanitize("server" => "s", "name" => "n", "server_population" => "abc").population
    assert_nil sanitize("server" => "s", "name" => "n", "server_population" => 1.5).population
    assert_nil sanitize("server" => "s", "name" => "n", "server_population" => nil).population
  end

  it "ignores population data on direct payloads regardless of its value" do
    [123, "123", 0, -5, "abc", 1.5, nil, true, {}, []].each do |value|
      result = UploadPayload.sanitize(
        {"server" => "s", "name" => "n", "server_population" => value}, source: :direct
      )

      assert_nil result.population
      assert_equal({"server" => "s", "name" => "n"}, result.payload)
    end
  end

  it "drops malformed vassal entries" do
    result = sanitize(
      "server" => "s",
      "name" => "n",
      "vassals" => ["x", {}, {"name" => "v"}, {"name" => {"$ne" => nil}}]
    )

    assert_equal [{}, {"name" => "v"}], result.payload["vassals"]
  end

  it "allows account names on plugin payloads" do
    result = sanitize("server" => "s", "name" => "n", "account_name" => "plugin-account")

    assert_equal "plugin-account", result.payload["account_name"]
  end

  it "rejects account fields by presence on direct payloads" do
    %w[account_name acc].each do |key|
      ["account", "", nil, 123, {}].each do |value|
        error = assert_raises(UploadPayload::Invalid) do
          UploadPayload.sanitize({"server" => "s", "name" => "n", key => value}, source: :direct)
        end

        assert_equal key, error.field
        assert_includes error.to_s, "only allowed for plugin uploads"
      end
    end
  end

  it "rejects account fields on related characters in direct payloads" do
    [
      {"monarch" => {"name" => "m", "account_name" => "account"}},
      {"patron" => {"name" => "p", "acc" => nil}},
      {"vassals" => [{"name" => "v", "account_name" => ""}]},
      {"monarch" => {"name" => "m", "vassals" => [{"name" => "v", "acc" => "account"}]}}
    ].each do |related|
      assert_raises(UploadPayload::Invalid) do
        UploadPayload.sanitize({"server" => "s", "name" => "n"}.merge(related), source: :direct)
      end
    end
  end

  it "requires an explicit, recognized upload source" do
    payload = {"server" => "s", "name" => "n", "account_name" => "account"}

    assert_raises(ArgumentError) { UploadPayload.sanitize(payload) }
    [nil, :server, :unknown, "plugin"].each do |source|
      error = assert_raises(ArgumentError) { UploadPayload.sanitize(payload, source: source) }

      assert_includes error.message, "Unknown upload source"
    end
  end

  it "keeps null known fields as nil" do
    result = sanitize("server" => "s", "name" => "n", "patron" => nil, "level" => nil)

    assert_nil result.payload["patron"]
    assert_nil result.payload["level"]
  end

  it "names the garbled vital when the other two are present" do
    vitals = {
      "health" => {"name" => "Health", "base" => 28},
      "stamina" => {"name" => "Stamina", "base" => 55},
      "mana" => {"name" => "Mana", "base" => 10}
    }

    vitals.each_key do |name|
      garbled = vitals.except(name).merge("??" => {"name" => "??", "base" => vitals[name]["base"]})

      assert_equal vitals, sanitize("server" => "s", "name" => "n", "vitals" => garbled).payload["vitals"]
    end
  end

  it "keeps the named vitals when a garbled one is extra" do
    vitals = {"health" => {"base" => 28}, "stamina" => {"base" => 55}, "mana" => {"base" => 10}}
    result = sanitize("server" => "s", "name" => "n", "vitals" => vitals.merge("??" => {"base" => 1}))

    assert_equal vitals, result.payload["vitals"]
  end

  it "drops stats it cannot name" do
    result = sanitize(
      "server" => "s", "name" => "n",
      "vitals" => {"??" => {"name" => "??", "base" => 28}, "mana" => {"name" => "Mana", "base" => 10}},
      "attribs" => {"??" => {"name" => "??", "base" => 100}},
      "skills" => {"??" => {"name" => "??", "base" => 7}, "run" => {"name" => "run", "base" => 60}}
    )

    assert_equal({"mana" => {"name" => "Mana", "base" => 10}}, result.payload["vitals"])
    assert_equal({}, result.payload["attribs"])
    assert_equal({"run" => {"name" => "run", "base" => 60}}, result.payload["skills"])
  end
end
