module Journal
  class ApplicationController < ::ApplicationController
    # Tests swap in a fake that never touches the network.
    class_attribute :dreamwidth_client_class, default: Dreamwidth::Client

    helper_method :dreamwidth_connections, :journal_draft_key

    private

    def dreamwidth_connections
      @dreamwidth_connections ||= Current.user.dreamwidth_connections.order(:username)
    end

    # Always through the person's own connections, so a changed URL can never
    # reach someone else's key: it's a 404, the same as a journal they haven't
    # connected.
    def set_connection
      @connection = Current.user.dreamwidth_connections.find_by!(username: params[:dreamwidth_username])
    end

    # Where a page's draft is kept in the browser (journal_drafts.js). One for
    # writing, whichever journal it was started in, so someone who starts
    # writing in one journal and switches to another finds it there; and one
    # for each entry being edited. Per account, so another account in the same
    # browser never sees them.
    def journal_draft_key(entry_id = nil, journal = nil)
      entry_id ? "#{Current.user.id}:#{journal}:#{entry_id}" : "#{Current.user.id}:new"
    end

    def dreamwidth_client(connection = @connection)
      dreamwidth_client_class.new(username: connection.username, api_key: connection.api_key)
    end

    # The icon that stands for a journal, on its tile and its Entries page:
    # the default if it has one, otherwise the first icon, otherwise none.
    # Cached for an hour, so it costs Dreamwidth nothing most of the time.
    def journal_icon_url(connection = @connection)
      Rails.cache.fetch([ "journal-icon", connection.id ], expires_in: 1.hour, skip_nil: true) do
        icons = dreamwidth_client(connection).icons
        url = (icons.find(&:default) || icons.first)&.url
        connection.record_success!
        url
      end
    rescue Dreamwidth::Client::KeyRejected, Dreamwidth::Client::Forbidden
      connection.record_failure!
      nil
    rescue Dreamwidth::Client::Error
      nil
    end
  end
end
