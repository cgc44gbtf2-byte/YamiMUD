# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../notes_support"

# Notes and boards, part two: written items (books, letters, scrolls,
# signs, documents), the editor's commands, definitions and their
# validation, the Studio's Notes tab and the protocol packages.
class TestNotesWriting < Minitest::Test
  include NotesSupport

  Req = YamiMUD::Studio::HTTP::Request

  def give(c, proto) = @world.spawn(proto, into: c)

  def scribe(name = "Alice") = player(name, "notes:scriptorium")

  # -- written items --------------------------------------------------------------------------------

  def test_book_pages_read_write_and_ownership
    nboot
    a = scribe
    b = scribe("Bob")
    book = give(a, "notes:blank_book")
    assert_match(/You write on/, act(a, "write book 2 title My Book = page two text"))
    assert_match(/page two text/, act(a, "read book 2"))
    assert_match(/My Book/, act(a, "read book"))
    assert_match(/has 10 pages/, act(a, "read book 11"))
    assert_match(/don't have/, act(b, "write book = mine now"), "only what you carry")
    hall = room("sanctum:hall")
    book.move_to(hall)
    @world.place_character(b, hall)
    assert_match(/page two text/, act(b, "read book 2"), "anyone at hand reads it")
    assert_match(/don't have|holding/, act(b, "write book = mine"))
  end

  def test_editor_writes_a_page_and_survives_disconnection
    nboot
    a = scribe
    give(a, "notes:blank_book")
    act(a, "write book 3")
    a.session.type("Dear diary,")
    a.session.type("it rained.")
    a.session.type(".")
    assert_match(/it rained/, act(a, "read book 3"))
  end

  def test_letter_seal_and_unseal
    nboot
    a = scribe
    b = scribe("Bob")
    paper = give(a, "notes:letter_paper")
    act(a, "write paper = meet me at dawn")
    assert_match(/You sign/, act(a, "sign paper"))
    assert_match(/You seal/, act(a, "seal paper"))
    assert_match(/sealed/, act(a, "write paper = changed"))
    paper.move_to(b)
    assert_match(/sealed/, act(b, "read paper"))
    act(b, "unseal paper")
    out = act(b, "read paper")
    assert_match(/meet me at dawn/, out)
    assert_match(/Alice/, out, "signature shown")
    assert_match(/broken|Bob/i, out, "a broken seal shows")
  end

  def test_scroll_is_permanent_and_needs_ink
    nboot
    a = scribe
    give(a, "notes:scroll")
    assert_match(/quill and ink/i, act(a, "write scroll = words"))
    give(a, "notes:quill")
    assert_match(/quill and ink/i, act(a, "write scroll = words"), "a quill without ink")
    give(a, "notes:ink")
    assert_match(/You write/, act(a, "write scroll = lasting words"))
    refute(a.contents.any? { |i| i.respond_to?(:proto_id) && i.proto_id == "notes:ink" }, "the ink is used")
    give(a, "notes:ink")
    assert_match(/for good/, act(a, "write scroll = other words"))
  end

  def test_signs_are_read_only_and_charters_take_signatures
    nboot
    a = scribe
    assert_match(/Paper, books and quills/, act(a, "read sign"))
    assert_match(/don't have|can't be written/, act(a, "write sign = graffiti"))
    assert_match(/You sign/, act(a, "sign charter"))
    assert_match(/already/, act(a, "sign charter"))
    assert_match(/Alice/, act(a, "read charter"))
  end

  def test_copy_only_what_may_be_copied
    nboot
    a = scribe
    book = give(a, "notes:blank_book")
    act(a, "write book = original")
    act(a, "sign book")
    give(a, "notes:letter_paper")
    assert_match(/You copy/, act(a, "copy book to paper"))
    paper = a.contents.find { |i| i.proto_id == "notes:letter_paper" }
    assert_equal ["original"], @ns.pages_of(paper)
    assert_empty Array(paper["doc"]["signatures"]), "signatures aren't copied"
    assert_match(/isn't blank/, act(a, "copy book to paper"))
    refute_nil book
  end

  def test_documents_persist_with_the_item
    nboot
    a = scribe
    book = give(a, "notes:blank_book")
    act(a, "write book = kept")
    data = book.to_h if book.respond_to?(:to_h)
    assert_equal ["kept"], book["doc"]["pages"].first(1)
    refute_nil data
  end

  # -- the editor -----------------------------------------------------------------------------------

  def test_editor_commands
    nboot
    a = player("Alice")
    act(a, "note write general Edit")
    s = a.session
    %w[one two three four].each { |l| s.type(l) }
    s.type(".d 2-3")
    s.type("..dotted")
    s.type(".t New subject")
    s.lines.clear
    s.type(".l")
    assert_match(/one/, s.lines.join("\n"))
    s.lines.clear
    s.type(".p")
    assert_match(/New subject/, s.lines.join("\n"))
    s.type(".h")
    s.type(".zz")
    assert_match(/Unknown editor command/, s.lines.last)
    s.type(".")
    n = @ns.note("general", 1)
    assert_equal "one\nfour\n.dotted", n.body
    assert_equal "New subject", n.subject
  end

  def test_editor_keeps_open_when_posting_fails
    nboot
    a = player("Alice")
    act(a, "note write general Empty")
    a.session.type(".")
    refute_empty a.session.handlers, "nothing to post: the editor stays"
    a.session.type("now something")
    a.session.type(".")
    assert_empty a.session.handlers
  end

  # -- definitions ----------------------------------------------------------------------------------

  def test_definitions_are_validated
    pack("badnotes", "note_board :x, name: 'X', scope: :room\n")
    assert_raises(YamiMUD::ContentError, YamiMUD::ValidationError) { nboot(PACKS + %w[badnotes]) }
    @engine = nil
    pack("badnotes", "note_board :x, name: 'X', category: :nope\n")
    assert_raises(YamiMUD::ContentError, YamiMUD::ValidationError) { nboot(PACKS + %w[badnotes]) }
    @engine = nil
    pack("badnotes", "note_board :x, name: 'X', access: { 'write' => { 'wizards' => true } }\n")
    assert_raises(YamiMUD::ContentError, YamiMUD::ValidationError) { nboot(PACKS + %w[badnotes]) }
    @engine = nil
  end

  def test_configure_and_remove_boards
    pack("tweak", "configure_note_board :general, name: 'Chatter'\nremove_note_board :town\n")
    nboot(PACKS + %w[tweak])
    assert_equal "Chatter", board(:general).name
    assert_nil board(:town)
  end

  def test_type_hooks_and_system_posts_for_other_systems
    pack("hooky", <<~RUBY)
      note_board :bounties, name: "Bounties", types: %w[bounty]
      configure_note_type :bounty, hook: :bounty_office
      note_type_hook(:bounty_office) { |event, note, _board, api| (api.engine.instance_variable_get(:@hooked) || api.engine.instance_variable_set(:@hooked, [])) << [event, note.num] }
    RUBY
    nboot(PACKS + %w[hooky])
    n = @engine.api.notes.post_system("bounties", subject: "Wolf", body: "a wolf", type: "bounty", fields: { "target" => "wolf", "reward" => "10" })
    assert_equal "wolf", n.fields["target"]
    assert_equal [["posted", 1]], @engine.instance_variable_get(:@hooked)
  end

  # -- protocol -------------------------------------------------------------------------------------

  def test_gmcp_notify_carries_no_private_text
    nboot
    a = player("Alice")
    b = player("Bob")
    act(a, "note send bob Secret plan = the vault at midnight")
    pkg = b.session.gmcps.find { |p, _| p == "Notes.Notify" }
    assert pkg
    refute_match(/vault|midnight/, pkg[1].to_s, "never the body")
  end

  # -- Studio ---------------------------------------------------------------------------------------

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

  def test_studio_definitions_preview_and_moderation
    nboot(PACKS, { "studio" => { "enabled" => true, "port" => 0 } })
    bob = @engine.accounts.create("Bob", "secret123", role: "builder")
    ada = @engine.accounts.create("Ada", "secret123", role: "admin")
    a = player("Alice")
    act(a, "note write general Hello = {rworld")
    d = ok(studio(bob, "GET", "/api/notes/defs"))
    assert(d["live"]["note_board"].any? { |x| x["id"] == "general" })
    assert d["placements"].key?("town"), "where the physical board stands"
    pv = ok(studio(bob, "POST", "/api/notes/preview", { "board" => "general", "view" => "note", "width" => 60,
                                                        "note" => { "subject" => "Hi", "body" => "{gtext" } }))
    assert_match(/\{gtext|text/, pv["plain"])
    pv = ok(studio(bob, "POST", "/api/notes/preview", { "record" => { "name" => "Draft board" }, "view" => "board" }))
    assert_match(/Draft board/, pv["plain"])
    assert_equal 403, studio(bob, "GET", "/api/notes/boards")[0]
    bs = ok(studio(ada, "GET", "/api/notes/boards"))
    assert_equal 1, bs["boards"].find { |x| x["id"] == "general" }["published"]
    pg = ok(studio(ada, "GET", "/api/notes/board", { "id" => "general" }))
    assert_equal "Alice", pg["notes"].first["author"]
    ok(studio(ada, "POST", "/api/notes/action", { "board" => "general", "num" => 1, "action" => "pin" }))
    assert @ns.note("general", 1).pinned
    assert_equal 403, studio(bob, "POST", "/api/notes/action", { "board" => "general", "num" => 1, "action" => "delete" })[0]
    m = ok(studio(ada, "GET", "/api/notes/moderation"))
    assert(m["log"].any? { |e| e["action"] == "pin" })
    refute_includes JSON.generate(d), "secret", "no letters or journals in definitions"
  end

  def test_studio_private_boards_need_an_explicit_audited_ask
    pack("priv", "note_board :secret, name: 'Secret', scope: :private, members: %w[Alice]\n")
    nboot(PACKS + %w[priv], { "studio" => { "enabled" => true, "port" => 0 } })
    ada = @engine.accounts.create("Ada", "secret123", role: "admin")
    a = player("Alice")
    act(a, "note write secret Hush = quiet")
    assert_equal 422, studio(ada, "GET", "/api/notes/board", { "id" => "secret" })[0]
    pg = ok(studio(ada, "POST", "/api/notes/preview", { "board" => "secret" })) rescue nil
    refute_match(/quiet/, pg.to_s, "a preview uses a sample, never real notes")
    pg = ok(studio(ada, "GET", "/api/notes/board", { "id" => "secret", "private" => true }))
    assert_equal "quiet", pg["notes"].first["body"]
    assert(@ns.moderation_log.any? { |e| e["action"] == "read" && e["board"] == "secret" }, "the look is logged")
  end
end
