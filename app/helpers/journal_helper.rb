module JournalHelper
  # Dreamwidth's own words for each security level, as on its posting page.
  SECURITY_LABELS = Journal::EntryForm::SECURITY_OPTIONS.merge("custom" => "Custom Filter").freeze

  # Sets the page title, loads journal.css (only journal pages do), and keeps
  # Turbo from getting ahead of Dreamwidth:
  #
  # - no prefetching this page's links: every journal page asks Dreamwidth
  #   for something, so a hover mustn't;
  # - no cached snapshot shown on coming back: it would show what Dreamwidth
  #   said last time (or what was typed), then change to the fresh page. A
  #   moment's wait is better than content changing under someone.
  #
  # "dynamic" lets Turbo add the stylesheet arriving on a journal page and
  # remove it leaving, with no full page reload either way.
  def journal_page(title)
    content_for(:title) { "#{title} — Plural Profiles" }
    content_for(:head) do
      safe_join([
        stylesheet_link_tag("journal", "data-turbo-track": "dynamic"),
        tag.meta(name: "turbo-prefetch", content: "false"),
        tag.meta(name: "turbo-cache-control", content: "no-cache")
      ])
    end
  end

  # Journal addresses use hyphens where usernames have underscores.
  def dreamwidth_journal_url(username)
    "https://#{username.tr('_', '-')}.dreamwidth.org/"
  end

  # Links to Dreamwidth open in a new tab, since they leave Plural Profiles.
  # Marked with ↗ the way the site marks its other new-tab links, plus words
  # for screen readers, which skip the arrow.
  def dreamwidth_link_to(url, **options, &block)
    link_to url, target: "_blank", rel: "noopener", **options do
      safe_join([
        capture(&block),
        " ",
        tag.span("↗", aria: { hidden: "true" }),
        tag.span(" (opens in a new tab)", class: "visually-hidden")
      ])
    end
  end

  # A journal named the way Dreamwidth names one: its userhead icon (a person,
  # or a globe for a community), then the username in bold, linking to the
  # journal. The icon is decoration; the name says it all. The icons are our
  # own copies, credited in app/assets/images/dreamwidth/README.md.
  def dreamwidth_journal_link(username, community: false)
    userhead = community ? "dreamwidth/community.png" : "dreamwidth/user.png"
    dreamwidth_link_to dreamwidth_journal_url(username), class: "dreamwidth-journal-link" do
      image_tag(userhead, alt: "", class: "dreamwidth-journal-link__userhead", width: 16, height: 16) +
        tag.strong(username)
    end
  end

  def dreamwidth_security_label(security)
    SECURITY_LABELS.fetch(security.to_s, security.to_s.humanize)
  end

  # The Icon dropdown: "(default)" first, then every keyword. Each option
  # carries its icon's image address, for the preview to show.
  #
  # The one selected is always there, even if it isn't in the list (its icon
  # was deleted, or Dreamwidth didn't send the icons): otherwise saving an
  # edit would quietly change it to the default.
  def journal_icon_options(icons, default_icon_url, selected)
    options = [ [ Journal::EntryForm::DEFAULT_ICON, "", { data: { url: default_icon_url } } ] ] +
      icons.map { |keyword, url| [ keyword, keyword, { data: { url: url } } ] }
    options << [ selected, selected ] if selected.present? && icons.none? { |keyword, _url| keyword == selected }
    options_for_select(options, selected)
  end

  # The "Post to" dropdown: the journal, the communities posted to before, and
  # a way to name another.
  def journal_post_to_options(connection, selected)
    options = [ [ connection.username, "" ], *connection.communities,
                [ "Another community", Journal::EntryForm::OTHER_COMMUNITY ] ]
    options_for_select(options, selected)
  end

  # The "Show this entry to" dropdown. Each option carries its name for a
  # journal and for a community, where the levels mean different people, so the
  # names can follow "Post to" (journal_post_to_controller.js).
  def journal_security_options(selected, community:)
    in_community = Journal::EntryForm::COMMUNITY_SECURITY_OPTIONS
    options = Journal::EntryForm::SECURITY_OPTIONS.map do |value, label|
      [ community ? in_community.fetch(value) : label, value,
        { data: { journal_label: label, community_label: in_community.fetch(value) } } ]
    end
    options_for_select(options, selected)
  end

  # The journal's tags for the suggestions on the Write and Edit pages. json_escape
  # keeps a tag like "</script>" from ending the script early.
  def journal_tags_json_tag(tags)
    tag.script(json_escape(tags.to_json).html_safe, type: "application/json", data: { "journal-tags-target": "list" })
  end

  # A username that can wrap after its underscores ("example_" / "journal"),
  # rather than mid-word, where space is tight.
  def journal_wrappable_username(username)
    safe_join(username.split(/(?<=_)/).flat_map { |part| [ part, tag.wbr ] }[0...-1])
  end

  # Who can see an entry, in a sentence, as Dreamwidth says it after posting.
  def dreamwidth_entry_visibility(security, community: false, filter_names: nil)
    case security.to_s
    when "public" then "The entry is visible to everyone."
    when "access" then community ? "The entry is visible to community members." : "The entry is visible to your access list."
    when "private" then community ? "The entry is only visible to community administrators." : "The entry is private: only you can see it."
    when "custom"
      names = " #{filter_names.join(', ')}" if filter_names.present?
      "The entry is visible to your custom access #{'filter'.pluralize(filter_names&.size || 2)}#{names}."
    else "The entry's security is “#{security}”."
    end
  end

  # Dreamwidth's "2026-10-06 21:34:00" is the journal's own local time with no
  # zone, so it's shown as is, never converted.
  def dreamwidth_entry_date(datetime)
    DateTime.strptime(datetime.to_s, "%Y-%m-%d %H:%M:%S").strftime("%-d %B %Y, %H:%M")
  rescue Date::Error
    datetime.to_s
  end
end
