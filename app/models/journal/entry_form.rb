module Journal
  # What someone typed on the Write or Edit page, kept exactly as typed, so a
  # post that fails comes back with nothing lost. Turns it into what
  # Dreamwidth's API takes.
  class EntryForm
    include ActiveModel::Model
    include ActiveModel::Attributes

    # Dreamwidth's own limit; it rejects longer tags.
    MAX_TAG_LENGTH = 40

    # What "Show this entry to" can be, in Dreamwidth's words. Custom filters
    # join once Dreamwidth's API accepts them (dreamwidth/dreamwidth#3688).
    SECURITY_OPTIONS = {
      "public" => "Everyone (Public)",
      "access" => "Access List",
      "private" => "Private (Just You)"
    }.freeze

    # The same levels mean different people in a community: "private" there is
    # every administrator, so it mustn't say "Just You".
    COMMUNITY_SECURITY_OPTIONS = {
      "public" => "Everyone (Public)",
      "access" => "Members",
      "private" => "Administrators"
    }.freeze

    # "Post to" set to "Another community", named in other_community. No
    # Dreamwidth username can be "+", so it can't clash with one.
    OTHER_COMMUNITY = "+".freeze

    # What Dreamwidth calls the icon of an entry that doesn't name one.
    DEFAULT_ICON = "(default)".freeze

    attribute :subject, :string, default: ""
    attribute :body, :string, default: ""
    attribute :tags, :string, default: ""
    # An icon keyword, or blank for the journal's default icon.
    attribute :icon, :string, default: ""
    # Starts at private, so nothing is shown to anyone by accident. Blank when
    # editing an entry with custom filters: it's then left out, which keeps
    # the filters as they are.
    attribute :security, :string, default: "private"
    # "YYYY-MM-DDTHH:MM": in the person's own time zone on Write, and the
    # entry's own date, whatever zone that was in, on Edit.
    attribute :datetime, :string
    # What the date fields started as. If they weren't changed, a new entry is
    # dated at the moment it's posted, so a page left open for an hour still
    # posts at the right time, and an edited one keeps its date.
    attribute :datetime_original, :string
    # Where to post: blank for the journal itself, a community's name, or
    # OTHER_COMMUNITY.
    attribute :post_to, :string, default: ""
    attribute :other_community, :string, default: ""
    # The names of a custom-filtered entry's filters, only to show them.
    attribute :shown_to, :string, default: ""

    # Set by the controller, never from the form: the journal this is for, and
    # whether it's changing an entry that exists.
    attr_accessor :journal, :editing

    validates :body, presence: { message: "can't be empty" }
    validates :security, inclusion: { in: SECURITY_OPTIONS.keys, message: "isn't one of the options" },
      unless: :keeps_security?
    validate :datetime_is_a_date
    validate :tags_fit
    validate :community_is_clear, unless: :editing

    # The Edit page for an entry as Dreamwidth has it.
    def self.for_entry(entry, journal:, shown_to: nil)
      # Read and written as plain text, with no zone: it's the journal's own
      # time, not necessarily the person's.
      datetime = entry.datetime.to_s[/\A\d{4}-\d\d-\d\d \d\d:\d\d/]&.tr(" ", "T")
      datetime ||= Time.zone.now.strftime("%Y-%m-%dT%H:%M")

      new(
        journal: journal, editing: true,
        subject: entry.subject, body: entry.body, tags: entry.tags.join(", "),
        icon: (entry.icon_keyword unless entry.icon_keyword == DEFAULT_ICON).to_s,
        security: (entry.security if SECURITY_OPTIONS.key?(entry.security)).to_s,
        shown_to: shown_to.to_s, datetime: datetime, datetime_original: datetime
      )
    end

    def self.human_attribute_name(attribute, options = {})
      { body: "Entry text", datetime: "Date", other_community: "Community" }.fetch(attribute.to_sym) { super }
    end

    # True for an entry whose security the page can't show as an option.
    def keeps_security?
      editing && security.blank?
    end

    # The community being posted to, the way Dreamwidth stores its name, or
    # nil for the journal itself (even if its own name was typed).
    def community
      name = post_to == OTHER_COMMUNITY ? other_community : post_to
      name = DreamwidthConnection.normalize_value_for(:username, name.to_s)
      name.presence unless name == journal
    end

    def tag_list
      tags.to_s.split(",").map(&:strip).compact_blank.uniq
    end

    # The date fields as a time, for filling them in again. Only its parts are
    # used, so UTC, where every time exists: in a zone with summer time, one
    # that the clocks skipped would come back an hour out.
    def datetime_value
      (datetime.present? && ActiveSupport::TimeZone["UTC"].parse(datetime)) || Time.zone.now
    end

    def to_api
      editing ? changes_for_api : new_entry_for_api
    end

    private

    def new_entry_for_api
      {
        subject: subject.presence,
        text: text,
        security: security,
        tags: tag_list,
        icon: icon.presence,
        datetime: date_changed? ? api_datetime : Time.zone.now.strftime("%Y-%m-%d %H:%M")
      }.compact
    end

    # Anything left out keeps its current value on Dreamwidth, so what was
    # emptied has to be sent as empty, and what the page doesn't show (the
    # mood, comment settings and so on) isn't sent at all.
    def changes_for_api
      {
        subject: subject.to_s,
        text: text,
        tags: tag_list,
        icon: icon.to_s,
        security: security.presence,
        datetime: (api_datetime if date_changed?)
      }.compact
    end

    # Browsers send a text box's line breaks as CRLF.
    def text
      body.gsub("\r\n", "\n")
    end

    # On Write, the date is always sent (see to_api): left out, Dreamwidth
    # dates the entry in its own idea of the person's time zone.
    def date_changed?
      datetime.present? && datetime != datetime_original
    end

    def api_datetime
      datetime.tr("T", " ")
    end

    def datetime_is_a_date
      errors.add(:datetime, "isn't a real date") if datetime.blank? && datetime_original.present?
    end

    def tags_fit
      tag_list.select { |tag| tag.length > MAX_TAG_LENGTH }.each do |tag|
        errors.add(:tags, "can be up to #{MAX_TAG_LENGTH} characters each, and \"#{tag.truncate(50)}\" is #{tag.length}")
      end
    end

    # A community typed but not chosen is never guessed at: a wrong guess
    # shows the entry to the wrong people.
    def community_is_clear
      if post_to == OTHER_COMMUNITY && other_community.blank?
        errors.add(:other_community, "can't be empty when “Post to” is “Another community”")
      elsif post_to != OTHER_COMMUNITY && other_community.present?
        errors.add(:base, "You typed a community name, but “Post to” is set to #{post_to.presence || journal}. " \
          "Choose “Another community” to post there, or empty the community name.")
      elsif community && !community.match?(DreamwidthConnection::USERNAME_FORMAT)
        errors.add(:other_community, "must be 3 to 25 letters, numbers, underscores or hyphens")
      end
    end
  end
end
