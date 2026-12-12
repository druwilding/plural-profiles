require "test_helper"

class Dreamwidth::ClientTest < ActiveSupport::TestCase
  # Stands in for the network: records each request and answers with a canned
  # response, or raises, as a test asks.
  class FakeTransport
    attr_reader :requests

    def initialize(status: 200, body: "[]", raises: nil)
      @status = status
      @body = body
      @raises = raises
      @requests = []
    end

    def call(uri, request)
      @requests << [ uri, request ]
      raise @raises if @raises

      response = Net::HTTPResponse::CODE_TO_OBJ.fetch(@status.to_s).new("1.1", @status.to_s, "")
      response.instance_variable_set(:@body, @body)
      response.instance_variable_set(:@read, true)
      response
    end

    def last_uri = requests.last.first
    def last_request = requests.last.last
  end

  def client(transport)
    Dreamwidth::Client.new(username: "example_journal", api_key: "secretKey123", transport: transport)
  end

  ENTRY_JSON = {
    "entry_id" => 29492,
    "url" => "https://example-journal.dreamwidth.org/29492.html",
    "subject" => "API &amp; test",
    "subject_raw" => "API & test",
    "body" => "<b>bold</b> line one<br /><br />line two",
    "body_raw" => "<b>bold</b> line one\n\nline two",
    "datetime" => "2026-10-06 21:34:00",
    "security" => "private",
    "tags" => [ "api test", "second tag" ],
    "icon_keyword" => "(default)"
  }.freeze

  test "only talks to Dreamwidth's API, over HTTPS" do
    transport = FakeTransport.new
    client(transport).entries

    assert_equal "https", transport.last_uri.scheme
    assert_equal "www.dreamwidth.org", transport.last_uri.host
    assert transport.last_uri.path.start_with?("/api/v1/journals/example_journal/")
  end

  test "sends the key only in the Authorization header" do
    transport = FakeTransport.new
    client(transport).entries

    assert_equal "Bearer secretKey123", transport.last_request["Authorization"]
    assert_not_includes transport.last_uri.to_s, "secretKey123"
  end

  test "the username in a path is escaped" do
    transport = FakeTransport.new
    Dreamwidth::Client.new(username: "a/../b", api_key: "k", transport: transport).entries

    assert_equal "/api/v1/journals/a%2F..%2Fb/entries", transport.last_uri.path
  end

  test "entries maps Dreamwidth's JSON to entries, using the raw subject and body" do
    transport = FakeTransport.new(body: [ ENTRY_JSON ].to_json)
    entry = client(transport).entries.first

    assert_equal 29492, entry.id
    assert_equal "API & test", entry.subject
    assert_equal "<b>bold</b> line one\n\nline two", entry.body
    assert_equal "2026-10-06 21:34:00", entry.datetime
    assert_equal "private", entry.security
    assert_equal [ "api test", "second tag" ], entry.tags
    assert_equal "https://example-journal.dreamwidth.org/29492.html", entry.url
  end

  test "an entry without its raw body never falls back to the rendered one" do
    transport = FakeTransport.new(body: [ ENTRY_JSON.except("body_raw") ].to_json)

    assert_nil client(transport).entries.first.body
  end

  test "entries passes count, offset and security as query parameters" do
    transport = FakeTransport.new
    client(transport).entries(count: 10, offset: 20, security: "private")

    assert_equal({ "count" => "10", "offset" => "20", "security" => "private" }, URI.decode_www_form(transport.last_uri.query).to_h)
  end

  test "entries leaves security out unless asked" do
    transport = FakeTransport.new
    client(transport).entries

    assert_not_includes URI.decode_www_form(transport.last_uri.query).to_h.keys, "security"
  end

  test "access_lists maps to ids and names" do
    transport = FakeTransport.new(body: [ { "id" => 1, "name" => "Close friends" } ].to_json)

    assert_equal [ Dreamwidth::AccessList.new(id: 1, name: "Close friends") ], client(transport).access_lists
    assert_equal "/api/v1/journals/example_journal/accesslists", transport.last_uri.path
  end

  test "verify! is true when Dreamwidth shows the journal's access lists" do
    assert client(FakeTransport.new(body: "[]")).verify!
  end

  test "verify! raises Forbidden when the key belongs to another account" do
    assert_raises(Dreamwidth::Client::Forbidden) do
      client(FakeTransport.new(status: 403, body: "")).verify!
    end
  end

  {
    400 => Dreamwidth::Client::Invalid,
    401 => Dreamwidth::Client::KeyRejected,
    403 => Dreamwidth::Client::Forbidden,
    404 => Dreamwidth::Client::NotFound,
    429 => Dreamwidth::Client::Unavailable,
    500 => Dreamwidth::Client::Unavailable,
    504 => Dreamwidth::Client::Unavailable
  }.each do |status, error|
    test "a #{status} raises #{error.name.demodulize}" do
      assert_raises(error) { client(FakeTransport.new(status: status, body: "")).entries }
    end
  end

  test "Dreamwidth's own error message is passed through" do
    body = { "success" => 0, "error" => "Bad format for request body." }.to_json
    error = assert_raises(Dreamwidth::Client::Invalid) do
      client(FakeTransport.new(status: 400, body: body)).entries
    end

    assert_equal "Bad format for request body.", error.message
  end

  test "a 200 that isn't JSON counts as Dreamwidth being unavailable" do
    assert_raises(Dreamwidth::Client::Unavailable) do
      client(FakeTransport.new(body: "<html>Gateway Timeout</html>")).entries
    end
  end

  [ Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNREFUSED, OpenSSL::SSL::SSLError ].each do |network_error|
    test "#{network_error.name} becomes Unavailable" do
      assert_raises(Dreamwidth::Client::Unavailable) do
        client(FakeTransport.new(raises: network_error.new)).entries
      end
    end
  end

  test "entry reads one entry by its id" do
    transport = FakeTransport.new(body: ENTRY_JSON.merge("icon" => { "url" => "https://v2.dreamwidth.org/1/2" }).to_json)
    entry = client(transport).entry(29492)

    assert_equal "/api/v1/journals/example_journal/entries/29492", transport.last_uri.path
    assert_equal "API & test", entry.subject
    assert_equal "https://v2.dreamwidth.org/1/2", entry.icon_url
  end

  test "create_entry posts JSON and returns the new entry's id and url" do
    body = { "success" => 1, "entry_id" => 29927, "url" => "https://example-journal.dreamwidth.org/29927.html" }.to_json
    transport = FakeTransport.new(body: body)
    attrs = { text: "Hello", subject: "Hi", security: "private", tags: [ "one", "two" ] }

    posted = client(transport).create_entry(attrs)

    assert_equal Net::HTTP::Post, transport.last_request.class
    assert_equal "/api/v1/journals/example_journal/entries", transport.last_uri.path
    assert_equal "application/json", transport.last_request["Content-Type"]
    assert_equal attrs.stringify_keys, JSON.parse(transport.last_request.body)
    assert_equal 29927, posted.id
    assert_equal "https://example-journal.dreamwidth.org/29927.html", posted.url
  end

  test "update_entry posts only what it's given, to the entry" do
    transport = FakeTransport.new(body: { "success" => 1, "entry_id" => 29492, "url" => "https://example-journal.dreamwidth.org/29492.html" }.to_json)

    client(transport).update_entry(29492, { subject: "", tags: [] })

    assert_equal Net::HTTP::Post, transport.last_request.class
    assert_equal "/api/v1/journals/example_journal/entries/29492", transport.last_uri.path
    assert_equal({ "subject" => "", "tags" => [] }, JSON.parse(transport.last_request.body))
  end

  test "a community's entries are read, posted and edited at its own address" do
    transport = FakeTransport.new(body: ENTRY_JSON.to_json)

    client(transport).entry(5, journal: "a_community")
    client(transport).create_entry({ text: "Hi" }, journal: "a_community")
    client(transport).update_entry(5, { text: "Hi" }, journal: "a_community")

    assert_equal [ "/api/v1/journals/a_community/entries/5", "/api/v1/journals/a_community/entries", "/api/v1/journals/a_community/entries/5" ],
      transport.requests.map { |uri, _request| uri.path }
  end

  test "a custom-filtered entry has its filters' ids; others have none" do
    custom = ENTRY_JSON.merge("security" => "custom", "custom_groups" => [ 1, 3 ])

    assert_equal [ 1, 3 ], client(FakeTransport.new(body: custom.to_json)).entry(1).filter_ids
    assert_equal [], client(FakeTransport.new(body: ENTRY_JSON.to_json)).entry(1).filter_ids
  end

  test "reasons that come as a list are put together" do
    body = { "success" => 0, "error" => [ "Can't use custom security." ] }.to_json
    error = assert_raises(Dreamwidth::Client::Invalid) do
      client(FakeTransport.new(status: 400, body: body)).create_entry({ text: "Hi" })
    end

    assert_equal "Can't use custom security.", error.message
  end

  test "a moderated post has a message instead of an entry" do
    transport = FakeTransport.new(body: { "success" => 1, "message" => "Awaiting approval" }.to_json)
    posted = client(transport).create_entry({ text: "Hello" })

    assert_nil posted.id
    assert_equal "Awaiting approval", posted.message
  end

  test "icons are the user's, with their keywords" do
    body = [ { "picid" => 8, "keywords" => [ "bass", "music" ], "url" => "https://v2.dreamwidth.org/8/1", "comment" => "", "username" => "example_journal", "default" => true } ]
    transport = FakeTransport.new(body: body.to_json)

    icons = client(transport).icons

    assert_equal "/api/v1/users/example_journal/icons", transport.last_uri.path
    assert_equal [ Dreamwidth::Icon.new(id: 8, keywords: [ "bass", "music" ], url: "https://v2.dreamwidth.org/8/1", comment: "", default: true) ], icons
  end

  test "tags are the journal's tag names" do
    body = [ { "name" => "*mood", "use_count" => 3, "visibility" => "private", "url" => "https://example.dreamwidth.org/tag/*mood" },
             { "name" => "days", "use_count" => 1 } ]
    transport = FakeTransport.new(body: body.to_json)

    tags = client(transport).tags

    assert_equal "/api/v1/journals/example_journal/tags", transport.last_uri.path
    assert_equal [ "*mood", "days" ], tags
  end

  test "no answer in time is TimedOut: it may have happened" do
    error = assert_raises(Dreamwidth::Client::TimedOut) do
      client(FakeTransport.new(raises: Net::ReadTimeout.new)).create_entry({ text: "Hello" })
    end
    assert_kind_of Dreamwidth::Client::Unavailable, error
  end

  test "failing to connect is Unavailable but not TimedOut: nothing happened" do
    error = assert_raises(Dreamwidth::Client::Unavailable) do
      client(FakeTransport.new(raises: Net::OpenTimeout.new)).create_entry({ text: "Hello" })
    end
    assert_not_kind_of Dreamwidth::Client::TimedOut, error
  end

  test "a connection refused or unreachable is Unavailable but not TimedOut: nothing was sent" do
    [ Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, SocketError ].each do |failure|
      error = assert_raises(Dreamwidth::Client::Unavailable) do
        client(FakeTransport.new(raises: failure.new)).create_entry({ text: "Hello" })
      end
      assert_not_kind_of Dreamwidth::Client::TimedOut, error, failure.name
    end
  end

  test "a connection reset, broken pipe or SSL error is TimedOut: the post may have got through" do
    [ Errno::ECONNRESET, Errno::EPIPE, Errno::ETIMEDOUT, OpenSSL::SSL::SSLError ].each do |failure|
      assert_raises(Dreamwidth::Client::TimedOut, failure.name) do
        client(FakeTransport.new(raises: failure.new)).create_entry({ text: "Hello" })
      end
    end
  end

  test "a key with a line break or space in it is rejected without asking Dreamwidth" do
    [ "secret\nKey", "secret\rKey", "secret Key", "" ].each do |key|
      transport = FakeTransport.new
      assert_raises(Dreamwidth::Client::KeyRejected, key.inspect) do
        Dreamwidth::Client.new(username: "example_journal", api_key: key, transport: transport).access_lists
      end
      assert_empty transport.requests
    end
  end

  test "the real transport uses short timeouts" do
    assert_equal 5, Dreamwidth::Client::OPEN_TIMEOUT
    assert_equal 15, Dreamwidth::Client::READ_TIMEOUT
    assert_equal 15, Dreamwidth::Client::WRITE_TIMEOUT
  end
end
