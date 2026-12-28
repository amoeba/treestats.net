# spec/stories/chain_spec.rb

require_relative '../story_helper.rb'

describe "ChainStory" do
  before do
    Character.all.destroy
  end

  # These characters are inserted without timestamps, which breaks any later
  # test that shows the latest uploads.
  after do
    Character.all.destroy
  end

  it "reads one graph per direction and keeps same-named characters on other servers out" do
    Character.collection.insert_many([
      { 's' => 'test', 'n' => 'Root', 'ar' => false, 'v' => [{ 'name' => 'Zed' }, { 'name' => 'Ada' }] },
      { 's' => 'test', 'n' => 'Zed', 'ar' => false },
      { 's' => 'test', 'n' => 'Ada', 'ar' => false, 'p' => { 'name' => 'Root' }, 'v' => [{ 'name' => 'Leaf' }] },
      { 's' => 'test', 'n' => 'Leaf', 'ar' => false, 'p' => { 'name' => 'Ada' } },
      { 's' => 'other', 'n' => 'Ada', 'ar' => false, 'p' => { 'name' => 'Other' }, 'v' => [{ 'name' => 'Other' }] }
    ])

    commands = []
    subscriber = Object.new
    subscriber.define_singleton_method(:started) do |event|
      commands << event.command_name if %w[find aggregate].include?(event.command_name)
    end
    subscriber.define_singleton_method(:succeeded) { |_| }
    subscriber.define_singleton_method(:failed) { |_| }
    client = Character.collection.database.client
    client.subscribe(Mongo::Monitoring::COMMAND, subscriber)
    begin
      chain = AllegianceChain.new('test', 'Leaf')
      root = chain.find_highest_patron
      assert_equal 'Root', root
      assert_equal ['aggregate'], commands

      expected = { 'name' => 'Root', 'children' => [
        { 'name' => 'Ada', 'children' => [{ 'name' => 'Leaf' }] },
        { 'name' => 'Zed' }
      ] }
      assert_equal expected, chain.get_chain(root)
      assert_equal ['aggregate', 'aggregate'], commands
    ensure
      client.unsubscribe(Mongo::Monitoring::COMMAND, subscriber)
    end
  end

  it "terminates cycles and preserves missing vassals even on the memory-limit fallback" do
    Character.collection.insert_many([
      { 's' => 'test', 'n' => 'A', 'ar' => false, 'v' => [{ 'name' => 'B' }, { 'name' => 'Missing' }] },
      { 's' => 'test', 'n' => 'B', 'ar' => false, 'p' => { 'name' => 'A' }, 'v' => [{ 'name' => 'A' }] }
    ])
    expected = { 'name' => 'A', 'children' => [
      { 'name' => 'B', 'children' => [] },
      { 'name' => 'Missing', 'children' => nil }
    ] }
    chain = AllegianceChain.new('test', 'B')
    assert_equal expected, chain.get_chain

    chain.define_singleton_method(:graph_links) do |*|
      raise Mongo::Error::OperationFailure.new('graph too large', nil, code: 40099)
    end
    assert_equal expected, chain.get_chain
  end

  it "returns no root for a missing character" do
    chain = AllegianceChain.new('test', 'Missing')
    assert_nil chain.find_highest_patron
    assert_equal '{}', chain.get_chain
  end

  it "can generate a simple chain" do
    Character.create({"name" => 'some patron', "server" => "test", "vassals" => [{"name" => "vassalA"}, {"name" => "vassalB"}, {"name" => "vassalC"}]})
    assert_equal AllegianceChain.new("test", "some patron").get_chain, {"name"=>"some patron", "children"=>[{"name"=>"vassalA"}, {"name"=>"vassalB"}, {"name"=>"vassalC"}]}
  end

  it "connects distance relationships" do
    super_patron = Character.create({
      "name" => "Mr Adventure",
      "server" => "testserver",
      "vassals" => [ {
        "name" => "Pew the Mottled"
        }]
      })

    character = Character.create({
      "name" => "Barbados",
      "server" => "testserver",
      "patron" => { "name" => "Pew the Mottled"}
      })

    chain = AllegianceChain.new("testserver", "Barbados").get_chain
    assert_equal chain, {"name"=>"Mr Adventure", "children"=>[{"name"=>"Pew the Mottled", "children"=>[{"name"=>"Barbados"}]}]}
  end

  it "connects distance relationships when characters are updated in the other order" do
    character = Character.create({
      "name" => "Barbados",
      "server" => "testserver",
      "patron" => { "name" => "Pew the Mottled"}
      })


    super_patron = Character.create({
      "name" => "Mr Adventure",
      "server" => "testserver",
      "vassals" => [ {
        "name" => "Pew the Mottled"
        }]
      })

    chain = AllegianceChain.new("testserver", "Barbados").get_chain
    assert_equal chain, {"name"=>"Mr Adventure", "children"=>[{"name"=>"Pew the Mottled", "children"=>[{"name"=>"Barbados"}]}]}
  end

  it "connects distance relationships when characters when uploaded as JSON" do
    post('/', '{"name":"Mr Adventure", "server":"test", "vassals":[{"name":"Pew the Mottled"}]}')
    post('/', '{"name":"Barbados", "server":"test", "patron":{"name":"Pew the Mottled"}}')

    assert_equal Character.count, 3

    chain = AllegianceChain.new("test", "Barbados").get_chain
    assert_equal chain, {"name"=>"Mr Adventure", "children"=>[{"name"=>"Pew the Mottled", "children"=>[{"name"=>"Barbados"}]}]}
  end
end
