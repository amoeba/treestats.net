# spec/stories/app_spec.rb

require_relative '../story_helper.rb'

describe "CharacterStory" do
  describe "POST / characters" do
    before do
      Character.all.destroy
      chain_keys = redis.keys("chain:*")
      redis.del(*chain_keys) unless chain_keys.empty?
    end

    # chain scenarios involving mutating another character
    #
    # monarch
    # creates a monarch stub if needed
    # updates monarch stub's information (race/gender)
    # updates monarch information if needed
    # [do nothing if the monarch isn't set]
    #
    # patron
    # creates a patron stub if needed
    # updates patron stub's information (race/gender)
    # sets the current char as a vassal on the patron
    # [if patron is not set]
    # remove player from patron's vassals
    #
    # vassals
    # creates vassal stub(s) if needed
    # updates vassal stub's (race/gender)
    #
    # does a difference between what vassals were sent
    # and what vassals are stored
    # updates ones that are still included
    # updates patron field on ones that are not
    #

    it "reports an invalid payload when required fields are missing" do
      post('/', '{}')

      assert_equal 400, last_response.status
      assert_includes last_response.body, "Invalid upload payload: server is required."
    end

    it "saves the character when the plugin reports a zero server population" do
      PlayerCount.where(server: 'test').destroy
      payload = JSON.parse(File.read(File.expand_path('../../util/plugin/plugin_message.txt', __dir__)))
      payload['server'] = 'test'
      payload['server_population'] = 0

      without_env('TREESTATS_SECRET') do
        post '/', JSON.generate(payload)
      end

      assert_equal 200, last_response.status
      assert_nil PlayerCount.where(server: 'test').first
      character = Character.unscoped.find_by(server: 'test', name: 'Mr Adventure')
      assert_equal 275, character.level
      assert_equal 9, character.vassals.length
    end

    it "ignores unknown fields on plugin uploads" do
      post('/', JSON.generate(name: 'extra', server: 'test', _id: '0' * 24, key: 'abc', some_extra: true))

      assert_equal 200, last_response.status
      assert_equal 'Character was updated successfully.', last_response.body
    end

    it "reports that levels 1 can't be uploaded with phatac temporarily" do
      post('/', '{"name":"", "server": "myserver"}')
      assert_equal last_response.body, "Level 1 characters can't be uploaded with PhatAC currently. Sorry!"
    end


    it "creates simple characters successfully" do
      assert_equal Character.count, 0

      post('/', '{"name":"test", "server":"test"}')

      assert_equal Character.count, 1

      post('/', '{"name":"test2", "server":"test"}')
      assert_equal last_response.body, "Character was updated successfully."

      post('/', '{"name":"test3", "server":"test"}')
      assert_equal last_response.body, "Character was updated successfully."

      assert_equal Character.count, 3
    end

    it "creates stub vassals" do
      post('/', '{"name":"patron", "server":"test","vassals":[{"name":"testvassal"}]}')
      assert_equal last_response.body, "Character was updated successfully."

      assert_equal Character.count, 2
    end

    it "creates stub vassals with patron set correctly" do
      post('/', '{"name":"patron", "server":"test","vassals":[{"name":"vassal"}]}')
      assert_equal last_response.body, "Character was updated successfully."

      assert_equal Character.find_by(name: 'vassal').patron['name'], "patron"
    end

    it "assigns monarch correctly" do
      post('/', '{"name":"patron", "server":"test","monarch":{"name":"monarch"},"vassals":[{"name":"vassal"}]}')
      assert_equal last_response.body, "Character was updated successfully."

      assert_equal Character.find_by(name: 'vassal').monarch['name'], "monarch"
    end

    it "assigns allegiance_name to all characters" do
      post('/', '{"name":"patron", "server":"test", "allegiance_name":"cool allegiance","monarch":{"name":"monarch"},"vassals":[{"name":"vassal"}]}')

      assert_equal Character.find_by(name: 'monarch').allegiance_name, "cool allegiance"
      assert_equal Character.find_by(name: 'patron').allegiance_name, "cool allegiance"
      assert_equal Character.find_by(name: 'vassal').allegiance_name, "cool allegiance"
    end

    it "assigns an account name if it's sent" do
      post('/account/create', '{"name":"test", "password" : "test"}')
      post('/', '{"name" : "Account Tester", "server":"test", "account_name" : "test"}')

      assert_equal Character.find_by(name: "Account Tester").account_name,("test")
    end

    it "doesn't assign an account name if it's not sent" do
      post('/account/create', '{"name":"test", "password" : "test"}')
      post('/', '{"name" : "Account Tester", "server":"test"}')

      assert_nil Character.find_by(name: "Account Tester").account_name
    end

    it "sets patron race and gender correctly" do
      post('/', '{"name" : "patron", "server" : "test", "race" : "Aluvian", "gender" : "Male"}')
      assert_equal Character.find_by(name: "patron")["name"],("patron")

      post('/', '{"name":"vassal", "server":"test", "patron" : {"name":"patron", "server" : "test", "race" : "1", "gender" : "1"}}')
      assert_equal Character.find_by(name: "patron")["race"],("Aluvian")
      assert_equal Character.find_by(name: "patron")["gender"],("Male")
    end

    it "sets vassal race and gender correctly" do
      post('/', '{"name" : "vassal", "server" : "test", "race" : "Aluvian", "gender" : "Male"}')

      post('/', '{"name":"vassal", "server":"test", "patron" : {"name":"patron", "server" : "test", "race" : "1", "gender" : "1"}}')

      assert_equal Character.find_by(name: "vassal")["race"],("Aluvian")
      assert_equal Character.find_by(name: "patron")["gender"],("Male")
    end

    it "sets monarch race and gender correctly" do
      post('/', '{"name" : "player", "server" : "test", "race" : "Aluvian", "gender" : "Male", '\
        '"monarch":{"name":"monarch","race":4,"rank":8,"gender":2,"followers":1105},'\
        '"patron":{"name":"patron","race":2,"rank":2,"gender":1},'\
        '"vassals":[{"name":"vassal_one", "server":"test", "race":1, "gender":1}]}')

      assert_equal Character.find_by(name: "monarch").gender, "Female"
      assert_equal Character.find_by(name: "monarch").race, "Viamontian"

      assert_equal Character.find_by(name: "patron").gender, "Male"
      assert_equal Character.find_by(name: "patron").race, "Gharu'ndim"

      assert_equal Character.find_by(name: "vassal_one").gender, "Male"
      assert_equal Character.find_by(name: "vassal_one").race, "Aluvian"
    end

    it "unsets a vassal from a patron when the vassal breaks then updates" do
      post('/', '{"name": "thevassal", "server": "test", "patron": {"name": "thepatron", "server": "test"}}')
      post('/', '{"name": "thepatron", "server": "test", "vassals": [{"name": "thevassal", "server": "test"}]}')
      post('/', '{"name": "thevassal", "server": "test", "patron": {"name": "newpatron", "server": "test"}}')

      chain = JSON.parse(get('/chain/test/thepatron').body)
      assert_equal(chain, {"name"=> "thepatron"})
    end


    it "maintains patron-vassal linkages after an update of the vassal" do
      post('/', '{"name": "thevassal", "server": "test", "patron": {"name": "thepatron", "server": "test"}}')
      post('/', '{"name": "thepatron", "server": "test", "vassals": [{"name": "thevassal", "server": "test"}]}')
      post('/', '{"name": "thevassal", "server": "test", "patron": {"name": "thepatron", "server": "test"}}')

      chain = JSON.parse(get('/chain/test/thepatron').body)
      assert_equal(chain, {"name"=> "thepatron", "children" => [ { "name" => "thevassal"}]})
    end

    it "maintains patron-multi-vassal linkages after an update of the vassal" do
      post('/', '{"name": "thepatron", "server": "test", "vassals": [{"name": "a", "server": "test"},{"name": "b", "server": "test"},{"name": "c", "server": "test"}]}')

      chain = JSON.parse(get('/chain/test/thepatron').body)
      assert_equal(chain, {"name"=>"thepatron", "children"=>[{"name"=>"a"}, {"name"=>"b"}, {"name"=>"c"}]})
    end

    it "caches a chain by its ultimate patron for five minutes" do
      post('/', '{"name": "thepatron", "server": "test", "vassals": [{"name": "thevassal", "server":"test"}]}')

      get('/chain/test/thepatron')

      assert_operator redis.ttl("chain:test:thepatron"), :>, 0
      assert_operator redis.ttl("chain:test:thepatron"), :<=, 300
    end

    it "removes monarch when an update comes in without one" do
      post('/', '{"name": "some char", "server": "test", "monarch": {"name": "some monarch"}}')
      assert_equal Character.find_by(name: "some char").monarch["name"], "some monarch"
      post('/', '{"name": "some char", "server": "test"}')
      assert_nil Character.find_by(name: "some char").monarch
    end

    it "removes patron when an update comes in without one" do
      post('/', '{"name": "some char", "server": "test", "patron": {"name": "some patron"}}')
      assert_equal Character.find_by(name: "some char").patron["name"], "some patron"
      post('/', '{"name": "some char", "server": "test"}')
      assert_nil Character.find_by(name: "some char").patron
    end

    it "removes vassals when an update comes in without one" do
      post('/', '{"name": "some char", "server": "test", "vassals": [{"name": "vassal one"}]}')
      assert_equal Character.find_by(name: "some char").vassals[0]["name"], "vassal one"
      post('/', '{"name": "some char", "server": "test"}')
      assert_nil Character.find_by(name: "some char").vassals
    end
  end

  describe "GET /:server/:name with missing stats" do
    before do
      Character.all.destroy
      @payload = JSON.parse(File.read(File.expand_path('../../util/plugin/plugin_message.txt', __dir__)))
      @payload.merge!('name' => 'Partial', 'server' => 'test', 'level' => 10)
    end

    def upload_and_get_page
      without_env('TREESTATS_SECRET') { post '/', JSON.generate(@payload) }
      assert_equal 200, last_response.status

      get '/test/Partial'
      assert_equal 200, last_response.status
      last_response.body
    end

    # Uploads may drop or rename "??" entries, but stored characters can have them.
    def store_and_get_page(fields)
      upload_and_get_page
      Character.find_by(name: 'Partial', server: 'test').set(fields)

      get '/test/Partial'
      assert_equal 200, last_response.status
      last_response.body
    end

    def stat(body, name)
      body[/<td class="attribs_name">#{name}<\/td>\s*<td class="attribs_base right">(.*?)<\/td>/m, 1]
        .gsub(/<[^>]*>/, '').split.join(' ')
    end

    it "renders every stat of a complete character" do
      body = upload_and_get_page

      assert_equal '(10) 200', stat(body, 'Strength')
      assert_equal '321 / 321', stat(body, 'Health')
      assert_equal '446 / 446', stat(body, 'Stamina')
    end

    # The plugin sometimes sends "??" in place of a name it could not read.
    it "leaves health blank when it is stored as ??" do
      body = store_and_get_page(vitals: {
        '??' => { 'name' => '??', 'base' => 28 },
        'stamina' => { 'name' => 'Stamina', 'base' => 55 },
        'mana' => { 'name' => 'Mana', 'base' => 10 }
      })

      assert_equal '', stat(body, 'Health')
      assert_equal '55 / 55', stat(body, 'Stamina')
      assert_equal '10 / 10', stat(body, 'Mana')
    end

    it "leaves an attribute blank when it was uploaded as ??" do
      @payload['attribs']['??'] = @payload['attribs'].delete('strength')
      body = upload_and_get_page

      assert_equal '', stat(body, 'Strength')
      assert_equal '(60) 250', stat(body, 'Endurance')
    end

    it "renders a stored skill named ??" do
      body = store_and_get_page(skills: {
        '??' => { 'name' => '??', 'base' => 7, 'training' => 'Trained' },
        'run' => { 'name' => 'run', 'base' => 60, 'training' => 'Trained' }
      })

      assert_includes body, '<td class="skill_name">??</td>'
      assert_includes body, '<td class="skill_name">Run</td>'
    end

    %w[attribs vitals skills level total_xp].each do |field|
      it "renders the remaining stats without #{field}" do
        @payload.delete(field)
        body = upload_and_get_page

        assert_equal(field == 'attribs' ? '' : '(10) 200', stat(body, 'Strength'))
        assert_equal(field == 'vitals' ? '' : '321 / 321', stat(body, 'Health'))
        assert_equal field != 'skills', body.include?('<td class="skill_name">Magic Defense</td>')
      end
    end

    it "still shows characters without any stats as stubs" do
      %w[attribs vitals skills].each { |field| @payload.delete(field) }

      assert_includes upload_and_get_page, "This character is a stub."
    end
  end

  describe "Character.to_json" do
    it "filters out id, ip_address and upload_source" do
      post('/', '{"name" : "player", "server" : "test", "ip_address": "127.0.0.1"}')

      c = Character.find_by(name: "player", server: "test")
      c.set(upload_source: Character::SERVER_SOURCE)
      c.reload
      json = c.to_json

      assert !json.include?("_id")
      assert !json.include?("ip_address")
      assert !json.include?("upload_source")

      resp = get("/test/player.json")

      assert resp.body.include?("player")
      assert !resp.body.include?("upload_source")
    end
  end

  describe "upload provenance" do
    before do
      Character.all.destroy
      @character = Character.unscoped.create!(name: "Prov", server: "ProvServer")
    end

    it "labels documents without a recorded source as plugin uploads" do
      get "/ProvServer/Prov"

      assert_equal 200, last_response.status
      section = last_response.body[/<div class="last_updated">.*?<\/div>/m]
      assert_includes section, "Decal Plugin"
      refute_includes section, "Direct Upload"
    end

    it "labels server-sourced documents as direct uploads" do
      @character.set(upload_source: Character::SERVER_SOURCE)

      get "/ProvServer/Prov"

      assert_equal 200, last_response.status
      section = last_response.body[/<div class="last_updated">.*?<\/div>/m]
      assert_includes section, "Direct Upload"
      refute_includes section, "Decal Plugin"
    end
  end
end
