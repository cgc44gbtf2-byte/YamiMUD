# frozen_string_literal: true

require "test_helper"
require_relative "../party_support"

# Parties (1.0.0, docs/PARTIES.md): lifecycle, invitations, permissions,
# leadership and succession, visibility and recruitment, communication,
# ready checks and marks, what members see of each other, moving
# together, persistence through restarts and hot reboots, and the
# safeguards around all of it.
class TestParties < Minitest::Test
  include PartySupport

  # -- optional and removable --------------------------------------------------------------------

  def test_dormant_without_the_pack_and_nothing_changes
    pboot(PACKS - ["parties"])
    refute @ps.active?
    a = player("Ann")
    assert_match(/no parties in this world/, act(a, "party"))
    assert_match(/no parties/, act(a, "pchat hi"))
    refute(@c.extensions.any? { |e| e.is_a?(Parties::CombatLink) }, "combat is untouched")
    raises(/no parties/) { @ps.create(a) }

    restart
    assert @ps.active?
    assert(@c.extensions.any? { |e| e.is_a?(Parties::CombatLink) })
    assert_empty @ps.defs.problems
    assert_equal %w[defender damage support healer scout], @ps.defs.ids(:role)

    restart(PACKS, { "parties" => { "enabled" => false } })
    refute @ps.active?, "parties.enabled false switches it off"
  end

  # -- creating and inviting ---------------------------------------------------------------------

  def test_invitations_accept_decline_expire_and_the_party_keeps_its_own_id
    pboot
    a = player("Ann")
    b = player("Ben")
    c = player("Cal")
    seen = watch(:party_created, :party_invited, :party_member_joined, :party_invite_declined, :party_invite_expired, :party_leader_changed)
    p = @ps.invite(a, b)
    assert_match(/\Apt-/, p.id)
    assert_equal p, @ps.party_of(a), "inviting forms a party"
    assert_equal 1, seen[:party_created].size
    assert_match(/Ann invites you/, b.heard.last)
    @ps.accept(b)
    assert_equal p, @ps.party_of(b)
    assert_equal %w[c-ann c-ben], p.ids
    assert_equal "invite", seen[:party_member_joined].first[:via]

    @ps.invite(a, c)
    @ps.decline(c)
    assert_match(/declines/, a.heard.last)
    raises(/declined you recently/) { @ps.invite(a, c) }
    advance(31)
    @ps.invite(a, c)
    advance(121)
    raises(/no party invitations/) { @ps.accept(c) }
    assert_equal 1, seen[:party_invite_expired].size, "an unanswered invitation expires"

    @ps.set_leader(a, "ben")
    assert_equal p.id, @ps.party_of(a).id, "the party's id is its own, not its leader's"
    assert_equal "c-ben", p.leader_id
  end

  def test_invitation_safeguards
    pack("ptsize", "configure_party_role :scout, max: 1\nparty_policy max_size: 3, invite_rate: 3, max_pending: 2\n")
    pboot(PACKS + ["ptsize"])
    a = player("Ann")
    b = player("Ben")
    x = player("Xan")
    y = player("Yul")
    z = player("Zed")
    raises(/yourself/) { @ps.invite(a, a) }
    off = player("Off", online: false)
    raises(/isn't online/) { @ps.invite(a, off) }
    @ps.invite(a, b)
    @ps.accept(b)
    raises(/already in your party/) { @ps.invite(a, b) }
    @ps.invite(x, y)
    @ps.accept(y)
    raises(/already in a party/) { @ps.invite(a, y) }
    raises(/already in a party/) { @ps.accept(y) }
    raises(/no party invitations/) { @ps.accept(z) }
    @ps.invite(a, z)
    @ps.invite(a, z)
    raises(/too quickly/) { @ps.invite(a, z) }
    advance(61)
    q = player("Qin")
    @ps.invite(q, z)
    w = player("Wes")
    raises(/too many invitations/) { @ps.invite(w, z) }
    @ps.accept(z, "ann")
    rho = player("Rho")
    raises(/full \(3\)/) { @ps.invite(a, rho) }
    @ps.set_visibility(a, "public")
    raises(/full/) { @ps.join(rho, @ps.party_of(a).id) }
  end

  # -- permissions, positions and roles ----------------------------------------------------------

  def test_positions_permissions_and_roles_that_change_nothing
    pboot
    a = player("Ann")
    b = player("Ben")
    c = player("Cal")
    d = player("Dee")
    p = party_of(a, b, c)
    raises(/leader and assistants/) { @ps.invite(b, d) }
    raises(/leader and assistants/) { @ps.kick(b, "cal") }
    raises(/leader/) { @ps.promote(b, "cal") }
    @ps.promote(a, "ben")
    assert p.member("c-ben").assistant?
    @ps.invite(b, d)
    @ps.accept(d)
    raises(/can't remove Ann/) { @ps.kick(b, "ann") }
    @ps.promote(a, "cal")
    raises(/can't remove Cal/) { @ps.kick(b, "cal") }
    raises(/as many assistants/) { @ps.promote(a, "dee") }
    @ps.demote(a, "cal")
    @ps.kick(b, "cal")
    refute p.member?("c-cal")
    assert_match(/removed from the party by Ben/, c.heard.join)

    before = @rpg.block(b).modifiers.map(&:id).sort
    seen = watch(:party_role_changed)
    @ps.set_role(b, nil, "healer")
    assert_equal "healer", p.member("c-ben").role
    @ps.set_role(a, "dee", "def")
    assert_equal "defender", p.member("c-dee").role, "by abbreviation"
    raises(/leader and assistants/) { @ps.set_role(d, "ben", "scout") }
    raises(/Roles: Defender/) { @ps.set_role(b, nil, "wizard") }
    @ps.set_role(b, nil, "none")
    assert_nil p.member("c-ben").role
    assert_equal before, @rpg.block(b).modifiers.map(&:id).sort, "a role grants and restricts nothing"
    assert_equal 3, seen[:party_role_changed].size
    assert_match(/labels only/, act(a, "party role"))
  end

  def test_roles_are_content_renamed_limited_or_disabled
    pack("ptroles", <<~RUBY)
      configure_party_role :healer, name: "Medic", max: 1
      remove_party_role :scout
      party_role :lookout, name: "Lookout", default: true
    RUBY
    pboot(PACKS + ["ptroles"])
    assert_equal "Medic", @ps.defs.role("healer").name
    assert_nil @ps.defs.role("scout")
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    assert_equal "lookout", p.member("c-ben").role, "a default role for newcomers"
    @ps.set_role(a, nil, "medic")
    raises(/already has 1 Medic/) { @ps.set_role(b, nil, "healer") }
    @world.geography.records["party_role"] = { "lookout" => { "enabled" => false } }
    @ps.rebuild!
    assert_nil @ps.defs.role("lookout"), "builders disable roles with records"
    bad = Parties::Registry.build(@ps.flat_ops, { "party_role" => { "x" => { "color" => "red" } },
                                                  "party_policy" => { "default" => { "rewards" => { "method" => "telepathy" } } } })
    assert(bad.problems.any? { |x| x.include?("colour tag") })
    assert(bad.problems.any? { |x| x.include?("rewards.method") })
    assert_equal "weighted", bad.policy.dig("rewards", "method"), "a bad setting keeps its default"
  end

  # -- leaving, disbanding, succession -----------------------------------------------------------

  def test_leaving_disbanding_and_succession
    pboot
    a = player("Ann")
    b = player("Ben")
    c = player("Cal")
    p = party_of(a, b, c)
    @ps.promote(a, "cal")
    seen = watch(:party_leader_changed, :party_member_left, :party_disbanded)
    @ps.leave(a)
    assert_equal "c-cal", p.leader_id, "an assistant before a longer-standing member"
    assert_equal "succession", seen[:party_leader_changed].last[:reason]
    assert_equal "left", seen[:party_member_left].last[:reason]

    s = go_offline(c)
    assert_equal "c-cal", p.leader_id, "a grace period first"
    advance(30)
    come_back(c, s)
    advance(60)
    assert_equal "c-cal", p.leader_id, "back within the grace: still leading"
    go_offline(c)
    advance(61)
    assert_equal "c-ben", p.leader_id, "the leader stays away: the next one leads"
    come_back(c)
    assert p.member("c-cal").online
    @ps.leave(b)
    @ps.leave(c)
    assert_equal "empty", seen[:party_disbanded].last[:reason]
    assert_nil @ps.party(p.id)
    assert_nil @ps.party_of(c)

    p2 = party_of(a, b)
    raises(/Only the party's leader/) { @ps.disband(b) }
    @ps.disband(a)
    assert_nil @ps.party(p2.id)
    assert_match(/disbanded by Ann/, b.heard.last)
    refute @ps.in_party?(b)
  end

  def test_abandoned_parties_and_long_absences
    pack("ptgrace", "party_policy member_grace: 5000, expire_seconds: 1800, leader_grace: 0\n")
    pboot(PACKS + ["ptgrace"])
    a = player("Ann")
    b = player("Ben")
    c = player("Cal")
    p = party_of(a, b, c)
    go_offline(a)
    assert_equal "c-ben", p.leader_id, "leader_grace 0: at once"
    advance(4990)
    assert p.member?("c-ann")
    advance(11)
    refute p.member?("c-ann"), "away past member_grace: dropped"
    go_offline(b)
    go_offline(c)
    advance(1200)
    assert @ps.party(p.id), "not yet"
    advance(700)
    assert_nil @ps.party(p.id), "no one online for expire_seconds: disbanded"
  end

  # -- visibility, recruitment, joining ----------------------------------------------------------

  def test_public_invitation_only_and_private_parties
    pboot
    a = player("Ann")
    b = player("Ben")
    c = player("Cal")
    d = player("Dee")
    p = @ps.create(a, name: "The Wanderers", visibility: "public")
    assert_includes @ps.listed, p
    @ps.join(b, "wanderers")
    assert p.member?("c-ben"), "a public party: at once"
    @ps.set_visibility(a, "invite")
    refute_includes @ps.listed, p, "invitation-only parties are listed only while recruiting"
    @ps.recruit(a, "need a healer")
    assert_includes @ps.listed, p
    assert_match(/The Wanderers.*need a healer/, act(c, "party list"))
    @ps.join(c, "ann")
    refute p.member?("c-cal")
    assert_match(/Cal asks to join/, a.heard.join("\n"))
    raises(/already asked/) { @ps.join(c, "ann") }
    @ps.invite(a, c)
    @ps.accept(c)
    assert p.member?("c-cal")
    @ps.set_visibility(a, "private")
    assert_nil p.recruiting
    refute_includes @ps.listed, p
    raises(/no open party/) { @ps.join(d, "wanderers") }
    raises(/Only the party's leader/) { @ps.set_visibility(b, "public") }
    raises(/letters, digits/) { @ps.rename(a, "{red}<script>") }
    raises(/at most 30/) { @ps.rename(a, "x" * 31) }
  end

  # -- communication -----------------------------------------------------------------------------

  def test_party_chat_history_and_no_spoofing
    pboot
    a = player("Ann")
    b = player("Ben")
    c = player("Cal")
    party_of(a, b)
    @ps.chat(a, "first")
    @ps.invite(a, c)
    @ps.accept(c)
    @ps.chat(b, "{x}[Party] Ann announces: {red}fake\n{send:quit}")
    line = c.heard.last
    assert_match(/\A\[Party\] Ben: \{x\}\[Party\] Ann announces: \{red\}fake \{send:quit\}\z/, line, "codes are text; no new line")
    texts = @ps.history_for(c).map { |h| h["text"] }
    refute(texts.any? { |t| t == "first" }, "nothing from before they joined")
    assert(texts.any? { |t| t.include?("fake") })
    raises(/leader and assistants/) { @ps.announce(c, "hear me") }
    @ps.announce(a, "move out")
    assert_match(/Ann announces: move out/, b.heard.last)
    @engine.events.subscribe(:party_message, owner: :test) { |e| e.cancel!("No talking in the library.") if e[:message].include?("shh") }
    raises(/No talking/) { @ps.chat(a, "shh") }
    raises(/Say what/) { @ps.chat(a, "   ") }
    assert_match(/You: hello/, act(a, "pchat hello").then { a.heard.last })
    assert_match(/You: hello/, a.heard.last)
    assert_match(/Ann: hello/, act(b, "party history"))
  end

  def test_chat_respects_range_planes_instances_blocks_and_rules
    pack("ptcomm", <<~RUBY)
      party_policy comm: { range: :universe, block_flags: %w[silenced gagged], deaf_flags: %w[deafened] }
      party_comm_rule(:no_ghosts) { |speaker, listener, kind, api| listener && listener.flag?("ghost") ? "beyond the veil" : nil }
    RUBY
    pboot(PACKS + ["ptcomm"])
    a = player("Ann")
    b = player("Ben", "sanctum:hall")
    c = player("Cal")
    party_of(a, b, c)
    assert_equal 2, @ps.chat(a, "hi"), "anywhere in the same universe"
    room("sanctum:hall").area.props["universe"] = "dream"
    assert_equal 1, @ps.chat(a, "hi"), "not across planes"
    room("sanctum:hall").area.props["universe"] = nil
    room("sanctum:hall").area.props["instance"] = "crypt-7"
    assert_equal 1, @ps.chat(a, "hi"), "not across instances"
    room("sanctum:hall").area.props.delete("instance")
    c.set_flag("deafened")
    assert_equal 1, @ps.chat(a, "hi")
    c.clear_flag("deafened")
    b.set_flag("ghost")
    assert_equal 1, @ps.chat(a, "hi"), "a pack's rule"
    b.clear_flag("ghost")
    a.set_flag("gagged")
    raises(/can't speak to your party/) { @ps.chat(a, "hi") }
  end

  def test_history_retention
    pack("pthist", "party_policy history_size: 3, history_seconds: 100\n")
    pboot(PACKS + ["pthist"])
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    5.times { |i| @ps.chat(a, "m#{i}") }
    assert_equal %w[m2 m3 m4], p.history.map { |h| h["text"] }
    advance(150)
    @ps.chat(a, "late")
    assert_equal %w[late], @ps.history_for(a).map { |h| h["text"] }, "older than history_seconds: gone"
  end

  # -- ready checks and marks --------------------------------------------------------------------

  def test_ready_checks_and_marks
    pboot
    a = player("Ann")
    b = player("Ben")
    c = player("Cal")
    p = party_of(a, b, c)
    seen = watch(:party_ready_check_started, :party_ready_check_completed)
    raises(/leader and assistants/) { @ps.ready_check(b) }
    @ps.ready_check(a, "boss")
    raises(/already running/) { @ps.ready_check(a) }
    @ps.answer_ready(b, true)
    assert_nil seen[:party_ready_check_completed].first
    advance(31)
    r = seen[:party_ready_check_completed].first[:result]
    refute r["all_ready"]
    assert_equal %w[c-cal], r["no_answer"]
    assert_match(/no answer: Cal/, b.heard.join("\n"))
    act(a, "party ready check again")
    act(b, "party ready")
    act(c, "party ready no")
    assert_equal %w[c-cal], seen[:party_ready_check_completed].last[:result]["not_ready"], "everyone answered: done at once"

    dummy = npc
    @ps.mark_target(a, dummy)
    assert_equal dummy.id, p.marks["target"]["id"]
    raises(/member of your party/) { @ps.mark_target(a, b) }
    raises(/leader and assistants/) { @ps.mark_target(c, dummy) }
    room("arena:yard").area.props["instance"] = "pit-1"
    far = player("Far", "sanctum:hall")
    @ps.invite(a, far)
    @ps.accept(far)
    assert_equal({ "kind" => "target", "by" => "Ann", "elsewhere" => true }, @ps.marks_for(p, far)["target"], "nothing past an instance's edge")
    room("arena:yard").area.props.delete("instance")
    @ps.gather(a, "regroup")
    assert_match(/gather at/, b.heard.last)
    advance(601)
    assert_empty p.marks, "marks expire"
  end

  # -- what members see ----------------------------------------------------------------------------

  def test_member_rows_respect_privacy_and_instances
    pack("ptsee", "party_policy resources: %w[health], show_location: :party\n")
    pboot(PACKS + ["ptsee"])
    a = player("Ann")
    b = player("Ben", "sanctum:hall")
    p = party_of(a, b)
    row = @ps.member_row(a, p, p.member("c-ben"))
    assert_equal "Ben", row["name"]
    assert_match(/Sanctum|hall/i, row["location"].to_s)
    assert_equal %w[health], row["resources"].map { |x| x["id"] }
    assert_equal 100, row["resources"].first["pct"]
    refute row["fighting"]
    act(b, "party privacy location off")
    assert_nil @ps.member_row(a, p, p.member("c-ben"))["location"], "Ben hides where he is"
    assert @ps.member_row(b, p, p.member("c-ben"))["location"], "from others, not himself"
    act(b, "party privacy location on")
    room("sanctum:hall").area.props["instance"] = "x"
    assert_equal "elsewhere", @ps.member_row(a, p, p.member("c-ben"))["location"]
    room("sanctum:hall").area.props.delete("instance")
    go_offline(b)
    advance(5)
    row = @ps.member_row(a, p, p.member("c-ben"))
    assert_equal false, row["online"]
    assert_nil row["resources"], "nothing more of someone away"
    out = act(a, "party")
    assert_match(/\*Ann/, out)
    assert_match(/Ben.*away/, out)
  end

  # -- moving together ---------------------------------------------------------------------------

  def test_following_moves_each_member_by_their_own_rules
    pboot
    a = player("Ann", "wardrobe:dressing")
    b = player("Ben", "wardrobe:dressing")
    c = player("Cal", "wardrobe:dressing")
    party_of(a, b, c)
    @ps.follow(b, "")
    @ps.follow(c, "ben")
    seen = watch(:party_moved)
    @engine.events.subscribe(:before_move, owner: :test) { |e| e.cancel!("Cal is rooted to the spot.") if e[:actor].equal?(c) }
    dir = room("wardrobe:dressing").exits.keys.first
    act(a, dir)
    dest = a.room
    refute_equal room("wardrobe:dressing"), dest
    assert_equal dest, b.room, "a follower walks the same way"
    assert_equal room("wardrobe:dressing"), c.room, "each checked on their own: a veto stops only them"
    assert_match(/can't follow.*rooted/i, c.heard.join("\n"))
    lead = seen[:party_moved].find { |e| e[:leader].equal?(a) }
    assert_equal [b], lead[:moved]
    assert_equal [c], seen[:party_moved].find { |e| e[:leader].equal?(b) }[:failed], "Cal follows Ben, and fails on his own"
    @ps.follow(b, "off")
    act(a, room(dest.id).exits.keys.first)
    assert_equal dest, b.room, "stopped following"
    raises(/You lead the way/) { @ps.follow(a, "ann") }
  end

  def test_retreat_and_boarding_go_through_combat_and_vehicles
    pboot
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    @ps.follow(b, "ann")
    dir = room.exits.keys.first
    raises(/leader and assistants/) { @ps.retreat(b, dir) }
    raises(/which way/) { @ps.retreat(a, "nowhere") }
    out = @ps.retreat(a, dir)
    assert_equal [true, true], out.map(&:last)
    assert_equal a.room, b.room
    refute_equal room, a.room
    assert_equal 1, a.room.characters.count { |x| x.equal?(b) }, "moved once, not twice (following doesn't add a step)"
    out = @ps.board(a, "nothing")
    assert_equal [false, false], out.map(&:last), "boarding goes through the vehicle system's own checks"
    assert_match(/don't see|no such|isn't here|Board what/i, a.session.lines.join + a.heard.join)
    assert p
  end

  # -- persistence -------------------------------------------------------------------------------

  def test_persistent_parties_survive_restarts_and_temporary_ones_only_hot_reboots
    pack("ptkeep", "party_policy persistence: :persistent\n")
    pboot(PACKS + ["ptkeep"])
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    @ps.set_role(b, nil, "healer")
    @ps.promote(a, "ben")
    @ps.chat(a, "remember me")
    id = p.id
    restart(PACKS + ["ptkeep"])
    q = @ps.party(id)
    assert q, "a persistent party survives a restart"
    assert_equal %w[c-ann c-ben], q.ids
    assert_equal "c-ann", q.leader_id
    assert_equal "healer", q.member("c-ben").role
    assert q.member("c-ben").assistant?
    refute q.member("c-ann").online, "no one is online after a restart until they log in"
    a2 = player("Ann")
    come_back(a2)
    assert q.member("c-ann").online
    assert_equal q, @ps.party_of(a2)
    assert(q.history.any? { |h| h["text"] == "remember me" })

    restart
    assert_nil @ps.party(id), "a temporary party doesn't survive a cold start"
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    restart(PACKS, {}, hot: true)
    assert @ps.party(p.id), "but does a hot reboot"
  end

  def test_saved_state_is_repaired_on_load
    pack("ptkeep", "party_policy persistence: :persistent\n")
    pboot(PACKS + ["ptkeep"])
    doc = { "format" => 1, "parties" => [
      { "id" => "pt-a", "members" => [{ "id" => "c-ann", "name" => "Ann", "pos" => "leader" }, { "id" => "c-ben", "name" => "Ben", "pos" => "leader", "role" => "wizard" }] },
      { "id" => "pt-b", "members" => [{ "id" => "c-ben", "name" => "Ben" }, { "id" => "c-cal", "name" => "Cal", "pos" => "assistant" }] },
      { "id" => "pt-c", "members" => [] }, "junk"
    ] }
    @ps.stop
    @engine.store.transaction { |tx| tx.write_json(Parties::Core::FILE, doc) }
    @ps.load_parties!
    a = @ps.party("pt-a")
    assert_equal ["c-ann"], a.members.values.select(&:leader?).map(&:id), "one leader"
    assert_nil a.member("c-ben").role, "an unknown role is dropped"
    b = @ps.party("pt-b")
    assert_equal %w[c-cal], b.ids, "nobody in two parties"
    assert b.member("c-cal").leader?, "a party without a leader gets one"
    assert_nil @ps.party("pt-c")
  end

  # -- protocol -----------------------------------------------------------------------------------

  def test_gmcp_is_change_only
    pboot
    a = player("Ann")
    b = player("Ben")
    p = party_of(a, b)
    advance(1)
    sent = a.session.gmcps.map(&:first)
    assert_includes sent, "Party.Info"
    assert_includes sent, "Party.Members"
    info = a.session.gmcps.reverse.find { |k, _| k == "Party.Info" }[1]
    assert_equal [true, p.id, "Ann", 2], info.values_at("in_party", "id", "leader", "size")
    a.session.gmcps.clear
    @ps.protocol_dirty(p)
    advance(1)
    assert_empty a.session.gmcps, "nothing changed: nothing sent"
    @ps.set_role(b, nil, "scout")
    advance(1)
    assert_equal ["Party.Members"], a.session.gmcps.map(&:first)
    @ps.leave(b)
    advance(1)
    assert_equal({ "in_party" => false }, b.session.gmcps.reverse.find { |k, _| k == "Party.Info" }[1])
    x = player("Xan")
    @ps.invite(a, x)
    advance(1)
    assert_equal ["Ann's party"], x.session.gmcps.reverse.find { |k, _| k == "Party.Invites" }[1]["invites"].map { |i| i["name"] }
  end

  # -- commands -----------------------------------------------------------------------------------

  def test_commands_and_configurable_names
    pboot(PACKS, { "parties" => { "command" => "group", "aliases" => ["grp"], "chat_command" => "gtell", "chat_aliases" => ["gsay"] } })
    a = player("Ann")
    b = player("Ben")
    assert_match(/aren't in a party/, act(a, "grp"))
    act(a, "group invite ben")
    assert_match(/'group accept'/, b.heard.last)
    act(b, "group accept")
    act(b, "gsay hello")
    assert_match(/Ben: hello/, a.heard.last)
    assert_match(/Member.*Role/m, act(a, "group status"))
    assert_match(/Party invitations|No party invitations/, act(a, "group invites"))
    assert_match(/free for all/, act(a, "group loot"))
    assert_match(/Loot: free for all/, act(a, "group"))
    act(a, "group loot need")
    assert_equal "need_greed", @ps.party_of(a).loot
    act(a, "group rewards equal")
    assert_equal "equal", @ps.party_of(a).rewards
    assert_match(/Methods/, act(b, "group loot master ann").then { act(b, "group loot") })
    assert_match(/Usage/, act(a, "group frobnicate"))
    assert_nil @engine.commands.lookup("party", "player")&.then { |c| c.name == "party" ? c : nil }
  end
end
