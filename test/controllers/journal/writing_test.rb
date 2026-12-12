require "test_helper"

class Journal::WritingTest < ActionDispatch::IntegrationTest
  include FakeDreamwidthHelper

  setup do
    sign_in_as users(:one)
    @connection = journal_dreamwidth_connections(:one_main)
    FakeDreamwidthClient.add_journal("example_journal", api_key: "fakeKeyOneMain0001",
      icons: [ dreamwidth_icon(id: 8, keywords: [ "bass", "Music" ]), dreamwidth_icon(id: 9, keywords: "apple"),
        dreamwidth_icon(id: 7, keywords: "me", default: true) ],
      entries: [ dreamwidth_entry(id: 1) ])
  end

  def post_entry(**fields)
    now = "2026-10-08T14:05"
    defaults = { subject: "Hello", body: "Some <b>text</b>\n\nand more", tags: "one, two", icon: "", security: "private",
                 datetime_original: now, datetime_parts: { month: "October", day: "8", year: "2026", hour: "14", minute: "05" } }
    post journal_dw_entries_path(@connection), params: { entry: defaults.merge(fields) }
  end

  def posted
    FakeDreamwidthClient.calls.reverse.find { |method, _username, _args| method == :create_entry }&.last
  end

  test "the write page is headed as on Dreamwidth, and names the journal on the button" do
    get journal_dw_new_entry_path(@connection)

    assert_response :success
    assert_select "h1", "Post an entry"
    assert_select "input[type=submit][value='Post to: example_journal']"
  end

  test "a button beside Post goes back to the journal's entries" do
    get journal_dw_new_entry_path(@connection)

    assert_select "input[type=submit] + a.btn.btn--secondary[href=?]", journal_dw_entries_path(@connection),
      text: "Back to example_journal's entries"
  end

  test "it's all one pane, with the fields in Dreamwidth's order" do
    get journal_dw_new_entry_path(@connection)

    assert_select ".card", 1
    assert_equal [ "Post to", "Community", "Icon", "Subject", "Entry text", "Tags", "Show this entry to" ],
      css_select(".card label:not(.visually-hidden)").map { |label| label.text.strip }
  end

  test "icons are listed by keyword, (default) first, each with its image" do
    get journal_dw_new_entry_path(@connection)

    assert_equal [ "(default)", "apple", "bass", "me", "Music" ], css_select("select#entry_icon option").map(&:text)
    assert_select "select#entry_icon option[value='bass'][data-url='https://v2.dreamwidth.org/8/1']"
  end

  test "the journal's tags come with the page, sorted ignoring case" do
    FakeDreamwidthClient.journals["example_journal"][:tags] = [ "days", "*mood", "Art" ]
    get journal_dw_new_entry_path(@connection)

    list = css_select("script[type='application/json'][data-journal-tags-target='list']").first
    assert_equal [ "*mood", "Art", "days" ], JSON.parse(list.text)
  end

  test "a tag can't break out of the page's JSON" do
    FakeDreamwidthClient.journals["example_journal"][:tags] = [ "</script><b>x" ]
    get journal_dw_new_entry_path(@connection)

    assert_no_match "</script><b>", response.body
    list = css_select("script[data-journal-tags-target='list']").first
    assert_equal [ "</script><b>x" ], JSON.parse(list.text)
  end

  test "the default icon's image is shown to start with" do
    get journal_dw_new_entry_path(@connection)

    assert_select "img.journal-details__icon-image[src='https://v2.dreamwidth.org/7/1']"
  end

  test "Post to offers the journal, communities posted to before, and another" do
    @connection.remember_community!("a_community")
    get journal_dw_new_entry_path(@connection)

    assert_equal [ "example_journal", "a_community", "Another community" ], css_select("select#entry_post_to option").map(&:text)
    assert_select ".journal-details__community[hidden] input#entry_other_community"
  end

  test "Show this entry to offers each level, starting at private" do
    get journal_dw_new_entry_path(@connection)

    assert_equal [ "Everyone (Public)", "Access List", "Private (Just You)" ], css_select("select#entry_security option").map(&:text)
    assert_select "select#entry_security option[selected][value='private']"
  end

  test "posting to a community sends it there, remembers it, and shows the entry there" do
    FakeDreamwidthClient.add_community("a_community", members: [ "example_journal" ])
    post_entry(post_to: "+", other_community: "A-Community", security: "access")

    entry = FakeDreamwidthClient.communities["a_community"][:entries].sole
    assert_redirected_to journal_dw_entry_path(@connection, entry.id, community: "a_community")
    assert_equal [ "a_community" ], @connection.reload.communities
    follow_redirect!
    assert_select "h1", "Entry in a_community"
    assert_select "p", /visible to community members/
  end

  test "a community that won't take the post says so, and doesn't count against the key" do
    FakeDreamwidthClient.add_community("a_community")
    post_entry(post_to: "+", other_community: "a_community")

    assert_response :unprocessable_entity
    assert_select "#entry-problem", /doesn't let example_journal post in\s+a_community/
    assert_select "input[name='entry[other_community]'][value='a_community']"
    assert_select "textarea[name='entry[body]']", "Some <b>text</b>\n\nand more"
    assert_not @connection.reload.failed?
    assert_empty @connection.communities
  end

  test "a community that doesn't exist says so" do
    post_entry(post_to: "+", other_community: "no_such_place")

    assert_response :unprocessable_entity
    assert_select "#entry-problem", /doesn't have a community called\s+no_such_place/
  end

  test "a community typed but not chosen posts nothing" do
    post_entry(other_community: "a_community")

    assert_response :unprocessable_entity
    assert_nil posted
    assert_select "#entry-problem", /You typed a community name/
  end

  test "for a community, private is called what it is there: its administrators" do
    @connection.remember_community!("a_community")
    post_entry(post_to: "a_community", body: "")

    assert_equal [ "Everyone (Public)", "Members", "Administrators" ], css_select("select#entry_security option").map(&:text)
    assert_select "input[type=submit][value='Post to: a_community']"
  end

  test "a chosen icon stays chosen when the icons can't be listed" do
    FakeDreamwidthClient.fail_with(Dreamwidth::Client::Unavailable)
    post_entry(icon: "bass")

    assert_select "select#entry_icon option[selected][value='bass']"
  end

  test "the date fields start at now, in the person's time zone" do
    users(:one).update!(time_zone: "Tokyo")

    travel_to Time.utc(2026, 10, 8, 23, 30) do
      get journal_dw_new_entry_path(@connection)
    end

    assert_select "select#datetime_day option[selected]", "9"
    assert_select "select#datetime_hour option[selected]", "08"
    assert_select "input[name='entry[datetime_original]'][value='2026-10-09T08:30']"
  end

  test "posting sends Dreamwidth what was written and lands on the entry" do
    users(:one).update!(time_zone: "Copenhagen")
    travel_to(Time.utc(2026, 10, 8, 16, 51)) { post_entry }

    assert_equal({ subject: "Hello", text: "Some <b>text</b>\n\nand more", security: "private", tags: [ "one", "two" ],
                   datetime: "2026-10-08 18:51" }, posted)
    entry_id = FakeDreamwidthClient.journals["example_journal"][:entries].last.id
    assert_redirected_to journal_dw_entry_path(@connection, entry_id)
  end

  test "a changed date and a chosen icon are sent" do
    post_entry(icon: "bass", datetime_parts: { month: "September", day: "30", year: "2026", hour: "09", minute: "15" })

    assert_equal "2026-09-30 09:15", posted[:datetime]
    assert_equal "bass", posted[:icon]
  end

  test "the entry page shows what Dreamwidth saved" do
    post_entry
    follow_redirect!

    assert_select "h1", "Entry in example_journal"
    assert_select ".flash--notice", "Your entry has been posted."
    assert_select "p", /only you can see it/
    assert_select "p strong", "Hello"
    assert_select "a[href=?]", journal_dw_new_entry_path(@connection), text: "Post another entry"
    assert_select "a.btn.btn--secondary[href=?]", journal_dw_entries_path(@connection), text: "Back to example_journal's entries"
  end

  test "there's one draft per account, whichever journal it's for" do
    get journal_dw_new_entry_path(@connection)
    assert_select "form[data-journal-draft-key-value=?]", "#{users(:one).id}:new"

    FakeDreamwidthClient.add_journal("second_journal", api_key: "fakeKeyOneSecond0002")
    get journal_dw_new_entry_path("second_journal")
    assert_select "form[data-journal-draft-key-value=?]", "#{users(:one).id}:new"
  end

  test "after posting, the entry page clears that draft" do
    post_entry
    follow_redirect!

    assert_select "[data-controller='journal-draft-clear'][data-journal-draft-clear-key-value=?]",
      "#{users(:one).id}:new"
  end

  test "a failed post doesn't clear the draft" do
    FakeDreamwidthClient.fail_with(Dreamwidth::Client::Unavailable)
    post_entry

    assert_select "[data-controller='journal-draft-clear']", 0
  end

  test "posting counts as Dreamwidth accepting the key" do
    @connection.update!(verified_at: Time.zone.local(2026, 10, 7))
    travel_to(Time.zone.local(2026, 10, 8, 18, 51)) { post_entry }

    assert_equal Time.zone.local(2026, 10, 8, 18, 51), @connection.reload.verified_at
  end

  test "an entry with no subject says so" do
    post_entry(subject: "")
    follow_redirect!

    assert_select "p strong", "(no subject)"
  end

  test "empty entry text isn't sent, and the rest comes back" do
    post_entry(body: "  ", subject: "Keep me", tags: "keep, these")

    assert_response :unprocessable_entity
    assert_nil posted
    assert_select "#entry-problem", /Entry text can't be empty/
    assert_select "input[name='entry[subject]'][value='Keep me']"
    assert_select "input[name='entry[tags]'][value='keep, these']"
  end

  test "a tag that's too long isn't sent" do
    post_entry(tags: "fine, #{'x' * 41}")

    assert_response :unprocessable_entity
    assert_nil posted
    assert_select "#entry-problem", /up to 40 characters/
  end

  test "when Dreamwidth is unavailable, the writing comes back and it says nothing was posted" do
    FakeDreamwidthClient.fail_with(Dreamwidth::Client::Unavailable)
    post_entry

    assert_response :unprocessable_entity
    assert_select "#entry-problem", /nothing was posted/
    assert_select ".card #entry-problem", 0, "problems sit above the pane, like flash messages"
    assert_select "textarea[name='entry[body]']", "Some <b>text</b>\n\nand more"
  end

  test "when Dreamwidth doesn't answer in time, it says to check before posting again" do
    FakeDreamwidthClient.fail_with(Dreamwidth::Client::TimedOut)
    post_entry

    assert_response :unprocessable_entity
    assert_select "#entry-problem", /isn't clear whether your entry was\s+posted/
    assert_select "#entry-problem a[href=?][target='_blank']", journal_dw_entries_path(@connection)
    assert_select "textarea[name='entry[body]']", "Some <b>text</b>\n\nand more"
  end

  test "Dreamwidth's own reason is passed on" do
    FakeDreamwidthClient.fail_with(Dreamwidth::Client::Invalid.new("Bad format for request body."))
    post_entry

    assert_select "#entry-problem", /Bad format for request body/
  end

  test "a rejected key is recorded and the writing comes back" do
    FakeDreamwidthClient.fail_with(Dreamwidth::Client::KeyRejected)
    post_entry

    assert_response :unprocessable_entity
    assert @connection.reload.failed?
    assert_select "textarea[name='entry[body]']", "Some <b>text</b>\n\nand more"
  end

  test "custom security is refused: Dreamwidth can't take it yet" do
    post_entry(security: "custom")

    assert_response :unprocessable_entity
    assert_nil posted
  end

  test "someone else's journal is a 404 for writing too" do
    sign_in_as users(:three)

    get journal_dw_new_entry_path("example_journal")
    assert_response :not_found
  end

  test "the entries page links to writing" do
    get journal_dw_entries_path(@connection)

    assert_select "a[href=?]", journal_dw_new_entry_path(@connection), text: "Post an entry"
    assert_select ".journal-actions a.btn + a.btn.btn--secondary[href=?]", journal_root_path, text: "Back to your journals"
    assert_select "a[href=?]", journal_dw_connection_path(@connection), 0
  end
end
