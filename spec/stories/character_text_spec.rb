require_relative '../story_helper.rb'

describe "CharacterTextStory" do
  before do
    Character.all.destroy
  end

  def text(name)
    get "/test/#{name}.text"
    assert_equal 200, last_response.status
    last_response.body
  end

  it "renders a stub character" do
    Character.create(name: "Stub", server: "test")

    body = text("Stub")

    assert_includes body, "Stub is specialized in the following skills:"
    assert_includes body, "Stub is trained in the following skills:"
  end

  it "lists skills by training" do
    Character.create(name: "Skilled", server: "test", skills: {
      "war_magic" => {"name" => "war_magic", "training" => "Specialized"},
      "run" => {"name" => "run", "training" => "Trained"},
      "jump" => {"name" => "jump", "training" => "Unusable"}
    })

    specialized, trained = text("Skilled").split("is trained in the following skills:")

    assert_includes specialized, "- War Magic"
    assert_includes trained, "- Run"
    refute_includes trained, "- Jump"
  end

  it "renders skills without a name" do
    Character.create(name: "Unnamed", server: "test", skills: {
      "??" => {"training" => "Trained"},
      "run" => {"name" => "run", "training" => "Trained"}
    })

    assert_includes text("Unnamed"), "- Run"
  end

  it "renders a monarch without vassals" do
    Character.create(name: "Monarch", server: "test", monarch: {"name" => "Monarch"})

    assert_includes text("Monarch"), "Monarch is a monarch"
  end
end
