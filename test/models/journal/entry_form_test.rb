require "test_helper"

class Journal::EntryFormTest < ActiveSupport::TestCase
  def form(**attrs)
    Journal::EntryForm.new({ body: "Hello", datetime: "2026-10-08T14:05", datetime_original: "2026-10-08T14:05" }.merge(attrs))
  end

  test "needs some entry text" do
    entry = form(body: "  ")

    assert_not entry.valid?
    assert_includes entry.errors.full_messages, "Entry text can't be empty"
  end

  test "tags are split on commas, trimmed, and repeats dropped" do
    assert_equal [ "*mood", "fan art", "monday" ], form(tags: " *mood, fan art,,monday , fan art ").tag_list
  end

  test "a tag over 40 characters is refused, naming it" do
    long = "a" * 41
    entry = form(tags: "fine, #{long}")

    assert_not entry.valid?
    assert entry.errors[:tags].first.include?(long)
  end

  test "a 40 character tag is fine" do
    assert form(tags: "a" * 40).valid?
  end

  test "to_api sends what Dreamwidth takes, leaving out what's blank" do
    api = form(subject: "", tags: "one, two", icon: "").to_api

    assert_equal({ text: "Hello", security: "private", tags: [ "one", "two" ] }, api.except(:datetime))
  end

  test "an unchanged date is sent as now in the person's time zone, not left to Dreamwidth's UTC" do
    travel_to Time.utc(2026, 10, 8, 16, 51) do
      Time.use_zone("Copenhagen") do
        assert_equal "2026-10-08 18:51", form.to_api[:datetime]
      end
    end
  end

  test "an unchanged date is the time of posting, not of opening the page" do
    travel_to Time.utc(2026, 10, 8, 17, 30) do
      Time.use_zone("Copenhagen") do
        assert_equal "2026-10-08 19:30", form(datetime: "2026-10-08T18:51", datetime_original: "2026-10-08T18:51").to_api[:datetime]
      end
    end
  end

  test "a changed date is sent in Dreamwidth's format" do
    assert_equal "2026-10-01 09:30", form(datetime: "2026-10-01T09:30").to_api[:datetime]
  end

  test "a date that isn't real is refused" do
    entry = form(datetime: nil)

    assert_not entry.valid?
    assert_includes entry.errors.full_messages, "Date isn't a real date"
  end

  test "starts at private, and takes each level but not custom, which Dreamwidth refuses" do
    assert_equal "private", Journal::EntryForm.new.security
    %w[public access private].each { |security| assert form(security: security).valid?, security }
    [ "custom", "", "friends" ].each { |security| assert_not form(security: security).valid?, security }
  end

  def community_form(**attrs)
    form(journal: "example_journal", **attrs)
  end

  test "with no community, it posts to the journal itself" do
    assert_nil community_form.community
  end

  test "a remembered community, or one typed, normalised as Dreamwidth stores it" do
    assert_equal "a_community", community_form(post_to: "a_community").community
    assert_equal "a_community", community_form(post_to: "+", other_community: " A-Community ").community
  end

  test "typing the journal's own name just means the journal" do
    entry = community_form(post_to: "+", other_community: "Example-Journal")
    assert entry.valid?
    assert_nil entry.community
  end

  test "a community typed but not chosen is refused rather than guessed at" do
    entry = community_form(other_community: "a_community")

    assert_not entry.valid?
    assert_match(/“Post to” is set to example_journal/, entry.errors.full_messages.first)
  end

  test "Another community needs a name, and a possible one" do
    assert_not community_form(post_to: "+").valid?
    assert_not community_form(post_to: "+", other_community: "not a name!").valid?
  end

  def dreamwidth_entry(**attrs)
    Dreamwidth::Entry.new(**{ id: 1, url: "", subject: "Hi", body: "Text", datetime: "2026-03-29 02:30:45", security: "access",
      tags: [ "one", "two" ], icon_keyword: "bass", icon_url: nil, filter_ids: [] }, **attrs)
  end

  def edit_form(**attrs)
    Journal::EntryForm.for_entry(dreamwidth_entry(**attrs), journal: "example_journal")
  end

  test "editing starts from the entry, and saving it unchanged leaves its date out" do
    entry = edit_form

    assert entry.valid?
    assert_equal({ subject: "Hi", text: "Text", tags: [ "one", "two" ], icon: "bass", security: "access" }, entry.to_api)
  end

  test "editing sends what was emptied as empty, so Dreamwidth doesn't keep it" do
    entry = edit_form
    entry.assign_attributes(subject: "", tags: "", icon: "")

    assert_equal({ subject: "", text: "Text", tags: [], icon: "", security: "access" }, entry.to_api)
  end

  test "editing a custom-filtered entry never sends its security, so the filters are kept" do
    entry = edit_form(security: "custom", filter_ids: [ 1 ])

    assert entry.valid?
    assert entry.keeps_security?
    assert_not entry.to_api.key?(:security)
  end

  test "editing sends a date that was changed" do
    entry = edit_form
    entry.datetime = "2026-03-28T02:30"

    assert_equal "2026-03-28 02:30", entry.to_api[:datetime]
  end

  test "an entry's time that the clocks skip in the person's own zone is shown as it is" do
    Time.use_zone("Copenhagen") do
      assert_equal "02:30", edit_form.datetime_value.strftime("%H:%M")
    end
  end

  test "line breaks are sent the way Dreamwidth stores them" do
    assert_equal "one\n\ntwo", form(body: "one\r\n\r\ntwo").to_api[:text]
  end

  test "the icon keyword is sent when one is chosen" do
    assert_equal "bass", form(icon: "bass").to_api[:icon]
  end
end
