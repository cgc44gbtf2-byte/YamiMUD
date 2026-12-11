# frozen_string_literal: true

require "test_helper"
require_relative "../appearance_support"

# 0.24.1: the five issues found in the review of 0.24.0's equipment
# appearance effects, each reproduced here before its fix:
#
#   1. transformation conditions compared the instance id, not the
#      transformation's (and transformations ending changed nothing)
#   2. environment-dependent effects of items with no carrier (on the
#      ground, in an unowned container) were cached regardless of the room
#   3. item tags and item looks skipped the visibility resolver (senses,
#      perception, category defaults, owner-only without a carrier)
#   4. stacks merged items whose cosmetic state differed
#   5. after a restart only the earliest temporary effect per entity had a
#      timer, nothing was primed, and timers were duplicated, outlived
#      their items and survived failed units
class TestEffectsReview < Minitest::Test
  include AppearanceSupport

  FPACKS = %w[example worldkit rpg resources equipment combat appearance vehicles economy advancement effects].freeze

  REVIEW_PACK = <<~RUBY
    appearance_policy max_item_effects: 6
    effect_category :secret, name: "Secrets", visibility: :owner
    appearance_effect :wolf_eyes, scope: :wearer, auto: true, text: "{His} eyes burn amber.", room: "eyes burning amber",
                                  when: { transformation: :werewolf }
    appearance_effect :mutant_sheen, scope: :wearer, auto: true, text: "Patterns crawl over {him}.", when: { transformation: %w[mutation] }
    appearance_effect :ghost_sheen, category: :glow, auto: true, applies: %w[weapon], short: "ghost-lit",
                                    text: "A ghostly sheen clings to {his} {item}.", detail: "A ghostly sheen clings to it.",
                                    visibility: :senses, senses: %w[magic], when: { proto: "effects:runed_blade" }
    appearance_effect :makers_sigil, category: :secret, auto: true, applies: %w[weapon], short: "sigil-marked",
                                     text: "A maker's sigil shows on {his} {item}.", detail: "A maker's sigil is cut into it.",
                                     when: { proto: "effects:runed_blade" }
    appearance_effect :owner_glint, auto: true, applies: %w[weapon], visibility: :owner, short: "owner-glinting",
                                    detail: "It glints for its owner.", text: "It glints.", when: { proto: "effects:runed_blade" }
    appearance_effect :whisper, auto: true, applies: %w[weapon], visibility: :audible, sound: "Something whispers nearby.",
                                short: "whispering", text: "It whispers.", when: { proto: "effects:runed_blade" }
  RUBY

  def setup
    super
    pack("fxrev", REVIEW_PACK)
  end

  # Boots with the scheduler and the game clock on the test's time, so
  # timers restored at startup fall due when the test says.
  def fxboot
    cfg = Config.deep_merge({ "game" => { "content_packs" => FPACKS + %w[fxrev], "start_room" => "sanctum:hall", "strict_content" => true } }, {})
    @engine = Engine.new(build_config(@root, cfg))
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    @engine.rpg.clock = -> { 1_800_000_000.0 + @t }
    @engine.boot!
    @c = @engine.combat
    @rpg = @engine.rpg
    @g = @engine.gear
    @world = @engine.world
    @eco = @engine.economy
    @a = @engine.appearance
    @c.use_clock!(-> { @t })
    @a.rng = Dice.new(0.99)
    @engine
  end

  def restart
    @engine.shutdown!
    fxboot
  end

  def advance(dt)
    @t += dt
    @engine.scheduler.run_due
  end

  def hero(name = "Aria") = person(name, attrs: { "presentation" => "woman" }).tap { |c| @rpg.set_base(c, :strength, 40) }
  def ids(list) = list.map(&:id)
  def room = @world.room("wardrobe:dressing")
  def timers = @engine.scheduler.tasks_for(:appearance_fx)

  def watch(*names)
    seen = Hash.new { |h, k| h[k] = [] }
    names.each { |ev| @engine.events.subscribe(ev, owner: :test) { |e| seen[ev] << e } }
    seen
  end

  def fx_ids(seen, ev) = seen[ev].map { |e| e[:effect] }

  # -- 1. transformations ---------------------------------------------------------------------------

  def test_transformation_conditions_use_the_transformations_id
    fxboot
    a = hero
    @a.fx_check(a)
    seen = watch(:equipment_effect_activated, :equipment_effect_deactivated)
    inst = @a.transform(a, :werewolf)
    refute_equal "werewolf", inst, "the instance has its own id"
    assert_equal "werewolf", a.appearance_data["tf"].first["tf"]
    assert_includes ids(@a.wearer_effects(a)), "wolf_eyes", "the condition names the transformation"
    @a.untransform(a, "werewolf")
    refute_includes ids(@a.wearer_effects(a)), "wolf_eyes"
    assert_equal %w[wolf_eyes], fx_ids(seen, :equipment_effect_activated), "once"
    assert_equal %w[wolf_eyes], fx_ids(seen, :equipment_effect_deactivated), "once"
  end

  def test_several_transformations_replacement_and_expiry
    fxboot
    a = hero
    @a.fx_check(a)
    seen = watch(:equipment_effect_activated, :equipment_effect_deactivated)
    @a.transform(a, :mutation)
    @a.transform(a, :werewolf, duration: 30)
    assert_equal %w[mutant_sheen wolf_eyes], ids(@a.wearer_effects(a)).sort, "both at once"
    @a.transform(a, :polymorph_toad) # (the same group: replaces the wolf)
    assert_equal %w[mutant_sheen], ids(@a.wearer_effects(a))
    assert_equal %w[wolf_eyes], fx_ids(seen, :equipment_effect_deactivated)
    @a.transform(a, :werewolf, duration: 30) # (and back: replaces the toad)
    advance(31)
    refute_includes ids(@a.wearer_effects(a)), "wolf_eyes", "expired, without anyone looking"
    assert_equal %w[wolf_eyes wolf_eyes], fx_ids(seen, :equipment_effect_deactivated), "replaced once, expired once"
    assert_equal %w[mutant_sheen wolf_eyes wolf_eyes], fx_ids(seen, :equipment_effect_activated).sort
  end

  def test_transformation_effects_survive_a_restart_and_expire_after_it
    fxboot
    npc = @world.spawn("armory:bandit", into: room)
    @a.transform(npc, :werewolf, duration: 60)
    assert_includes ids(@a.wearer_effects(npc)), "wolf_eyes"
    id = npc.id
    restart
    npc = @world.find(id)
    assert_includes ids(@a.wearer_effects(npc)), "wolf_eyes", "restored from the saved transformation"
    seen = watch(:equipment_effect_deactivated)
    advance(61)
    assert_equal %w[wolf_eyes], fx_ids(seen, :equipment_effect_deactivated), "announced once after the restart"
  end

  # -- 2. environment, items without a carrier ------------------------------------------------------

  def test_ground_items_follow_the_light
    fxboot
    ring = @world.spawn("armory:silver_ring", into: room)
    lit = ->(r) { @a.instance_variable_set(:@light_memo, {}); r.respond_to?(:clear_flag) && r.clear_flag("dark") }
    lit.(room)
    refute_includes ids(@a.item_effects(ring)), "moonlit", "lit"
    room.set_flag("dark")
    @a.instance_variable_set(:@light_memo, {})
    assert_includes ids(@a.item_effects(ring)), "moonlit", "dark: the cache must notice"
    lit.(room)
    refute_includes ids(@a.item_effects(ring)), "moonlit", "lit again"

    box = @world.spawn("armory:backpack", into: room) # (an unowned container)
    ring.move_to(box)
    room.set_flag("dark")
    @a.instance_variable_set(:@light_memo, {})
    assert_includes ids(@a.item_effects(ring)), "moonlit", "in a container on the ground"
    other = @world.room("wardrobe:barbershop")
    lit.(other)
    ring.move_to(other)
    refute_includes ids(@a.item_effects(ring)), "moonlit", "moved to a lit room"
    room.clear_flag("dark")
  end

  # -- 3. visibility of item effects ----------------------------------------------------------------

  def test_item_effects_need_what_their_visibility_needs
    fxboot
    a = hero
    b = hero("Bram")
    blade = @world.spawn("effects:runed_blade", into: room) # (on the ground: nobody's)
    all = ids(@a.item_effects(blade))
    %w[ghost_sheen makers_sigil owner_glint whisper old_runes].each { |x| assert_includes all, x }
    look = plain(act(b, "look blade"))
    listing = plain(act(b, "look"))
    [look, listing].each do |out|
      refute_match(/ghost|sheen/, out, "a sense Bram lacks")
      refute_match(/sigil/, out, "the category's owner-only default")
      refute_match(/glint/, out, "owner-only, and nobody owns it")
    end
    assert_match(/Old gold runes are cut into it/, look)
    b.set_flag("sense_magic")
    assert_match(/ghostly sheen clings to it/, plain(act(b, "look blade")))
    assert_match(/ghost-lit/, plain(act(b, "look")))
    room.set_flag("dark")
    @a.instance_variable_set(:@light_memo, {})
    refute_match(/runes|ghost|sheen/, plain(act(b, "look blade")).to_s, "in the dark: nothing visual")
    room.clear_flag("dark")
    @a.instance_variable_set(:@light_memo, {})
    b.set_flag("blind")
    assert_empty @a.item_effect_lines(blade, b).grep(/runes|ghost/), "blind"
    b.clear_flag("blind")
    b.set_flag("deaf")
    assert_empty @a.item_effect_lines(blade, b).grep(/whispers/)
    b.clear_flag("deaf")
    assert_includes @a.item_effect_lines(blade, b), "Something whispers nearby.", "heard"

    blade.move_to(a)
    mine = plain(act(a, "inventory"))
    assert_match(/sigil-marked/, mine, "the owner knows the owner-only (the category's default)")
    known = @a.visible_item_effects(blade, a).map { |x, _| x.id }
    assert_includes known, "owner_glint"
    refute_includes known, "ghost_sheen", "but not what she has no sense for"
    refute_match(/ghost-lit/, mine)
    @g.equip(a, blade, force: true)
    seen = @a.visible_effects(a, b).map { |x, _| x.id }
    refute_includes seen, "makers_sigil"
    refute_includes seen, "owner_glint"
    pay = @a.look_payload(b, a, "x")["effects"].to_s
    refute_match(/sigil|glint|Maker/, pay, "GMCP: as the text")
    own = @g.equipment_payload(a)["slots"].flat_map { |sl| sl["items"] }.find { |x| x["id"] == blade.id }["effects"]["active"].map { |x| x["id"] }
    assert_includes own, "makers_sigil"
    refute_includes own, "ghost_sheen", "her own GMCP follows what she can perceive"
  end

  def test_partial_perception_category_defaults_and_targeting
    fxboot
    b = hero("Bram")
    sword = @world.spawn("armory:steel_sword", into: room)
    @g.change_item(sword) { |g| g["enh"] = { "refinement" => 15, "ascension" => 1 } }
    assert_match(/Crimson flames run along it/, plain(@a.item_effect_lines(sword, b).join(" ")))
    @a.instance_variable_set(:@light_memo, {})
    @engine.environment.stub(:light, 30) do # (dim: a glimpse)
      lines = @a.item_effect_lines(sword, b)
      assert_equal ["Firelight dances about it."], lines.grep(/Fire|flame/i), "only the vague text"
      assert_nil @a.item_tag(sword, b), "no tag from a glimpse"
    end
    @a.instance_variable_set(:@light_memo, {})
    blade = @world.spawn("effects:runed_blade", into: room)
    refute_match(/sigil/, @a.item_effect_lines(blade, b).join(" "), "the secret category's owner-only default, unowned on the floor")
    b.set_flag("sense_magic")
    refute_match(/a runed blade/, plain(act(b, "look ghostly")), "effects give nothing to target by")
    refute_match(/a runed blade/, plain(act(b, "look sigil")))
  end

  def test_a_hidden_effect_on_a_dropped_item_stays_hidden
    fxboot
    a = hero
    b = hero("Bram")
    blade = @world.spawn("effects:runed_blade", into: a)
    act(a, "effects hide old runes on blade")
    blade.move_to(room)
    refute_match(/runes|rune-carved/, plain(act(b, "look blade")))
    refute_match(/rune-carved/, plain(act(b, "look")))
  end

  # -- 4. stacks --------------------------------------------------------------------------------------

  def shard(holder, colors = nil, temp: nil)
    s = @world.spawn("forgehall:essence_shard", into: holder)
    if colors
      @a.apply_effect(s, :starlight)
      @a.change_item_fx(s) { |fx| fx["custom"] = { "starlight" => { "colors" => colors } } }
    end
    @a.apply_effect(s, :oil_sheen, duration: temp) if temp
    s
  end

  def qty(i) = Gear::ItemData.qty(i)
  def shards(c) = c.items.select { |i| i.proto_id == "forgehall:essence_shard" }

  def test_cosmetic_state_keeps_stacks_apart
    fxboot
    a = hero
    crimson = shard(room, %w[crimson])
    azure = shard(room, %w[azure])
    [crimson, azure].each { |s| s.move_to(a); @g.merge_stack(a, s) }
    assert_equal 2, shards(a).size, "different customization never merges"
    assert_equal [%w[crimson], %w[azure]], shards(a).map { |s| @a.item_fx(s).dig("custom", "starlight", "colors") }
    twin = shard(room, %w[crimson])
    twin.move_to(a)
    @g.merge_stack(a, twin)
    assert_equal 2, shards(a).size, "identical customization does"
    assert_equal 2, qty(crimson)
    p1 = shard(a)
    p2 = shard(room)
    p2.move_to(a)
    @g.merge_stack(a, p2)
    assert_equal 2, qty(p1), "plain items stack as before"
    t1 = shard(a, temp: 30)
    t2 = shard(room, temp: 30)
    t2.move_to(a)
    @g.merge_stack(a, t2)
    refute_equal t1, t2
    assert t2.world, "items with temporary effects never merge"
  end

  def test_split_copies_and_customizing_takes_one_unit
    fxboot
    a = hero
    stack = shard(a, %w[crimson])
    @g.change_item(stack) { |g| g["n"] = 3 }
    part = @g.split_stack(stack, 1)
    assert_equal @a.item_fx(stack), @a.item_fx(part)
    refute_same stack["appearance"], part["appearance"], "the copy's state is its own"
    plain_stack = shard(a)
    @g.change_item(plain_stack) { |g| g["n"] = 4 }
    @a.unlock_effect(a, :starlight)
    @a.select_effect(a, plain_stack, :starlight)
    with = shards(a).select { |s| @a.item_effects(s).any? { |x| x.id == "starlight" } && @a.item_fx(s).dig("custom").nil? }
    assert_equal [1], with.map { |s| qty(s) }, "one unlock decorates one item, not the stack"
    assert_equal 3, qty(plain_stack)
  end

  def test_customizing_a_stack_rolls_back_whole
    fxboot
    a = hero
    blade_stack = shard(a, %w[crimson])
    @g.change_item(blade_stack) { |g| g["n"] = 3 }
    before = shards(a).size
    assert_raises(RuntimeError) do
      @eco.atomic do
        @a.customize_effect(a, blade_stack, :starlight, colors: %w[silver violet])
        assert_equal before + 1, shards(a).size, "one unit split off to be customized"
        raise "undo"
      end
    end
    assert_equal before, shards(a).size, "rolled back: no extra item"
    assert_equal 3, qty(blade_stack)
    assert_equal %w[crimson], @a.item_fx(blade_stack).dig("custom", "starlight", "colors")
  end

  def test_cosmetic_state_survives_a_restart_and_giving
    fxboot
    a = hero
    b = hero("Bram")
    s = shard(a, %w[crimson])
    @g.change_item(s) { |g| g["n"] = 2 }
    other = shard(b, %w[azure])
    act(a, "give 1 shard to bram")
    assert_equal [%w[azure], %w[crimson]], shards(b).map { |x| @a.item_fx(x).dig("custom", "starlight", "colors") }.sort, "kept apart in her hands"
    assert_equal 1, qty(other)
    npc = @world.spawn("armory:bandit", into: room)
    shards(b).each { |x| x.move_to(npc) }
    id = npc.id
    restart
    back = @world.find(id).items.select { |i| i.proto_id == "forgehall:essence_shard" }
    assert_equal [%w[azure], %w[crimson]], back.map { |x| @a.item_fx(x).dig("custom", "starlight", "colors") }.sort
  end

  # -- 5. temporary effects, timers -------------------------------------------------------------------

  def test_three_expiries_survive_a_restart_each_once
    fxboot
    npc = @world.spawn("armory:bandit", into: room)
    blade = @world.spawn("effects:runed_blade", into: npc)
    @a.apply_effect(blade, :oil_sheen, duration: 10)
    @a.apply_effect(blade, :starlight, duration: 20)
    @a.apply_wearer_effect(npc, :potion_glow, duration: 30)
    assert_equal 2, timers.size, "one timer per entity, for its next end"
    id = npc.id
    restart
    npc = @world.find(id)
    blade = npc.items.find { |i| i.proto_id == "effects:runed_blade" }
    assert_equal %w[oil_sheen starlight], (ids(@a.item_effects(blade)) & %w[oil_sheen starlight]).sort
    assert_includes ids(@a.wearer_effects(npc)), "potion_glow"
    assert_equal 2, timers.size, "restored"
    seen = watch(:equipment_effect_deactivated)
    advance(11)
    assert_equal %w[oil_sheen], fx_ids(seen, :equipment_effect_deactivated)
    advance(10)
    assert_equal %w[oil_sheen starlight], fx_ids(seen, :equipment_effect_deactivated)
    advance(10)
    assert_equal %w[oil_sheen starlight potion_glow], fx_ids(seen, :equipment_effect_deactivated), "each once, on time"
    advance(100)
    assert_equal 3, seen[:equipment_effect_deactivated].size
    assert_empty Array(@a.item_fx(blade)["temp"]), "expired records removed"
    assert_empty Array(npc.appearance_data.dig("fx", "temp"))
    assert_empty timers, "no timers left"
  end

  def test_timers_are_not_duplicated_outlived_or_left_by_failed_units
    fxboot
    a = hero
    blade = @world.spawn("effects:runed_blade", into: a)
    @a.apply_effect(blade, :oil_sheen, duration: 10)
    @a.apply_effect(blade, :oil_sheen, duration: 50) # (extended)
    @a.apply_effect(blade, :starlight, duration: 20)
    assert_equal 1, timers.size
    seen = watch(:equipment_effect_deactivated)
    advance(21)
    assert_equal %w[starlight], fx_ids(seen, :equipment_effect_deactivated), "the oil was extended"
    @a.remove_effect(blade, :oil_sheen)
    assert_empty timers, "removed: its timer goes too"
    assert_raises(RuntimeError) do
      @eco.atomic do
        @a.apply_effect(blade, :oil_sheen, duration: 5)
        raise "undo"
      end
    end
    assert_empty timers, "a failed unit leaves no timer"
    @a.apply_effect(blade, :oil_sheen, duration: 5)
    @world.destroy(blade)
    assert_empty timers, "a destroyed item's timer goes with it"
  end

  # -- randomized --------------------------------------------------------------------------------------

  # Transformations, transfers between people, the floor and a box, light
  # and darkness, stacks (customized, merged, split), temporary effects,
  # time passing and failed units, at random. After every step:
  #   cached effects equal rebuilt ones (items and wearers), with no duplicates;
  #   activations minus deactivations equal what each holder has in force;
  #   units of each cosmetic look are conserved through merges, splits and rollbacks;
  #   each item or wearer with temporary effects has exactly one live timer, and nothing else has one.
  def test_random_effects_transformations_stacks_and_timers
    fxboot
    a = hero
    b = hero("Bram")
    box = @world.spawn("armory:backpack", into: room)
    rng = Random.new((ENV["FX_SEED"] || 11).to_i)
    steps = (ENV["FX_STEPS"] || 250).to_i
    blades = [@world.spawn("effects:runed_blade", into: a), @world.spawn("armory:steel_sword", into: b), @world.spawn("armory:silver_ring", into: room)]
    looks = [nil, %w[crimson], %w[azure]]
    units = Hash.new(0) # cosmetic look (without temporary entries) => units
    sig = ->(i) { l = i["appearance"]; l.is_a?(Hash) ? Gear.deep_copy(l).tap { |h| h["fx"]&.delete("temp"); h.delete("fx") if h["fx"] && h["fx"].empty? } : nil }
    sig_key = ->(i) { (x = sig.(i)) && !x.empty? ? x.hash : nil }
    all_shards = -> { found = []; @world.each_entity { |e| found << e if e.is_a?(Item) && e.proto_id == "forgehall:essence_shard" }; found }
    [a, b].each { |h| @a.fx_check(h) }
    net = Hash.new(0)
    @engine.events.subscribe(:equipment_effect_activated, owner: :t) { |e| net[[e[:holder].id, e[:item_id], e[:effect]]] += 1 }
    @engine.events.subscribe(:equipment_effect_deactivated, owner: :t) { |e| net[[e[:holder].id, e[:item_id], e[:effect]]] -= 1 }
    base = {}
    [a, b].each { |h| @a.fx_snapshot(h)[0].each { |k, v| base[[h.id, k.start_with?("i:") ? k.split(":")[1] : nil, v]] = 1 } }
    places = [a, b, room, box]
    steps.times do |step|
      op = rng.rand(13)
      thing = (blades + all_shards.()).select(&:world).sample(random: rng)
      begin
        case op
        when 0 then @a.transform([a, b].sample(random: rng), %i[werewolf mutation polymorph_toad].sample(random: rng), duration: [nil, 5, 20].sample(random: rng))
        when 1 then @a.untransform([a, b].sample(random: rng), %w[werewolf mutation polymorph_toad].sample(random: rng))
        when 2 then thing&.move_to(places.sample(random: rng)) unless thing && Gear::ItemData.worn?(thing)
        when 3 then rng.rand(2).zero? ? room.set_flag("dark") : room.clear_flag("dark")
                    @a.instance_variable_set(:@light_memo, {})
                    @a.fx_env_changed
        when 4
          dest = [a, b].sample(random: rng)
          s = @world.spawn("forgehall:essence_shard", into: room) # (made, then handed over: spawning into a holder joins a stack at once)
          if (c = looks.sample(random: rng))
            @a.apply_effect(s, :starlight)
            @a.change_item_fx(s) { |fx| fx["custom"] = { "starlight" => { "colors" => c } } }
          end
          @g.change_item(s) { |g| g["n"] = 1 + rng.rand(3) }
          units[sig_key.(s)] += Gear::ItemData.qty(s)
          s.move_to(dest)
          @g.merge_stack(dest, s)
        when 5
          s = all_shards.().select { |x| Gear::ItemData.qty(x) > 1 }.sample(random: rng)
          @g.split_stack(s, 1) if s
        when 6
          s = all_shards.().select { |x| Gear.holder?(x.location) }.sample(random: rng)
          @g.merge_stack(s.location, s) if s
        when 7 then @a.apply_effect(thing, %i[oil_sheen starlight].sample(random: rng), duration: 1 + rng.rand(15)) if thing
        when 8 then @a.remove_effect(thing, %i[oil_sheen starlight old_runes].sample(random: rng)) if thing
        when 9 then advance(rng.rand(6))
        when 10
          @eco.atomic do
            @a.apply_effect(thing, :oil_sheen, duration: 5) if thing
            @a.transform(a, :werewolf)
            raise "undo"
          end
        when 11
          h = [a, b].sample(random: rng)
          s = all_shards.().select { |x| x.location.equal?(h) && @a.item_effects(x).any? { |e| e.id == "starlight" } }.sample(random: rng)
          if s
            @eco.atomic do
              @a.customize_effect(h, s, :starlight, colors: [%w[violet], %w[gold]].sample(random: rng))
              raise "undo" if rng.rand(2).zero?
            end
            # (a customization that stood moved one unit to a new look)
          end
        when 12
          i = blades.select { |x| x.world && Gear.holder?(x.location) }.sample(random: rng)
          Gear::ItemData.worn?(i) ? @g.unequip(i.location, i) : @g.equip(i.location, i, force: true) if i
        end
      rescue ValidationError, RuntimeError
        nil
      end
      [a, b].each { |h| @a.fx_check(h) }

      everything = blades.select(&:world) + all_shards.()
      everything.each do |it|
        list = @a.item_effects(it).map(&:id)
        assert_equal list.uniq, list, "step #{step}: no duplicates"
        it.instance_variable_set(:@fx_cache, nil)
        assert_equal list, @a.item_effects(it).map(&:id), "step #{step} (op #{op}): cached = rebuilt for #{it.name}"
      end
      [a, b].each do |h|
        w = @a.wearer_effects(h).map(&:key).sort
        h.instance_variable_set(:@fx_wearer, nil)
        assert_equal w, @a.wearer_effects(h).map(&:key).sort, "step #{step} (op #{op}): wearer cached = rebuilt"
      end
      now = {}
      [a, b].each { |h| @a.fx_snapshot(h)[0].each { |k, v| now[[h.id, k.start_with?("i:") ? k.split(":")[1] : nil, v]] = 1 } }
      assert_equal now, base.merge(net) { |_, x, y| x + y }.reject { |_, n| n.zero? }, "step #{step} (op #{op}): events add up"
      counted = Hash.new(0)
      all_shards.().each { |x| counted[sig_key.(x)] += Gear::ItemData.qty(x) }
      if [7, 8, 11].include?(op)
        units = counted # (applying, removing or customizing changes a look, by design)
      else
        assert_equal units.reject { |_, n| n.zero? }, counted.reject { |_, n| n.zero? }, "step #{step} (op #{op}): units of each look conserved"
      end
      timed = []
      @world.each_entity { |e| timed << e if !@a.fx_temps(e).empty? }
      assert_equal timed.size, timers.size, "step #{step} (op #{op}): one timer per timed thing"
      timed.each { |e| assert e.instance_variable_get(:@fx_timer)&.last&.live?, "step #{step}: #{e.name} has its timer" }
    end
  end
end
