module Journal
  class EntriesController < ApplicationController
    include CreatedAtPartsParsing

    PER_PAGE = 10

    # Generous: only there to stop a runaway loop, not to limit writing. Even
    # then, the writing comes back with the page, as for any failed post.
    rate_limit to: 30, within: 1.minute, only: %i[create update], with: -> { render_rate_limited }

    before_action :set_connection
    before_action :set_community, only: %i[show edit update]

    helper_method :per_page

    # Fetched live every time: there's no local copy of anyone's entries.
    #
    # The GETs here record whether Dreamwidth accepted the key. That's safe
    # only because journal links never prefetch (Turbo would otherwise ask
    # Dreamwidth on hover), and it only ever records what Dreamwidth said.
    def index
      @offset = [ params[:offset].to_i, 0 ].max
      # One more than a page, to know whether there's an older page at all.
      entries = dreamwidth_client.entries(count: per_page + 1, offset: @offset)
      @has_older = entries.size > per_page
      @entries = entries.first(per_page)
      @connection.record_success!
      @icon_url = journal_icon_url
    rescue Dreamwidth::Client::Error => error
      @problem = problem_for(error)
    end

    def new
      now = Time.zone.now.strftime("%Y-%m-%dT%H:%M")
      @form = EntryForm.new(journal: @connection.username, datetime: now, datetime_original: now)
      load_choices
    end

    def create
      @form = submitted_form
      return render_form if @form.invalid?

      @community = @form.community
      posted = dreamwidth_client.create_entry(@form.to_api, journal: entry_journal)
      @connection.record_success!
      @connection.remember_community!(@community) if @community
      # It's on Dreamwidth now, so the next page clears the draft.
      flash[:clear_journal_draft] = journal_draft_key

      if posted.id
        redirect_to journal_dw_entry_path(@connection, posted.id, community: @community), notice: "Your entry has been posted."
      else
        redirect_to journal_dw_entries_path(@connection), notice: posted.message.presence || "Your entry has been sent to Dreamwidth."
      end
    rescue Dreamwidth::Client::Error => error
      render_failed(error)
    end

    # Where Write and Edit land: what Dreamwidth actually saved, read back
    # rather than echoed from the form, so a surprise shows here.
    def show
      @entry = dreamwidth_client.entry(params[:id], journal: entry_journal)
      @connection.record_success!
      @filter_names = filter_names_for(@entry)
    rescue Dreamwidth::Client::NotFound
      @problem = :entry_gone
    rescue Dreamwidth::Client::Error => error
      @problem = problem_for(error)
    end

    def edit
      entry = dreamwidth_client.entry(params[:id], journal: entry_journal)
      @connection.record_success!
      # Without the text as it was typed, there's nothing safe to edit:
      # saving would replace the entry with whatever we had instead.
      return @problem = :not_editable if entry.body.nil?

      @form = EntryForm.for_entry(entry, journal: @connection.username, shown_to: filter_names_for(entry)&.join(", "))
      load_choices
    rescue Dreamwidth::Client::NotFound
      @problem = :entry_gone
    rescue Dreamwidth::Client::Error => error
      @problem = problem_for(error)
    end

    def update
      @form = submitted_form
      return render_form if @form.invalid?

      dreamwidth_client.update_entry(params[:id], @form.to_api, journal: entry_journal)
      @connection.record_success!
      flash[:clear_journal_draft] = entry_draft_key
      flash[:journal_entry_edited] = true
      redirect_to journal_dw_entry_path(@connection, params[:id], community: @community), notice: "Journal entry was edited."
    rescue Dreamwidth::Client::NotFound
      @problem = :entry_gone
      render_form
    rescue Dreamwidth::Client::Error => error
      render_failed(error)
    end

    private

    # Dreamwidth doesn't say how many entries there are, so there are no page
    # numbers: just older and newer. To see the paging with only a few
    # entries, set JOURNAL_ENTRIES_PER_PAGE in development
    # (JOURNAL_ENTRIES_PER_PAGE=3 bin/dev). It can be lower than PER_PAGE, not higher.
    def per_page
      return PER_PAGE unless Rails.env.development?

      Integer(ENV.fetch("JOURNAL_ENTRIES_PER_PAGE", PER_PAGE)).clamp(1, PER_PAGE)
    end

    # The community an existing entry is in, from the URL, if it isn't in the
    # journal itself.
    def set_community
      name = DreamwidthConnection.normalize_value_for(:username, params[:community].to_s)
      @community = name if name.match?(DreamwidthConnection::USERNAME_FORMAT) && name != @connection.username
    end

    # The Dreamwidth journal the entry is in.
    def entry_journal
      @community || @connection.username
    end
    helper_method :entry_journal

    def entry_draft_key
      journal_draft_key(params[:id], entry_journal)
    end
    helper_method :entry_draft_key

    def submitted_form
      EntryForm.new(**entry_params.to_h.symbolize_keys, journal: @connection.username, editing: action_name == "update")
    end

    def entry_params
      permitted = params.expect(entry: [ :subject, :body, :tags, :icon, :security, :datetime_original,
                                         :post_to, :other_community, :shown_to,
                                         datetime_parts: %i[month day year hour minute] ])
      # An edited entry with custom filters has no security field. Said
      # outright, rather than left to the form's default of private.
      permitted[:security] ||= "" if action_name == "update"
      permitted.merge(datetime: parse_created_at_parts(permitted.delete(:datetime_parts)))
    end

    # Never a redirect: the person's writing has to come back with the page.
    def render_form
      load_choices
      render @form.editing ? :edit : :new, status: :unprocessable_entity
    end

    def render_failed(error)
      if error.is_a?(Dreamwidth::Client::Invalid)
        @problem = :invalid
        @problem_message = error.message
      else
        @problem = problem_for(error)
      end
      render_form
    end

    # The rate limit runs before the before_actions, so it does their work
    # itself.
    def render_rate_limited
      set_connection
      set_community
      @form = submitted_form
      @problem = :rate_limited
      render_form
    end

    # What the Write and Edit pages offer: icons to choose from, and tags to
    # suggest. Either can fail on its own; the page still works without them.
    # A rejected key is recorded and shown, as on the other pages.
    def load_choices
      load_icons
      load_tags
    end

    # Sorted the way they're suggested: ignoring case.
    def load_tags
      @tags = dreamwidth_client.tags.sort_by(&:downcase)
    rescue Dreamwidth::Client::KeyRejected, Dreamwidth::Client::Forbidden
      @problem ||= key_problem
      @tags = []
    rescue Dreamwidth::Client::Error
      @tags = []
    end

    # The icons to choose from, by keyword, and the default icon's image.
    def load_icons
      icons = dreamwidth_client.icons
      @default_icon_url = icons.find(&:default)&.url
      @icons = icons.flat_map do |icon|
        icon.keywords.map { |keyword| [ keyword, icon.url ] }
      end.sort_by { |keyword, _url| keyword.downcase }
    rescue Dreamwidth::Client::KeyRejected, Dreamwidth::Client::Forbidden
      @problem ||= key_problem
      @icons = []
    rescue Dreamwidth::Client::Error
      @icons = []
    end

    # The names of the filters a custom entry is shown to, or nil if it isn't
    # custom or Dreamwidth doesn't say. Only asked for when there are some.
    def filter_names_for(entry)
      return if entry.filter_ids.empty?

      dreamwidth_client.access_lists.select { |list| entry.filter_ids.include?(list.id) }.map(&:name).presence
    rescue Dreamwidth::Client::Error
      nil
    end

    def problem_for(error)
      case error
      when Dreamwidth::Client::KeyRejected then key_problem
      when Dreamwidth::Client::Forbidden then forbidden_problem
      when Dreamwidth::Client::NotFound then @community ? :community_gone : :journal_gone
      when Dreamwidth::Client::TimedOut then :timed_out
      else :unavailable
      end
    end

    # In the journal itself, "not allowed" means the key is for someone else.
    # In a community it's about the community, and the key is fine. The same
    # goes for saving an edit, which Dreamwidth only refuses this way for an
    # entry someone else posted.
    def forbidden_problem
      if action_name == "update"
        :not_editable
      elsif @community
        action_name == "create" ? :community_refused : :community_hidden
      else
        key_problem
      end
    end

    def key_problem
      @connection.record_failure!
      :key_rejected
    end
  end
end
