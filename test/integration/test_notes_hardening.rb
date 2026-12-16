# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../notes_support"

# Notes and boards, hardening: saving that keeps changes until the store
# confirms them, signed documents, private boards in the Studio and its
# record routes, atomic edits, deleted notes in threads and searches.
class TestNotesHardening < Minitest::Test
  include NotesSupport

  Req = YamiMUD::Studio::HTTP::Request

  def give(c, proto) = @world.spawn(proto, into: c)

  def studio(account, verb, path, params = {})
    sess = @engine.studio.sessions.create(account, "127.0.0.1")
    headers = { "content-type" => "application/json", "host" => "localhost", "x-csrf-token" => sess.csrf }
    req = Req.new(method: verb, path: path, query: verb == "GET" ? params.transform_values(&:to_s) : {}, headers: headers,
                  body: verb == "POST" ? JSON.generate(params) : "", host: "127.0.0.1",
                  cookies: { YamiMUD::Studio::Sessions::COOKIE => sess.token })
    out = nil
    @engine.studio.api.handle(req, nil, ->(st, payload, *_) { out = [st, payload] })
    out
  end

  def ok(r)
    assert_equal 200, r[0], r[1].inspect
    r[1]
  end

  # -- 1. saving: nothing is clean until the store says so -----------------------------------------

  # Makes the store's writes fail (raise, or report failure to the
  # callback of a background write) while `failing` says so.
  def flaky_store!
    st = @engine.store
    state = { failing: true, sync_calls: 0, async_calls: 0 }
    tx = Struct.new(:ops) { def write_json(*) = nil }
    orig_async = st.method(:transaction_async)
    orig_sync = st.method(:transaction)
    st.define_singleton_method(:transaction_async) do |label: "transaction", callback: nil, &blk|
      state[:async_calls] += 1
      next orig_async.call(label: label, callback: callback, &blk) unless state[:failing]

      blk.call(tx.new([]))
      callback&.call(YamiMUD::StorageError.new("disk full"))
    end
    st.define_singleton_method(:transaction) do |&blk|
      state[:sync_calls] += 1
      raise YamiMUD::StorageError, "disk full" if state[:failing]

      orig_sync.call(&blk)
    end
    state
  end

  def saved_general = @engine.store.read_json("notes/boards/general.json")

  # Makes only the notes system's synchronous writes fail (the world's
  # own snapshot still succeeds) while `failing` says so.
  def notes_writes_fail!
    st = @engine.store
    state = { failing: true }
    probe = Class.new do
      attr_reader :paths

      def initialize = @paths = []
      def write_json(rel, *) = @paths << rel
      def method_missing(*) = nil
      def respond_to_missing?(*) = true
    end
    orig = st.method(:transaction)
    st.define_singleton_method(:transaction) do |&blk|
      if state[:failing]
        pr = probe.new
        blk.call(pr) rescue nil # rubocop:disable Style/RescueModifier
        raise YamiMUD::StorageError, "notes disk full" if pr.paths.any? { |x| x.to_s.start_with?("notes/") }
      end
      orig.call(&blk)
    end
    state
  end

  def test_engine_save_reports_unrecovered_notes_failures
    nboot
    a = player("Alice")
    act(a, "note write general Precious = do not lose me")
    state = notes_writes_fail!
    e = assert_raises(YamiMUD::StorageError) { @engine.save_all! }
    assert_match(/not notes/, e.message, "the engine's save says what wasn't saved")
    assert @ns.save_failure
    assert @ns.data("general").dirty, "still in memory"
    state[:failing] = false
    assert_kind_of Integer, @engine.save_all!, "a save that writes everything succeeds again"
    assert_nil @ns.save_failure
    assert_match(/do not lose me/, JSON.generate(saved_general))
  end

  def test_shutdown_does_not_claim_a_save_that_failed
    nboot
    a = player("Alice")
    act(a, "note write general Precious = at shutdown")
    notes_writes_fail!
    marker = @engine.send(:marker_path)
    assert File.exist?(marker), "the running marker"
    @engine.shutdown!
    assert File.exist?(marker), "an unsuccessful save leaves the marker for recovery, not a clean stop"
  end

  def test_copyover_stops_before_exec_when_notes_cannot_be_saved
    nboot
    a = player("Alice")
    act(a, "note write general Precious = across a reboot")
    notes_writes_fail!
    co = @engine.copyover
    # as if started by bin/yamimud (a copyover needs its command; without
    # one it is refused before anything else, which this test isn't about)
    @engine.instance_variable_set(:@restart_command, [RbConfig.ruby, File.join(YamiMUD::ROOT, "bin", "yamimud")])
    co.define_singleton_method(:available?) { true }
    co.define_singleton_method(:preflight!) { true }
    co.define_singleton_method(:build_state) { raise "went on towards exec" }
    e = assert_raises(YamiMUD::Error) { co.perform!(by: "test") }
    assert_match(/copyover aborted, the save failed/, e.message)
    assert_equal :running, @engine.state
    assert @ns.data("general").dirty
  end

  def test_failed_background_write_keeps_changes_and_retries
    nboot
    a = player("Alice")
    state = flaky_store!
    act(a, "note write general Kept = through a failure")
    advance(6)
    assert_equal 1, state[:async_calls]
    assert @ns.data("general").dirty, "still unsaved after a failed write"
    assert @ns.unsaved?
    assert_nil saved_general
    advance(6) # first retry (10 s after the failure): still failing
    assert_nil saved_general
    state[:failing] = false
    advance(60)
    refute @ns.unsaved?, "clean once a write is confirmed"
    assert_match(/through a failure/, JSON.generate(saved_general))
    assert_operator @ns.stats_h[:save_failures].to_i, :>=, 1
  end

  def test_failed_forced_write_retries_then_keeps_changes
    nboot
    a = player("Alice")
    act(a, "note write general Kept = before a restart")
    state = flaky_store!
    refute @ns.flush(force: true), "reported as not written"
    assert_equal YamiMUD::Notes::Store::SYNC_TRIES, state[:sync_calls], "tried again at once"
    assert @ns.data("general").dirty
    state[:failing] = false
    assert @ns.flush(force: true)
    refute @ns.unsaved?
    assert_match(/before a restart/, JSON.generate(saved_general))
  end

  def test_a_change_during_a_write_stays_unsaved
    d = YamiMUD::Notes::BoardData.new("x")
    d.dirty = true
    r = d.rev
    d.dirty = true # changed while the write carrying `r` was in flight
    d.saved!(r)
    assert d.dirty, "the newer change still needs writing"
    d.saved!(d.rev)
    refute d.dirty
    d.saved!(r) # a late, older confirmation changes nothing
    refute d.dirty
  end

  # -- 2. signed documents -----------------------------------------------------------------------

  def test_writing_on_a_signed_document_makes_a_new_revision
    nboot
    a = player("Alice", "notes:scriptorium")
    book = give(a, "notes:blank_book")
    act(a, "write book = I owe Bob ten gold")
    act(a, "sign book")
    assert_match(/Signed: Alice/, act(a, "read book"))
    act(a, "write book = I owe Bob one gold")
    out = act(a, "read book")
    refute_match(/Signed: Alice/, out, "a signature never vouches for text it didn't sign")
    doc = book["doc"]
    assert_equal 1, doc["rev"]
    old = doc["history"].last
    assert_equal ["Alice"], old["signatures"].map { |s| s["name"] }
    assert_equal @ns.content_digest(@ns.doc_title(book), ["I owe Bob ten gold"] + [""] * 9), old["digest"], "the history keeps what was signed"
    assert_match(/You sign/, act(a, "sign book"), "the new text can be signed")
  end

  def test_content_changed_outside_the_game_voids_signatures
    nboot
    a = player("Alice", "notes:scriptorium")
    book = give(a, "notes:blank_book")
    act(a, "write book = the deed")
    act(a, "sign book")
    book["doc"] = book["doc"].merge("pages" => ["a forged deed"])
    out = act(a, "read book")
    assert_match(/Void signatures.*Alice/, out)
    refute_match(/Signed: Alice/, out)
  end

  def test_nothing_is_used_up_when_writing_is_refused
    nboot
    a = player("Alice", "notes:scriptorium")
    give(a, "notes:scroll")
    give(a, "notes:quill")
    give(a, "notes:ink")
    ink = -> { a.contents.count { |i| i.proto_id == "notes:ink" } }
    assert_match(/too long/, act(a, "write scroll = #{'x' * 3001}"))
    assert_equal 1, ink.call
    assert_match(/too long/, act(a, "write scroll title #{'t' * 90} = words"))
    assert_equal 1, ink.call, "a bad title used no ink"
    assert_match(/You write/, act(a, "write scroll = words"))
    assert_equal 0, ink.call
  end

  def test_a_copy_starts_without_signatures_or_history
    nboot
    a = player("Alice", "notes:scriptorium")
    give(a, "notes:blank_book")
    act(a, "write book = text")
    paper = give(a, "notes:letter_paper")
    act(a, "write paper = draft")
    act(a, "sign paper")
    @ns.write_doc(a, paper, 1, "") # blanked: a new revision
    assert paper["doc"]["history"]
    act(a, "copy book to paper")
    refute paper["doc"].key?("history")
    refute paper["doc"].key?("signatures")
  end

  # -- 5b. redaction outlives tombstones and reaches quotes, forwards, nesting -------------------

  def rude_thread
    @a = player("Alice")
    @b = player("Bob")
    @c = player("Cara")
    act(@a, "note write general Rude title = rude words")
    advance(30)
    act(@b, "note reply general 1 quote = I disagree") # 2, quoting 1
    advance(30)
    act(@c, "note reply general 2 quote = so do I") # 3, quoting 2 (which quotes 1)
    advance(30)
    act(@a, "note delete general 1")
  end

  def leaks?(out) = out.match?(/Rude title|rude words/i)

  def test_nested_replies_and_quotes_hide_a_deleted_ancestor
    nboot
    rude_thread
    d = player("Dan")
    out = [act(d, "board thread general 3"), act(d, "board read general 3"), act(d, "board general"),
           act(d, "board search all rude"), act(d, "board thread general 2")].join("\n")
    refute leaks?(out), out
    assert_match(/so do I/, act(d, "board read general 3"))
    assert_match(/I disagree/, act(d, "board read general 3"), "the quoted reply's own words stay")
  end

  def test_redaction_survives_tombstone_purging_and_a_restart
    nboot
    rude_thread
    advance(86_400 * 31)
    @ns.sweep
    assert_nil @ns.note("general", 1), "the tombstone is purged"
    refute_empty @ns.data("general").gone, "only digests are kept"
    refute_match(/rude/i, JSON.generate(@ns.data("general").gone))
    d = player("Dan")
    check = lambda do
      out = [act(d, "board thread general 2"), act(d, "board read general 2"), act(d, "board read general 3"),
             act(d, "board general"), act(d, "board search all rude")].join("\n")
      refute leaks?(out), out
      assert_match(/Re: \[deleted\]/, act(d, "board thread general 2"))
    end
    check.call
    restart
    d = player("Dan")
    check.call
  end

  def test_quoting_forwarding_and_replying_carry_no_deleted_content
    nboot
    rude_thread
    d = player("Dan")
    advance(30)
    act(d, "note reply general 3 quote = me three") # 4, quoting 3
    n4 = @ns.note("general", 4)
    refute leaks?(n4.subject + n4.body), "nothing deleted is stored in a new reply"
    advance(30)
    act(d, "note forward general 2 to general")
    fwd = @ns.notes_on("general").max_by(&:num)
    refute leaks?(fwd.subject + fwd.body), "a forward carries nothing deleted"
    act(d, "note forward general 3 to cara")
    letter = @ns.letters_for(@c).max_by(&:num)
    refute leaks?(letter.subject + letter.body)
    assert_match(/Re: \[deleted\]/, act(d, "note reply general 2")) # the editor opens with the visible subject
  end

  # -- 3. private boards in the Studio --------------------------------------------------------------

  PRIVATE = <<~RUBY
    note_board :secret, name: "Council chamber", scope: :private, members: %w[Alice Bram]
    note_board :guild, name: "Guild", members: %w[Alice], access: { "read" => { "members" => true } }
  RUBY

  def boot_private(policy = "")
    pack("priv", PRIVATE + policy)
    nboot(PACKS + %w[priv], { "studio" => { "enabled" => true, "port" => 0 } })
    @bob = @engine.accounts.create("Bob", "secret123", role: "builder")
    @ada = @engine.accounts.create("Ada", "secret123", role: "admin")
  end

  def test_studio_definitions_hide_private_boards_from_builders
    boot_private
    h = ok(studio(@bob, "GET", "/api/notes/defs"))
    d = JSON.generate(h)
    refute_includes d, "Council chamber"
    refute_includes d, "Bram"
    ids = h["live"]["note_board"].map { |b| b["id"] }
    refute_includes ids, "secret"
    refute_includes ids, "guild", "a board with a member list is private too"
    assert_includes ids, "general"
    refute_match(/\bsecret\b/, JSON.generate(h["live"]["problems"]) + JSON.generate(h["live"]["overridden"]))
    a = JSON.generate(ok(studio(@ada, "GET", "/api/notes/defs")))
    assert_includes a, "Council chamber"
    assert_includes a, "Bram"
  end

  def test_record_routes_hide_private_board_records
    boot_private
    @world.geography.records["note_board"] = { "vault" => { "name" => "Vault", "scope" => "private", "members" => ["Alice"] },
                                               "open" => { "name" => "Open" } }
    list = ok(studio(@bob, "GET", "/api/records", { "type" => "note_board" }))
    ids = list["items"]&.map { |r| r["id"] } || list.to_s
    refute_includes ids, "vault"
    assert_includes ids, "open"
    assert_equal 404, studio(@bob, "GET", "/api/record", { "type" => "note_board", "where" => "global", "id" => "vault" })[0]
    refute_equal 200, studio(@bob, "POST", "/api/record/set", { "type" => "note_board", "where" => "global", "id" => "vault",
                                                                 "data" => { "name" => "Mine now" } })[0]
    assert_equal "Vault", @world.geography.records["note_board"]["vault"]["name"]
    assert_equal "Vault", ok(studio(@ada, "GET", "/api/record", { "type" => "note_board", "where" => "global", "id" => "vault" }))["data"]["name"]
  end

  def test_draft_diffs_hide_private_board_ids
    boot_private
    @engine.workspace.start_geo(by: "Ada")
    @engine.workspace.geo_draft.geo.records["note_board"] = { "vault" => { "name" => "Vault", "scope" => "private" },
                                                              "open" => { "name" => "Open" } }
    lines = ok(studio(@bob, "GET", "/api/draft/diff", { "area" => "geography" }))["lines"].join("\n")
    refute_includes lines, "vault"
    assert_includes lines, "note_board open"
    assert_includes ok(studio(@ada, "GET", "/api/draft/diff", { "area" => "geography" }))["lines"].join("\n"), "vault"
  end

  def test_previews_never_show_private_boards_or_live_notes
    boot_private
    a = player("Alice")
    b = player("Bram")
    act(a, "note write general Live subject = live body")
    advance(30)
    act(b, "note reply general 1 = a live reply")
    assert_equal 404, studio(@bob, "POST", "/api/notes/preview", { "board" => "secret" })[0]
    pv = ok(studio(@bob, "POST", "/api/notes/preview", { "board" => "general", "view" => "note" }))["plain"]
    refute_match(/Live subject|live body|#2|a live reply/, pv)
    assert_match(/No replies/, pv)
    pv = ok(studio(@bob, "POST", "/api/notes/preview", { "board" => "general", "view" => "board" }))["plain"]
    refute_match(/Live subject/, pv)
    ok(studio(@ada, "POST", "/api/notes/preview", { "board" => "secret" }))
  end

  def test_admin_routes_follow_the_notes_staff_role
    boot_private("notes_policy staff_role: :owner\n")
    own = @engine.accounts.create("Olga", "secret123", role: "owner")
    a = player("Alice")
    act(a, "note write secret Hush = quiet")
    act(a, "note report secret 1 spam")
    rows = ok(studio(@ada, "GET", "/api/notes/boards"))["boards"].map { |x| x["id"] }
    refute_includes rows, "secret"
    assert_equal 404, studio(@ada, "GET", "/api/notes/board", { "id" => "secret", "private" => true })[0]
    assert_equal 404, studio(@ada, "POST", "/api/notes/action", { "board" => "secret", "num" => 1, "action" => "delete" })[0]
    refute_includes JSON.generate(ok(studio(@ada, "GET", "/api/notes/moderation"))), "secret"
    assert_includes ok(studio(own, "GET", "/api/notes/boards"))["boards"].map { |x| x["id"] }, "secret"
  end

  # -- 4. atomic edits ------------------------------------------------------------------------------

  def test_a_refused_edit_changes_nothing
    pack("filt", %(note_filter(:clean) { |text, _a, _b, _api| text.include?("badword") ? "Mind your language." : nil }\n))
    nboot(PACKS + %w[filt])
    a = player("Alice")
    act(a, "note write general Fine = all fine")
    raises(/language/) { @ns.edit(a, "general", 1, subject: "badword", body: "new body") }
    raises(/too long/) { @ns.edit(a, "general", 1, subject: "New subject", body: "x" * 9000) }
    raises(/subject/) { @ns.edit(a, "general", 1, subject: "   ", body: "new body") }
    raises(/language/) { @ns.edit(a, "general", 1, subject: "badword") }
    b = player("Bob")
    raises(/./) { @ns.edit(b, "general", 1, subject: "Hijack", body: "hijacked") }
    n = @ns.note("general", 1)
    assert_equal ["Fine", "all fine", nil, 0], [n.subject, n.body, n.edited, n.edits.to_i]
    @ns.edit(a, "general", 1, subject: "Better")
    assert_equal ["Better", "all fine"], [n.subject, n.body]
    @ns.edit(a, "general", 1, body: "new words")
    assert_equal ["Better", "new words"], [n.subject, n.body]
  end

  # -- 5. deleted notes -----------------------------------------------------------------------------

  def test_deleted_notes_leave_nothing_in_threads_lists_or_searches
    nboot
    a = player("Alice")
    b = player("Bob")
    c = player("Cara")
    act(a, "note write general Rude title = rude words")
    advance(30)
    act(b, "note reply general 1 quote = I disagree")
    act(a, "note delete general 1")
    [act(c, "board thread general 2"), act(c, "board thread general 1"), act(c, "board general"),
     act(c, "board read general 2"), act(c, "board search all rude"), act(c, "board search all subject rude")].each do |out|
      refute_match(/Rude title|rude words/i, out)
    end
    assert_match(/Re: \[deleted\]/, act(c, "board thread general 2"))
    assert_match(/I disagree/, act(c, "board read general 2"), "the reply's own words stay")
    s = player("Sam", role: "admin")
    assert_match(/rude words/, act(s, "notemod read general 1"), "staff still see it")
  end
end
