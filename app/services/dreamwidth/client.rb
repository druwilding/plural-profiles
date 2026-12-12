require "net/http"

module Dreamwidth
  # Talks to Dreamwidth's REST API (https://www.dreamwidth.org/api/v1/spec)
  # with one journal's API key. Knows nothing about controllers or our models,
  # so the importer can reuse it as is.
  #
  # Every failure is raised as one of a few errors the controllers can phrase
  # kindly, never as a raw HTTP or socket error.
  class Client
    # Always this host. Nothing from a request ever changes it.
    BASE_URL = "https://www.dreamwidth.org/api/v1/".freeze

    # A slow Dreamwidth mustn't hold a Puma thread for long: the app runs on
    # few threads.
    OPEN_TIMEOUT = 5
    READ_TIMEOUT = 15
    WRITE_TIMEOUT = 15

    class Error < StandardError; end
    # 401: the key is wrong or has been revoked.
    class KeyRejected < Error; end
    # 403: the key works but belongs to someone else (or can't do this).
    class Forbidden < Error; end
    # 404: no such journal or entry.
    class NotFound < Error; end
    # 400: Dreamwidth's message about what was wrong with the request.
    class Invalid < Error; end
    # Timeouts, connection failures, 429 and 5xx: worth trying again later.
    class Unavailable < Error; end
    # The request reached Dreamwidth but no answer came back in time, so it
    # may or may not have happened. After a post, that means checking before
    # posting again, or there could be two.
    class TimedOut < Unavailable; end

    # What posting an entry returns. A moderated community has no entry yet,
    # just Dreamwidth's message saying it's waiting for approval.
    Posted = Data.define(:id, :url, :message)

    # The real network call. Tests pass their own transport instead, which
    # answers with canned responses.
    class NetHttpTransport
      def call(uri, request)
        Net::HTTP.start(uri.host, uri.port, use_ssl: true,
          open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT, write_timeout: WRITE_TIMEOUT) do |http|
          http.request(request)
        end
      end
    end

    # Failures while connecting, before any of the request was sent, so
    # nothing happened: the name didn't resolve, or the connection was
    # refused, unreachable or too slow to open.
    NETWORK_ERRORS = [
      Net::OpenTimeout, SocketError,
      Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EADDRNOTAVAIL
    ].freeze

    # Anything else may have come after the request got through: a reset
    # connection (ECONNRESET), a broken pipe (EPIPE), an SSL error part-way,
    # a timeout waiting for the answer. After a post, that means checking
    # before posting again. Rescued after NETWORK_ERRORS, so the specific
    # socket errors above are still "nothing happened".
    UNCERTAIN_ERRORS = [
      Net::ReadTimeout, Net::WriteTimeout, EOFError, IOError, SystemCallError, OpenSSL::SSL::SSLError
    ].freeze

    attr_reader :username

    def initialize(username:, api_key:, transport: NetHttpTransport.new)
      @username = username
      @api_key = api_key
      @transport = transport
    end

    # Confirms the key belongs to this journal. Dreamwidth only shows a
    # journal's access lists to its owner (403 to anyone else), and reading
    # them changes nothing, so it's a safe ownership check. The entries
    # endpoints wouldn't do: they happily list someone else's public entries.
    def verify!
      access_lists
      true
    end

    def access_lists
      get(journal_path("accesslists")).map { |list| AccessList.from_api(list) }
    end

    # Newest first. security is "public", "private" or "access" to only list
    # those.
    def entries(count: 25, offset: 0, security: nil)
      query = { count: count, offset: offset, security: security }.compact
      get(journal_path("entries"), query).map { |entry| Entry.from_api(entry) }
    end

    # journal is for an entry in a community, rather than this journal.
    def entry(id, journal: username)
      Entry.from_api(get(journal_path("entries", id, journal: journal)))
    end

    # attrs as the API takes them: text, subject, security, tags (a list),
    # icon (a keyword) and datetime ("YYYY-MM-DD hh:mm"). Anything left out
    # gets Dreamwidth's default. journal is a community to post to, with this
    # same key; Forbidden then means they can't post there, not a bad key.
    def create_entry(attrs, journal: username)
      posted_from post(journal_path("entries", journal: journal), attrs)
    end

    # The same attrs. Anything left out keeps its current value, so only send
    # what was on the page. Dreamwidth edits with POST, not PATCH.
    def update_entry(id, attrs, journal: username)
      posted_from post(journal_path("entries", id, journal: journal), attrs)
    end

    # The icons a journal can post with. Not journal_path: icons belong to
    # the user, at /users/{username}/icons.
    def icons
      path = [ "users", username, "icons" ].map { |segment| ERB::Util.url_encode(segment) }.join("/")
      get(path).map { |icon| Icon.from_api(icon) }
    end

    # Every tag the journal has used, by name. With the owner's key that
    # includes tags only used on locked and private entries.
    def tags
      get(journal_path("tags")).filter_map { |tag| tag["name"].presence }
    end

    private

    def posted_from(response)
      Posted.new(id: response["entry_id"], url: response["url"], message: response["message"])
    end

    def journal_path(*segments, journal: username)
      [ "journals", journal, *segments ].map { |segment| ERB::Util.url_encode(segment.to_s) }.join("/")
    end

    def get(path, query = {})
      uri = URI.join(BASE_URL, path)
      uri.query = URI.encode_www_form(query) if query.any?
      request = Net::HTTP::Get.new(uri)
      perform(uri, request)
    end

    def post(path, body)
      uri = URI.join(BASE_URL, path)
      request = Net::HTTP::Post.new(uri)
      request["Content-Type"] = "application/json"
      request.body = body.to_json
      perform(uri, request)
    end

    def perform(uri, request)
      # A key with spaces or control characters in it can't be a Dreamwidth
      # key, and Net::HTTP would refuse the header (CR or LF) with an error
      # of its own. Say so the way Dreamwidth would.
      raise KeyRejected, "That isn't a valid API key" unless @api_key.to_s.match?(/\A[[:graph:]]+\z/)

      # The key only ever travels in this header: never in a URL, where it
      # could end up in a log.
      request["Authorization"] = "Bearer #{@api_key}"
      request["Accept"] = "application/json"

      response = begin
        @transport.call(uri, request)
      rescue *NETWORK_ERRORS => error
        raise Unavailable, "Couldn't reach Dreamwidth (#{error.class})"
      rescue *UNCERTAIN_ERRORS => error
        raise TimedOut, "No answer from Dreamwidth (#{error.class})"
      end

      handle(response)
    end

    def handle(response)
      case response.code.to_i
      when 200..299 then parse(response.body)
      when 400 then raise Invalid, error_message(response)
      when 401 then raise KeyRejected, error_message(response)
      when 403 then raise Forbidden, error_message(response)
      when 404 then raise NotFound, error_message(response)
      else raise Unavailable, "Dreamwidth answered #{response.code}"
      end
    end

    # A 2xx with something other than JSON (an HTML error page from a proxy,
    # say) is Dreamwidth having trouble, not a reason to crash.
    def parse(body)
      JSON.parse(body.to_s)
    rescue JSON::ParserError
      raise Unavailable, "Dreamwidth sent something that wasn't JSON"
    end

    # Dreamwidth's reason is usually text, but can be a list of them.
    def error_message(response)
      Array(JSON.parse(response.body.to_s)["error"]).join(" ").presence || "Dreamwidth answered #{response.code}"
    rescue JSON::ParserError, TypeError
      "Dreamwidth answered #{response.code}"
    end
  end
end
