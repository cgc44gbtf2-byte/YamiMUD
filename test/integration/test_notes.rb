# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../notes_support"

# Notes and boards (docs/NOTES.md): permissions, posting, threads, stable
# numbers, drafts and their recovery, persistence, moderation, letters,
# journals, notifications and their privacy, search, large boards.
class TestNotes < Minitest::Test
  include NotesSupport

  GUILD = <<~RUBY
    note_board :guild, name: "Guild hall", category: :community, requires: { "props" => { "guild" => "smiths" } }
    note_board :secret, name: "Secret", scope: :private, members: %w[Alice Bob]
    note_board :garden, name: "Garden board", scope: :room, rooms: %w[sanctum:garden]
    note_board :remote, name: "Remote board", scope: :room, rooms: %w[sanctum:garden], remote: true
    note_board :sanct, name: "Sanctum board", scope: :area, areas: %w[sanctum]
    note_board :ruled, name: "Ruled", requires: { "rules" => %w[tall] }
    note_board :rp, name: "Roleplay", class: :ic, requires: { "ic" => true }
    note_board :quiet, name: "Quiet", notify: :none, subscribed: true
    note_board :tiny, name: "Tiny", capacity: 3, cooldown: 0, rate: 0, max_length: 40
    note_board :anon, name: "Confessions", anonymous: :always, cooldown: 0
    configure_note_board :general, capacity: 5000
    board_access_rule(:tall) { |c, _b, _a, _api| c["height"].to_i > 180 ? true : "You are not tall enough." }
  RUBY

  def boot_guild(extra = {})
    pack("guildnotes", GUILD)
    nboot(PACKS + %w[guildnotes], extra)
  end

  def staff(name = "Sam") = player(name, role: "admin")

  # -- optional ---------------------------------------------------------------------------------

  def test_dormant_without_the_pack
    nboot(%w[example worldkit])
    refute @ns.active?
    a = player("Alice")
    assert_match(/There are no boards/, act(a, "boards"))
    assert_match(/There are no boards/, act(a, "note write general Hi = there"))
    @engine.save_all if @engine.respond_to?(:save_all)
    refute @engine.store.list("notes/boards").any?, "nothing written for a game without notes"
  end

  def test_switched_off_by_config_and_renamed_commands
    nboot(PACKS, { "notes" => { "enabled" => false } })
    assert_match(/There are no boards/, act(player("Alice"), "boards"))
    @engine.shutdown!
    nboot(PACKS, { "notes" => { "commands" => { "note" => "post" }, "aliases" => { "journal" => ["diary"] } } })
    a = player("Alice")
    assert_match(/Posted/, act(a, "post write general Hi = there"))
    assert_match(/Saved/, act(a, "diary write Day = fine"))
    assert_equal "Huh?", act(a, "note write general X = y")
  end

  # Vehicles' "board <vehicle>" shares the name: whatever isn't about
  # notes still goes there.
  def test_board_still_boards_vehicles
    nboot(%w[example worldkit rpg resources equipment combat vehicles notes])
    a = player("Alice", "motorpool:garage")
    jeep = @world.spawn("motorpool:jeep", into: room("motorpool:garage"))
    jeep["owner"] = a.id if jeep.respond_to?(:[]=)
    @engine.vehicles.respond_to?(:set_owner) && @engine.vehicles.set_owner(jeep, a)
    a.heard.clear
    out = act(a, "board jeep") + a.heard.join("\n")
    refute_match(/no such board|There are no boards/i, out)
    assert_match(/jeep/i, out)
    assert_match(/General/, act(a, "board general"))
    assert_match(/Boards/, act(a, "board"))
    assert_match(/Anything else goes to/, @engine.commands.find("board").help)
  end

  # -- posting, numbers, threads --------------------------------------------------------------------

  def test_post_reply_thread_and_stable_numbers
    nboot
    a = player("Alice")
    b = player("Bob")
    ev = watch(:note_posted, :note_replied, :note_deleted)
    assert_match(/as #1/, act(a, "note write general One = first"))
    advance(30)
    assert_match(/as #2/, act(a, "note write general Two = second"))
    advance(30)
    assert_match(/reply is #3/, act(b, "note reply general 1 quote = me too"))
    r = @ns.note("general", 3)
    assert_equal 1, r.parent
    assert_match(/> first/, r.body, "quote kept")
    assert_equal "Re: One", r.subject
    assert_equal 2, ev[:note_posted].size
    assert_equal 1, ev[:note_replied].size
    th = act(a, "board thread general 1")
    assert_match(/me too/, th)
    assert_match(/Deleted|deleted/, act(a, "note delete general 2"))
    advance(30)
    assert_match(/as #4/, act(a, "note write general Four = fourth"), "deletion never renumbers")
    assert_match(/no such note|There is no note|isn't/i, act(b, "board read general 2"))
    assert_match(/fourth/, act(b, "board read general 4"))
    assert_equal 1, ev[:note_deleted].size
  end

  # (1.1.0) "Saved." and a backup include what was written a moment ago
  # (boards and journals keep their own files, written seconds later).
  def test_a_full_save_includes_what_was_just_written
    nboot
    p = player("Alice", role: "owner")
    %w[saveall backup].each_with_index do |cmd, i|
      act(p, "journal write Day #{i} = Entry number #{i}.")
      files = -> { Dir.glob(File.join(@root, "data", "notes", "people", "*.json")).map { |f| File.read(f) }.join }
      refute_includes files.call, "Entry number #{i}."
      act(p, cmd)
      @engine.store.writer&.flush
      @engine.completions.drain
      assert_includes files.call, "Entry number #{i}.", cmd
    end
    # and one that can't be saved is never "Saved."
    act(p, "journal write Lost = Not on disk.")
    @ns.define_singleton_method(:flush) { |force: false| @forced_failure = "disk full" if force }
    err = nil
    @engine.snapshot_everything(reason: "test") { |e| err = e }
    @engine.store.writer&.flush
    @engine.completions.drain
    assert_match(/not notes \(disk full\)/, err.message)
    @ns.singleton_class.remove_method(:flush)
  end

  def test_only_the_author_edits_and_deletes
    nboot
    a = player("Alice")
    b = player("Bob")
    act(a, "note write general Mine = text")
    assert_match(/isn't|can't|not yours|only/i, act(b, "note edit general 1 = hijack"))
    assert_match(/isn't|can't|not yours|only/i, act(b, "note delete general 1"))
    assert_equal "text", @ns.note("general", 1).body
    assert_match(/changed/, act(a, "note edit general 1 = better"))
    assert_equal "better", @ns.note("general", 1).body
    assert_equal 1, @ns.note("general", 1).edits.to_i
  end

  def test_limits_cooldown_length_duplicates_and_capacity
    boot_guild
    a = player("Alice")
    act(a, "note write general A = one")
    assert_match(/Wait a little/, act(a, "note write general B = two"))
    advance(25)
    assert_match(/already|same|just written/i, act(a, "note write general A = one"), "duplicate refused")
    assert_match(/too long|at most/i, act(a, "note write tiny Long = #{'x' * 50}"))
    3.times { |i| assert_match(/Posted/, act(a, "note write tiny N#{i} = body #{i}")) }
    assert_match(/full/, act(a, "note write tiny N4 = body 4"))
    s = staff
    act(s, "notemod archive tiny 1")
    assert_match(/Posted/, act(a, "note write tiny N5 = body 5"), "an archived note makes room")
    refute @ns.note("tiny", 1), "the archived note was pruned"
  end

  def test_colors_and_protocol_are_neutralised
    nboot
    a = player("Alice")
    act(a, "note write general {rHi{x = text {bwith colour{x \e[31mand escape")
    n = @ns.note("general", 1)
    advance(30)
    @ns.post(a, "general", subject: "Bytes", body: "bad \xFF\xFE bytes".dup.force_encoding("UTF-8"))
    assert @ns.note("general", 2).body.valid_encoding?
    refute_match(/\e/, n.body)
    out = act(player("Bob"), "board read general 1")
    assert_match(/\{bwith colour\{x|with colour/, out)
    assert_includes @ns.view_note(@ns.fmt_for(a), a, board(:general), n), "{{b", "codes are escaped when shown"
  end

  # -- permissions ----------------------------------------------------------------------------------

  def test_staff_only_and_announcement_permissions
    nboot
    a = player("Alice")
    s = staff
    refute_match(/Staff/, act(a, "boards"))
    assert_match(/no such board/i, act(a, "board staff"))
    assert_match(/Staff/, act(s, "boards"))
    assert_match(/isn't|may not|can't/i, act(a, "note write announcements Hi = there"))
    assert_match(/Posted/, act(s, "note write announcements News = big"))
    assert_match(/isn't|may not|can't/i, act(a, "note reply announcements 1 = me"))
    refute_match(/Plans/, act(a, "board search staff plans"))
    act(s, "note write staff Plans = secret plans")
    refute_match(/secret plans|Plans/, act(a, "board search all plans"), "search never reaches a board you can't read")
  end

  def test_private_props_rules_and_ic_boards
    boot_guild
    a = player("Alice")
    b = player("Bob")
    c = player("Cara")
    assert_match(/Posted/, act(a, "note write secret Psst = hi"))
    assert_match(/hi/, act(b, "board read secret 1"))
    assert_match(/no such board/i, act(c, "board read secret 1"), "private boards don't exist for others")
    refute_match(/Secret/, act(c, "boards"))
    assert_match(/no such board/i, act(c, "board guild"), "an organization's board doesn't show to outsiders")
    c["guild"] = "smiths"
    assert_match(/Guild hall/, act(c, "board guild"))
    assert_match(/no such board/i, act(c, "board ruled"))
    c["height"] = 190
    assert_match(/Ruled/, act(c, "board ruled"))
    c.set_flag("ooc")
    assert_match(/no such board/i, act(c, "board rp"))
    s = staff
    assert_match(/no such board/i, act(s, "board secret"), "staff don't read private boards through play")
    assert_match(/hi/, act(s, "notemod read secret 1"), "only through moderation (logged)")
    assert(@ns.moderation_log.any? { |e| e["action"] == "read" && e["board"] == "secret" })
  end

  def test_room_area_and_remote_boards_need_proximity
    boot_guild
    a = player("Alice", "sanctum:hall")
    refute_match(/Garden board/, act(a, "boards"))
    assert_match(/Sanctum board/, act(a, "boards"), "an area board anywhere in the area")
    assert_match(/no such board|isn't here|not here|go to/i, act(a, "board garden"))
    assert_match(/Remote board/, act(a, "board remote"), "remote access allowed")
    @world.move_character(a, room("sanctum:garden")) if @world.respond_to?(:move_character)
    @world.place_character(a, room("sanctum:garden")) unless a.room&.id == "sanctum:garden"
    assert_match(/Garden board/, act(a, "board garden"))
  end

  def test_physical_board_object
    nboot
    a = player("Alice", "notes:scriptorium")
    b = player("Bob", "sanctum:hall")
    assert_match(/Town notice board/, act(a, "read board"))
    assert_match(/Posted/, act(a, "note write town Lost cat = grey, answers to Tom"))
    assert_match(/no such board|isn't here|not here/i, act(b, "board town"))
    assert_match(/no such board|isn't here|not here/i, act(b, "note write town Spam = x"))
    refute_match(/Lost cat/, act(b, "board search all grey"))
    assert_match(/Lost cat/, act(a, "board search all grey"))
  end

  def test_anonymous_posts_keep_the_author_for_staff
    boot_guild
    a = player("Alice")
    b = player("Bob")
    act(a, "note write anon I did it = it was me")
    out = act(b, "board read anon 1")
    assert_match(/Anonymous/, out)
    refute_match(/Alice/, out)
    refute_match(/Alice/, act(b, "board search anon by alice"), "searching by author doesn't unmask")
    s = staff
    assert_match(/written by Alice/, act(s, "notemod author anon 1"))
  end

  # -- drafts and the editor ------------------------------------------------------------------------

  def test_editor_and_draft_recovery_after_disconnect
    nboot
    a = player("Alice")
    act(a, "note write general Long one")
    s = a.session
    s.type("line one")
    s.type("line two")
    s.type(".r 2 line 2")
    s.type(".i 1 zero")
    assert_equal ["zero", "line one", "line 2"], @ns.drafts(a).first["lines"], "every change is kept at once"
    # the connection drops
    a.session = nil
    @engine.events.publish(:character_logout, character: a)
    restart
    a = player("Alice")
    @engine.events.publish(:character_login, character: a)
    assert(a.heard.any? { |l| l =~ /draft/i } || a.session.lines.any? { |l| l =~ /draft/i }, "told of the draft at login")
    assert_match(/note on general/, act(a, "note drafts"))
    act(a, "note continue")
    a.session.type("three")
    a.session.type(".")
    n = @ns.note("general", 1)
    assert_equal "zero\nline one\nline 2\nthree", n.body
    assert_empty @ns.drafts(a)
  end

  def test_editor_save_cancel_and_publish
    nboot
    a = player("Alice")
    act(a, "note write general Later")
    a.session.type("kept")
    a.session.type(".s")
    assert_empty a.session.handlers
    assert_equal 1, @ns.drafts(a).size
    assert_match(/Posted|as #1/, act(a, "note publish 1"))
    act(a, "note write general Gone")
    a.session.type("x")
    a.session.type(".q")
    assert_empty @ns.drafts(a)
    assert_equal 1, @ns.data("general").count
  end

  # -- reading state --------------------------------------------------------------------------------

  def test_unread_tracking_catchup_bookmarks
    nboot
    a = player("Alice")
    b = player("Bob")
    3.times do |i|
      act(a, "note write general N#{i} = body #{i}")
      advance(30)
    end
    gb = board(:general)
    assert_equal 3, @ns.unread_count(b, gb)
    assert_match(/body 0/, act(b, "note unread"))
    assert_equal 2, @ns.unread_count(b, gb)
    act(b, "board read general 3")
    assert_equal 1, @ns.unread_count(b, gb), "out-of-order reads count"
    act(b, "board catchup general")
    assert_equal 0, @ns.unread_count(b, gb)
    assert_match(/Bookmarked/, act(b, "note bookmark general 2 good one"))
    assert_match(/good one/, act(b, "note bookmarks"))
    act(a, "note delete general 2")
    refute_match(/body 1/, act(b, "note bookmarks"), "a deleted note's text isn't shown through a bookmark")
  end

  def test_search_by_author_subject_and_date
    nboot
    a = player("Alice")
    b = player("Bob")
    act(a, "note write general Apples = red fruit")
    advance(86_400 * 3)
    act(b, "note write general Pears = green fruit")
    assert_match(/Pears/, act(a, "board search general fruit by bob"))
    refute_match(/Apples/, act(a, "board search general fruit by bob"))
    assert_match(/Apples/, act(a, "board search all subject apples"))
    day = Time.at(1_800_000_000 + 86_400).utc.strftime("%Y-%m-%d")
    out = act(a, "board search all fruit since #{day}")
    assert_match(/Pears/, out)
    refute_match(/Apples/, out)
  end

  # -- notifications --------------------------------------------------------------------------------

  def test_notifications_reach_only_eligible_readers
    boot_guild
    a = player("Alice")
    b = player("Bob")
    c = player("Cara")
    s = staff
    act(b, "board subscribe secret")
    assert_match(/no such board/i, act(c, "board subscribe secret"))
    act(c, "note prefs live all")
    act(s, "note prefs live all")
    [a, b, c, s].each { |x| x.heard.clear }
    act(a, "note write secret Hush = members only")
    assert(b.heard.any? { |l| l =~ /Hush|Secret/ } || b.session.gmcps.any? { |p, _| p == "Notes.Notify" }, "a member hears")
    refute(c.heard.any? { |l| l =~ /Hush|Secret|members only/ }, "a non-member hears nothing")
    refute(c.session.gmcps.any? { |p, d| p == "Notes.Notify" && d.to_s =~ /secret|Hush/i })
    refute(s.heard.any? { |l| l =~ /Hush/ }, "staff aren't told of private boards either")
    c.heard.clear
    act(s, "note write staff Ops = staff stuff")
    refute(c.heard.any? { |l| l =~ /Ops|Staff/ })
    c.heard.clear
    act(s, "note write announcements Big = news")
    assert(c.heard.any? { |l| l =~ /Big|Announcements/ }, "announcements reach everyone")
    c.heard.clear
    act(a, "note write quiet Shh = nobody")
    refute(c.heard.any? { |l| l =~ /Shh/ }, "notify none")
  end

  def test_mentions_and_unsubscribe
    nboot
    a = player("Alice")
    b = player("Bob")
    act(b, "board unsubscribe general")
    b.heard.clear
    act(a, "note write general Hey = no mention")
    refute(b.heard.any? { |l| l =~ /Hey/ })
    advance(30)
    act(a, "note write general Hey2 = ping @bob")
    assert(b.heard.any? { |l| l =~ /mention|Hey2/i }, "a mention reaches an unsubscribed reader")
  end

  def test_login_summary_and_gmcp_unread
    nboot
    a = player("Alice")
    act(a, "note write general Hi = one")
    b = player("Bob")
    b.session.gmcps.clear
    @engine.events.publish(:character_login, character: b)
    assert(b.heard.any? { |l| l =~ /unread|new note/i } || b.session.lines.any? { |l| l =~ /unread|new note/i })
    advance(2)
    unread = b.session.gmcps.select { |p, _| p == "Notes.Unread" }.last
    assert unread, "Notes.Unread sent"
    assert_equal 1, unread[1]["boards"].find { |x| x["id"] == "general" }["unread"]
  end

  # -- letters and journals -------------------------------------------------------------------------

  def test_letters_are_private
    nboot
    a = player("Alice")
    b = player("Bob")
    c = player("Cara")
    act(a, "note send bob Meet = at noon")
    assert_match(/at noon/, act(b, "note letters 1"))
    assert_match(/no such|not for you|no letter/i, act(c, "note letters 1"))
    refute_match(/Meet/, act(c, "board search all noon"))
    assert_match(/Meet/, act(b, "board search all noon"))
    assert_match(/sent/, act(b, "note reply letters 1 = ok"))
    assert_match(/ok/, act(a, "note letters 2"))
  end

  def test_journals_are_private_and_staff_reads_are_logged
    nboot
    a = player("Alice")
    b = player("Bob")
    act(a, "journal write backstory Origins = born in a barn")
    assert_match(/Origins/, act(a, "journal backstory"))
    assert_match(/Origins/, act(a, "journal search barn"))
    assert_match(/born in a barn/, act(a, "journal read 1"))
    refute_match(/Origins/, act(b, "journal search barn"))
    refute_match(/Origins/, act(b, "journal"))
    s = staff
    assert_match(/Origins/, act(s, "notemod journal alice"))
    assert(@ns.moderation_log.any? { |e| e["action"].to_s.include?("journal") })
    assert_match(/Huh|isn't|not allowed|can't/i, act(b, "notemod journal alice"))
  end

  # -- moderation -----------------------------------------------------------------------------------

  def test_reports_pin_lock_archive_restore
    nboot
    a = player("Alice")
    b = player("Bob")
    s = staff
    act(a, "note write general Rude = rude words")
    act(b, "note report general 1 it is rude")
    assert(s.heard.any? { |l| l =~ /report/i }, "staff told of a report")
    assert_match(/rude/, act(s, "notemod reports"))
    act(s, "notemod resolve 1 warned")
    assert_match(/No open reports/, act(s, "notemod reports"))
    act(s, "notemod lock general 1")
    assert_match(/locked/i, act(b, "note reply general 1 = hey"))
    act(s, "notemod pin general 1")
    assert @ns.note("general", 1).pinned
    act(s, "notemod delete general 1 abuse")
    assert_match(/no such|There is no/i, act(b, "board read general 1"))
    act(s, "notemod restore general 1")
    assert_match(/rude words/, act(b, "board read general 1"))
    acts = @ns.moderation_log(50).map { |e| e["action"] }
    %w[resolve lock pin delete restore].each { |x| assert_includes acts, x }
  end

  def test_retention_expiry_and_tombstone_purge
    boot_guild
    a = player("Alice")
    act(a, "note write general Old = old")
    advance(30)
    act(a, "note write general type bounty target=wolf Hunt = a wolf") if @ns.defs.board("general")["types"]
    @ns.post_system("town", subject: "Wanted", body: "a wolf", type: "bounty", fields: { "target" => "wolf", "reward" => "5" })
    act(a, "note delete general 1")
    ev = watch(:note_expired)
    advance(86_400 * 31)
    @ns.sweep
    assert_equal 1, ev[:note_expired].size, "the bounty expired after 14 days"
    refute @ns.note("general", 1), "tombstones purged after deleted_days"
  end

  # -- persistence ----------------------------------------------------------------------------------

  def test_survives_restart_and_hot_reboot
    nboot
    a = player("Alice")
    act(a, "note write general Keep = me")
    act(a, "journal write Mine = private")
    act(a, "note send bob Hello = there")
    act(a, "board subscribe announcements")
    restart
    a = player("Alice")
    assert_match(/me/, act(a, "board read general 1"))
    assert_match(/private/, act(a, "journal read 1"))
    restart(hot: true)
    a = player("Alice")
    assert_match(/me/, act(a, "board read general 1"))
    advance(30)
    assert_match(/as #2/, act(a, "note write general Next = again"), "numbering continues")
  end

  def test_writes_are_batched_and_flushed_on_save
    nboot
    a = player("Alice")
    act(a, "note write general Soon = saved")
    refute @engine.store.read_json("notes/boards/general.json"), "not written at once"
    advance(6)
    assert @engine.store.read_json("notes/boards/general.json")
  end

  # -- scale ----------------------------------------------------------------------------------------

  def test_large_board
    boot_guild
    a = player("Alice")
    s = staff
    pack_board = board(:general)
    n = 3000
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    n.times { |i| @ns.post_system(pack_board.id, subject: "Note #{i}", body: "body #{i} #{i.even? ? 'even' : 'odd'}") }
    assert_equal n, @ns.data("general").count
    out = act(a, "board general 100")
    assert_match(/Note/, out)
    assert_match(/body 1234 even/, act(a, "board read general 1235"))
    res = @ns.search(a, text: "odd", limit: 50)
    assert_equal 50, res.size, "search is bounded"
    advance(6)
    restart
    assert_equal n, @ns.data("general").count
    dt = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
    assert_operator dt, :<, 30, "3000 notes stay quick"
    refute_nil s
  end
end
