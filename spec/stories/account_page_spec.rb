require_relative '../story_helper.rb'

describe "AccountPageStory" do
  GROUPS = %w[general allegiance attributes skills augmentations auras ratings other].freeze

  before do
    Character.all.destroy
  end

  def every_column
    GROUPS.to_h { |group| [group, AccountHelper.fields_for(group.to_sym).map { |field| field[:name] }] }
  end

  def row(name)
    last_response.body[/<a href="\/test\/#{name}">.*?<\/tr>/m]
      .scan(/<td(?: class="center")?>(.*?)<\/td>/m).flatten.map(&:strip)
  end

  it "shows every column for characters without any stats" do
    Character.create(name: "Empty", server: "test", account_name: "acct")

    get '/account/acct', every_column

    assert_equal 200, last_response.status
    assert_includes last_response.body, '<a href="/test/Empty">'
  end

  it "leaves only the missing stats blank" do
    Character.create(
      name: "Partial", server: "test", account_name: "acct",
      attribs: {"strength" => {"base" => 100}},
      vitals: {"??" => {"base" => 28}, "stamina" => {"base" => 55}},
      skills: {"run" => {"base" => 60}},
      properties: {"218" => 1}
    )

    get '/account/acct', attributes: %w[attribs_strength attribs_self vitals_health vitals_stamina],
      skills: %w[skills_run skills_jump], augmentations: %w[218 219]

    assert_equal 200, last_response.status
    assert_equal ["test", "100", "", "", "55", "60", "", "1", ""], row("Partial")
  end
end
