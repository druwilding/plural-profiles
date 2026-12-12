require "application_system_test_case"

class JournalTest < ApplicationSystemTestCase
  include FakeDreamwidthHelper

  setup do
    @user = users(:one)
    FakeDreamwidthClient.add_journal("example_journal", api_key: "fakeKeyOneMain0001",
      entries: [ dreamwidth_entry(id: 1, subject: "Monday thoughts") ])
    FakeDreamwidthClient.add_journal("second_journal", api_key: "fakeKeyOneSecond0002",
      entries: [ dreamwidth_entry(id: 2, subject: "Second journal's entry") ])
    FakeDreamwidthClient.add_journal("brand_new", api_key: "brandNewKey123",
      entries: [ dreamwidth_entry(id: 3, subject: "Hello from the new one") ])
  end

  test "connect a journal from the nav, then see its entries" do
    sign_in_via_browser
    within(".site-header nav") { click_link "Journal" }
    click_link "Connect another Dreamwidth journal"

    fill_in "Dreamwidth username", with: "Brand-New"
    fill_in "API key", with: "brandNewKey123"
    click_button "Connect"

    assert_selector "h1", text: "brand_new's entries"
    assert_text "Connected brand_new."
    assert_text "Hello from the new one"
  end

  test "a wrong key keeps the username and explains" do
    sign_in_via_browser
    visit journal_connect_path

    fill_in "Dreamwidth username", with: "brand_new"
    fill_in "API key", with: "notTheKey"
    click_button "Connect"

    assert_selector "#connection-problem", text: "Dreamwidth didn't accept that key"
    assert_field "Dreamwidth username", with: "brand_new"
    assert_field "API key", with: ""
  end

  test "switching journals with the Your journals links on Manage" do
    sign_in_via_browser
    visit journal_dw_connection_path("example_journal")
    assert_selector "h1", text: "Manage example_journal"
    assert_selector ".your-journals a[aria-current='page']", text: "example_journal"

    within(".your-journals") { click_link "second_journal" }

    assert_selector "h1", text: "second_journal's entries"
    assert_text "Second journal's entry"
    assert_no_text "Monday thoughts"
  end

  test "write a private entry, post it, and see what Dreamwidth saved" do
    sign_in_via_browser
    visit journal_dw_entries_path("example_journal")
    click_link "Post an entry"

    assert_selector "h1", text: "Post an entry"
    fill_in "Subject", with: "Tuesday thoughts"
    fill_in "Entry text", with: "First paragraph.\n\nSecond one."
    fill_in "Tags", with: "days, thoughts"
    click_button "Post to: example_journal"

    assert_selector "h1", text: "Entry in example_journal"
    assert_text "Your entry has been posted."
    assert_text "only you can see it"
    assert_selector "strong", text: "Tuesday thoughts"
    posted = FakeDreamwidthClient.journals["example_journal"][:entries].last
    assert_equal "First paragraph.\n\nSecond one.", posted.body
    assert_equal [ "days", "thoughts" ], posted.tags
  end

  test "coming back to write again doesn't flash up what was typed before" do
    sign_in_via_browser
    visit journal_dw_entries_path("example_journal")
    click_link "Post an entry"
    assert_selector "h1", text: "Post an entry"
    fill_in "Subject", with: "Half-written"
    fill_in "Entry text", with: "Not finished"
    click_link "Back to example_journal's entries"
    assert_selector "h1", text: "example_journal's entries"

    # A cached snapshot would be rendered first, as a preview, with the old
    # text in it; without one, the old text never appears.
    page.execute_script(<<~JS)
      window.sawOldText = false
      document.addEventListener("turbo:render", () => {
        const subject = document.getElementById("entry_subject")
        if (subject && subject.value === "Half-written") window.sawOldText = true
      })
    JS
    click_link "Post an entry"

    assert_selector "h1", text: "Post an entry"
    assert_field "Subject", with: ""
    assert_equal false, page.evaluate_script("window.sawOldText")
  end

  def start_writing_and_leave(subject: "Half-written", body: "Not finished yet")
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"
    fill_in "Subject", with: subject
    fill_in "Entry text", with: body
    click_link "Back to example_journal's entries"
    assert_selector "h1", text: "example_journal's entries"
  end

  def journal_draft_keys
    page.evaluate_script("Object.keys(localStorage).filter(key => key.startsWith('journal-draft:'))")
  end

  test "leaving the Write page keeps a draft, and coming back offers it" do
    sign_in_via_browser
    start_writing_and_leave
    click_link "Post an entry"

    assert_text "You have an unsent draft from"
    assert_field "Subject", with: ""
    click_button "Restore it"

    assert_field "Subject", with: "Half-written"
    assert_field "Entry text", with: "Not finished yet"
    assert_no_text "You have an unsent draft"
  end

  test "a draft started in one journal is offered in another" do
    sign_in_via_browser
    start_writing_and_leave
    visit journal_dw_new_entry_path("second_journal")

    assert_text "You have an unsent draft from"
    click_button "Restore it"
    assert_field "Subject", with: "Half-written"
    assert_selector "input[type=submit][value='Post to: second_journal']"
  end

  test "a draft's icon comes back where that journal has it, and stays at (default) where it doesn't" do
    FakeDreamwidthClient.journals["example_journal"][:icons] = [ dreamwidth_icon(id: 8, keywords: "bass") ]
    FakeDreamwidthClient.journals["second_journal"][:icons] = [ dreamwidth_icon(id: 9, keywords: "apple") ]
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"
    fill_in "Entry text", with: "With an icon"
    select "bass", from: "Icon"
    click_link "Back to example_journal's entries"

    visit journal_dw_new_entry_path("second_journal")
    click_button "Restore it"
    assert_field "Entry text", with: "With an icon"
    assert_select "Icon", selected: "(default)"
    click_link "Back to second_journal's entries"

    visit journal_dw_new_entry_path("example_journal")
    click_button "Restore it"
    assert_select "Icon", selected: "bass"
    assert_selector ".journal-details__icon-image[src='https://v2.dreamwidth.org/8/1']", visible: :all
    click_link "Back to example_journal's entries"

    # Choosing an icon in the other journal replaces the one carried along.
    visit journal_dw_new_entry_path("second_journal")
    click_button "Restore it"
    select "apple", from: "Icon"
    click_link "Back to second_journal's entries"
    visit journal_dw_new_entry_path("example_journal")
    click_button "Restore it"
    assert_select "Icon", selected: "(default)"
  end

  test "discarding a draft removes it" do
    sign_in_via_browser
    start_writing_and_leave
    click_link "Post an entry"

    click_button "Discard it"
    assert_no_text "You have an unsent draft"
    assert_empty journal_draft_keys

    click_link "Back to example_journal's entries"
    click_link "Post an entry"
    assert_selector "h1", text: "Post an entry"
    assert_no_text "You have an unsent draft"
  end

  test "typing while a draft is on offer doesn't overwrite it" do
    sign_in_via_browser
    start_writing_and_leave
    click_link "Post an entry"
    assert_text "You have an unsent draft from"

    fill_in "Subject", with: "Something else"
    assert_text "Restore or discard the draft above"
    click_link "Back to example_journal's entries"
    click_link "Post an entry"
    click_button "Restore it"

    assert_field "Subject", with: "Half-written"
  end

  test "Ctrl+S saves a draft and says so" do
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"
    fill_in "Entry text", with: "Saving this"

    find_field("Entry text").send_keys([ :control, "s" ])

    assert_selector ".journal-draft-status", text: /\AAutosaved draft at \d\d:\d\d:\d\d\z/
    assert_selector "[aria-live='polite']", text: /Autosaved draft at/, visible: :all
    assert_equal 1, journal_draft_keys.size
  end

  test "it saves on its own after a pause in typing" do
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"

    fill_in "Entry text", with: "Typing away"

    assert_selector ".journal-draft-status", text: /Autosaved draft at/, wait: 5
  end

  test "a changed date comes back with the draft; an unchanged one stays at now" do
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"
    fill_in "Entry text", with: "Backdated"
    select "March", from: "Month"
    click_link "Back to example_journal's entries"
    click_link "Post an entry"
    click_button "Restore it"
    assert_select "Month", selected: "March"

    fill_in "Entry text", with: "Not backdated"
    select Time.current.strftime("%B"), from: "Month"
    click_link "Back to example_journal's entries"
    click_link "Post an entry"
    click_button "Restore it"
    assert_field "Entry text", with: "Not backdated"
    assert_select "Month", selected: Time.current.strftime("%B")
  end

  test "posting clears the draft" do
    sign_in_via_browser
    start_writing_and_leave(subject: "Posting this")
    click_link "Post an entry"
    click_button "Restore it"

    click_button "Post to: example_journal"
    assert_text "Your entry has been posted."
    assert_empty journal_draft_keys

    click_link "Post another entry"
    assert_selector "h1", text: "Post an entry"
    assert_no_text "You have an unsent draft"
  end

  test "signing out clears the account's journal drafts" do
    sign_in_via_browser
    start_writing_and_leave
    assert_equal 1, journal_draft_keys.size

    within(".site-header nav") { click_link "Sign out" }
    assert_link "Sign in"
    assert_empty journal_draft_keys
  end

  test "while posting, the Post button is disabled but keeps its text" do
    FakeDreamwidthClient.post_delay = 1.5
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    fill_in "Entry text", with: "Slowly"

    click_button "Post to: example_journal"

    assert_selector "input[type=submit][value='Post to: example_journal'][disabled]"
    assert_text "Your entry has been posted."
  end

  test "edit an entry from the list, and see what Dreamwidth saved" do
    sign_in_via_browser
    visit journal_dw_entries_path("example_journal")
    click_link "Edit Monday thoughts"

    assert_selector "h1", text: "Editing an entry in example_journal"
    assert_field "Entry text", with: "Body of 1"
    fill_in "Entry text", with: "Better words"
    click_button "Save"

    assert_text "Journal entry was edited."
    assert_link "Edit this entry again"
    entry = FakeDreamwidthClient.journals["example_journal"][:entries].sole
    assert_equal [ "Monday thoughts", "Better words", "2026-10-06 21:34:00" ], [ entry.subject, entry.body, entry.datetime ]
    assert_empty journal_draft_keys
  end

  test "looking at an entry without changing it keeps no draft" do
    sign_in_via_browser
    visit journal_dw_edit_entry_path("example_journal", 1)
    assert_selector "h1", text: "Editing an entry"

    click_link "Back to example_journal's entries"

    assert_selector "h1", text: "example_journal's entries"
    assert_empty journal_draft_keys
  end

  test "an unfinished edit is kept as its own draft, apart from Write's" do
    sign_in_via_browser
    visit journal_dw_edit_entry_path("example_journal", 1)
    assert_selector "h1", text: "Editing an entry"
    fill_in "Entry text", with: "Half-changed"
    click_link "Back to example_journal's entries"
    assert_selector "h1", text: "example_journal's entries"

    click_link "Post an entry"
    assert_selector "h1", text: "Post an entry"
    assert_no_text "You have an unsent draft"

    visit journal_dw_edit_entry_path("example_journal", 1)
    assert_text "You have an unsent draft from"
    assert_field "Entry text", with: "Body of 1"
    click_button "Restore it"
    assert_field "Entry text", with: "Half-changed"
  end

  test "leaving after a failed save keeps the changes as a draft" do
    sign_in_via_browser
    visit journal_dw_edit_entry_path("example_journal", 1)
    assert_selector "h1", text: "Editing an entry"
    fill_in "Entry text", with: "Not saved yet"
    FakeDreamwidthClient.fail_posts_with(Dreamwidth::Client::Unavailable)
    click_button "Save"
    assert_text "nothing was saved"
    assert_no_text "You have an unsent draft"

    click_link "Back to example_journal's entries"
    assert_selector "h1", text: "example_journal's entries"
    visit journal_dw_edit_entry_path("example_journal", 1)

    click_button "Restore it"
    assert_field "Entry text", with: "Not saved yet"
  end

  test "the button and who can see it follow Post to" do
    journal_dreamwidth_connections(:one_main).remember_community!("a_community")
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"
    assert_no_field "Community"

    select "a_community", from: "Post to"
    assert_button "Post to: a_community"
    assert_select "Show this entry to", options: [ "Everyone (Public)", "Members", "Administrators" ]

    select "Another community", from: "Post to"
    fill_in "Community", with: "new_place"
    assert_button "Post to: new_place"

    select "example_journal", from: "Post to"
    assert_no_field "Community"
    assert_button "Post to: example_journal"
    assert_select "Show this entry to", options: [ "Everyone (Public)", "Access List", "Private (Just You)" ]
  end

  test "a community name typed and then decided against doesn't get in the way" do
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"
    select "Another community", from: "Post to"
    fill_in "Community", with: "new_place"
    select "example_journal", from: "Post to"
    fill_in "Entry text", with: "Just for here"

    click_button "Post to: example_journal"

    assert_selector "h1", text: "Entry in example_journal"
    assert_text "only you can see it"
  end

  test "choosing an icon shows it straight away" do
    FakeDreamwidthClient.journals["example_journal"][:icons] = [ dreamwidth_icon(id: 8, keywords: "bass") ]
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"
    assert_no_selector ".journal-details__icon-image", visible: true

    select "bass", from: "Icon"

    assert_selector ".journal-details__icon-image[src='https://v2.dreamwidth.org/8/1']", visible: :all
    assert_equal false, page.evaluate_script("document.querySelector('.journal-details__icon-image').hidden")
  end

  test "the spinner goes once the chosen icon has loaded, or failed to" do
    FakeDreamwidthClient.journals["example_journal"][:icons] = [ dreamwidth_icon(id: 8, keywords: "bass") ]
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"

    # Dreamwidth is unreachable in browser tests, so the image fails at once.
    select "bass", from: "Icon"

    assert_no_selector ".journal-details__icon--loading"
    assert_selector ".journal-details__spinner", visible: :hidden
  end

  test "typing one character suggests every tag starting with it, and only those" do
    FakeDreamwidthClient.journals["example_journal"][:tags] = [ "*mood", "art", "days", "Diary", "Monday", "today" ]
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"

    find_field("Tags").send_keys("d")

    assert_selector "[role='listbox'][aria-label='Matching tags']"
    assert_equal [ "days", "Diary" ], all("[role='option']").map(&:text)
    assert_selector "[role='option'][aria-selected='true']", text: "days"
    assert_equal "true", find_field("Tags")["aria-expanded"]
  end

  test "choosing a tag adds it with a comma, and it isn't suggested again" do
    FakeDreamwidthClient.journals["example_journal"][:tags] = [ "*mood", "days", "Monday" ]
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"
    field = find_field("Tags")

    field.send_keys("*m", :enter)
    assert_field "Tags", with: "*mood, "
    assert_no_selector "[role='listbox']"

    field.send_keys("m", :down, :tab)
    assert_field "Tags", with: "*mood, Monday, "

    field.send_keys("o")
    assert_no_selector "[role='listbox']"
  end

  test "Enter in the tag list chooses rather than posting" do
    FakeDreamwidthClient.journals["example_journal"][:tags] = [ "days" ]
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"
    fill_in "Entry text", with: "Hello"

    find_field("Tags").send_keys("da", :enter)

    assert_field "Tags", with: "days, "
    assert_selector "h1", text: "Post an entry"
    assert_not FakeDreamwidthClient.calls.any? { |method, _username, _args| method == :create_entry }
  end

  test "Escape closes the tag list until something else is typed" do
    FakeDreamwidthClient.journals["example_journal"][:tags] = [ "days", "daisies" ]
    sign_in_via_browser
    visit journal_dw_new_entry_path("example_journal")
    assert_selector "h1", text: "Post an entry"
    field = find_field("Tags")

    field.send_keys("d")
    assert_selector "[role='listbox']"
    field.send_keys(:escape)
    assert_no_selector "[role='listbox']"

    field.send_keys("a")
    assert_equal [ "daisies", "days" ].sort, all("[role='option']").map(&:text).sort
  end

  test "journal.css comes with journal pages and goes when leaving them" do
    sign_in_via_browser
    within(".site-header nav") { click_link "Journal" }
    assert_selector "h1", text: "Your journals"
    assert_selector "link[rel='stylesheet'][href*='/journal-']", visible: false

    within(".site-header nav") { click_link "Themes" }
    assert_selector "h1", text: "Themes"
    assert_no_selector "link[rel='stylesheet'][href*='/journal-']", visible: false
  end

  test "the current journal stays marked in forced colours" do
    sign_in_via_browser
    visit journal_dw_connection_path("example_journal")
    assert_selector "h1", text: "Manage example_journal"

    with_forced_colors do
      decoration = page.evaluate_script(
        "getComputedStyle(document.querySelector(\".your-journals a[aria-current='page']\")).textDecorationLine"
      )
      assert_equal "underline", decoration
    end
  end
end
