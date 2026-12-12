require "test_helper"

class Journal::EditingTest < ActionDispatch::IntegrationTest
  include FakeDreamwidthHelper

  setup do
    sign_in_as users(:one)
    @connection = journal_dreamwidth_connections(:one_main)
    FakeDreamwidthClient.add_journal("example_journal", api_key: "fakeKeyOneMain0001",
      icons: [ dreamwidth_icon(id: 8, keywords: "bass"), dreamwidth_icon(id: 7, keywords: "me", default: true) ],
      access_lists: [ Dreamwidth::AccessList.new(id: 1, name: "Close friends"), Dreamwidth::AccessList.new(id: 2, name: "Work"),
                      Dreamwidth::AccessList.new(id: 3, name: "Family") ],
      entries: [
        dreamwidth_entry(id: 5, subject: "Monday", security: "access", tags: [ "days", "art" ], icon_keyword: "bass",
          body: "\n  Indented <b>text</b>\n\nand </textarea> more"),
        dreamwidth_entry(id: 6, security: "custom", filter_ids: [ 1, 3 ])
      ])
  end

  def save_entry(id = 5, community: nil, **fields)
    defaults = { subject: "Tuesday", body: "New text", tags: "days", icon: "bass", security: "access",
                 datetime_original: "2026-10-06T21:34",
                 datetime_parts: { month: "October", day: "6", year: "2026", hour: "21", minute: "34" } }
    patch journal_dw_entry_path(@connection, id, community: community), params: { entry: defaults.merge(fields).compact }
  end

  def saved
    FakeDreamwidthClient.calls.reverse.find { |method, _username, _args| method == :update_entry }&.last&.fetch(:attrs)
  end

  test "the page is filled with the entry as it was typed" do
    get journal_dw_edit_entry_path(@connection, 5)

    assert_response :success
    assert_select "h1", "Editing an entry in example_journal"
    assert_select "input[name='entry[subject]'][value='Monday']"
    assert_select "input[name='entry[tags]'][value='days, art']"
    assert_select "select#entry_icon option[selected][value='bass']"
    assert_select "select#entry_security option[selected][value='access']"
    assert_select "select#datetime_day option[selected]", "6"
    assert_select "select#datetime_hour option[selected]", "21"
    assert_select "input[type=submit][value='Save']"
    # The HTML parser drops the one line break the form helper puts first.
    assert_includes response.body, "\n\n  Indented &lt;b&gt;text&lt;/b&gt;\n\nand &lt;/textarea&gt; more</textarea>"
  end

  test "there's no Post to: an entry can't move" do
    get journal_dw_edit_entry_path(@connection, 5)

    assert_select "#entry_post_to, #entry_other_community", 0
    assert_select ".journal-details__label", "Poster"
  end

  test "an icon that's no longer in the list stays chosen, rather than becoming the default" do
    FakeDreamwidthClient.journals["example_journal"][:icons] = []
    get journal_dw_edit_entry_path(@connection, 5)

    assert_select "select#entry_icon option[selected][value='bass']"
  end

  test "saving sends what the page shows, and lands on the entry" do
    save_entry

    assert_equal({ subject: "Tuesday", text: "New text", tags: [ "days" ], icon: "bass", security: "access" }, saved)
    assert_redirected_to journal_dw_entry_path(@connection, 5)
    follow_redirect!
    assert_select ".flash--notice", "Journal entry was edited."
    assert_select "p strong", "Tuesday"
    assert_select "a[href=?]", journal_dw_edit_entry_path(@connection, 5), text: "Edit this entry again"
    assert_select "[data-journal-draft-clear-key-value=?]", "#{users(:one).id}:example_journal:5"
  end

  test "a custom-filtered entry names its filters, and saving keeps them" do
    get journal_dw_edit_entry_path(@connection, 6)
    assert_select "#entry_security", 0
    assert_select "p", "Custom Filter: Close friends, Family"

    save_entry(6, security: nil, shown_to: "Close friends, Family")

    assert_not saved.key?(:security)
    entry = FakeDreamwidthClient.journals["example_journal"][:entries].find { |candidate| candidate.id == 6 }
    assert_equal [ "custom", [ 1, 3 ] ], [ entry.security, entry.filter_ids ]
    follow_redirect!
    assert_select "p", "The entry is visible to your custom access filters Close friends, Family."
  end

  test "a failed save of a custom-filtered entry still names its filters" do
    save_entry(6, security: nil, shown_to: "Close friends, Family", body: "")

    assert_response :unprocessable_entity
    assert_nil saved
    assert_select "#entry_security", 0
    assert_select "p", "Custom Filter: Close friends, Family"
  end

  test "an entry without its raw text can't be edited, so it can't be overwritten" do
    FakeDreamwidthClient.journals["example_journal"][:entries] << dreamwidth_entry(id: 9, body: nil)
    get journal_dw_edit_entry_path(@connection, 9)

    assert_select "form.journal-write", 0
    assert_select "#entry-problem", /doesn't let example_journal edit that entry/
  end

  test "an entry that doesn't exist says so" do
    get journal_dw_edit_entry_path(@connection, 404)

    assert_select "#entry-problem", /doesn't have that entry/
  end

  test "when saving fails, everything typed comes back and it says whether it was saved" do
    { Dreamwidth::Client::Unavailable => /nothing was saved/,
      Dreamwidth::Client::TimedOut => /isn't clear whether your changes\s+were saved/,
      Dreamwidth::Client::Forbidden => /doesn't let example_journal edit/,
      Dreamwidth::Client::NotFound => /doesn't have that entry/,
      Dreamwidth::Client::Invalid.new("No.") => /didn't save it, and said: “No.”/ }.each do |failure, message|
      FakeDreamwidthClient.fail_posts_with(failure)
      save_entry

      assert_response :unprocessable_entity
      assert_select "#entry-problem", message
      assert_select "textarea[name='entry[body]']", "New text"
      assert_select "form[action=?]", journal_dw_entry_path(@connection, 5)
    end
    assert_not @connection.reload.failed?, "none of these mean the key is bad"
  end

  test "a community's entry is edited in the community" do
    FakeDreamwidthClient.add_community("a_community", members: [ "example_journal" ],
      entries: [ dreamwidth_entry(id: 2, security: "private") ])
    get journal_dw_edit_entry_path(@connection, 2, community: "a_community")

    assert_select "h1", "Editing an entry in a_community"
    assert_select "select#entry_security option[selected]", "Administrators"

    save_entry(2, community: "a_community")
    assert_redirected_to journal_dw_entry_path(@connection, 2, community: "a_community")
    assert_equal "New text", FakeDreamwidthClient.communities["a_community"][:entries].sole.body
  end

  test "someone else's journal is a 404" do
    sign_in_as users(:three)

    get journal_dw_edit_entry_path("example_journal", 5)
    assert_response :not_found
    save_entry
    assert_response :not_found
    assert_nil saved
  end

  test "Manage lists remembered communities, and removes them" do
    @connection.remember_community!("a_community")
    get journal_dw_connection_path(@connection)
    assert_select ".journal-communities strong", "a_community"

    delete journal_dw_community_path(@connection, "a_community")

    assert_redirected_to journal_dw_connection_path(@connection)
    assert_empty @connection.reload.communities
  end
end
