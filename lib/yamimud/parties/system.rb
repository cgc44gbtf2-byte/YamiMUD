# frozen_string_literal: true

module YamiMUD
  module Parties
    # The party system (engine.parties). One responsibility per module:
    #
    #   Core         lookups, permissions, messages, events, persistence, deadlines
    #   Management   creating, inviting, joining, leaving, leaders, assistants, roles, succession
    #   Comms        party chat, announcements, history, ready checks, marks
    #   Movement     following, moving together, retreat, gathering, boarding
    #   Rewards      encounter contributions, sharing defeats, reward types, safeguards
    #   Loot         loot methods, reservations, rolls, the master looter
    #   Instances    interfaces for instances and dungeons
    #   Protocol     member rows, Party.* GMCP
    #
    # Dormant without definitions (no pack or record mentions parties) or
    # with parties.enabled false: no commands work, nothing is saved,
    # combat is unchanged. Removing the parties pack leaves a game exactly
    # as it was (docs/PARTIES.md).
    class System
      include Core
      include Management
      include Comms
      include Movement
      include Rewards
      include Loot
      include Instances
      include Protocol

      attr_reader :defs, :stats, :engine
      attr_writer :clock

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @enabled = false
        @started = false
        @stats = Hash.new(0)
        reset_state!
      end

      def reset_state!
        @parties = {}
        @by_char = {}
        @invites = {}
        @invite_log = {}
        @declines = {}
        @enc = {}
        @rolls = {}
        @roll_seq = 0
        @instances = {}
        @weighted = {}
        @fallen = {} # (1.0.40) character id => { "at", "foes" => [ids] }
        @granted = {}
      end

      def world = @engine.world
      def config(key, default = nil) = @engine.config["parties.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def active? = @enabled && @running
      def policy(key) = @defs.policy[key.to_s]
      def now = @clock ? @clock.call : Time.now.to_f

      def active!
        raise ValidationError, "There are no parties in this world." unless active?
      end

      # A party command as players type it ("party accept").
      def cmd(sub) = "#{config('command', 'party')} #{sub}"

      def guarded(what)
        yield
      rescue StandardError, ScriptError => e
        Log.exception(e, what)
        nil
      end

      # -- definitions ---------------------------------------------------------------------------

      def pack_loaded(pack, ops, hooks)
        @pack_ops[pack] = ops
        @pack_hooks[pack] = hooks
      end

      def pack_unloaded(pack)
        @pack_ops.delete(pack)
        @pack_hooks.delete(pack)
      end

      def flat_ops(pack_ops = @pack_ops)
        @engine.rpg.ordered_packs(pack_ops.keys).flat_map { |p| pack_ops[p].map { |op| [p, op] } }
      end

      def merged_hooks(pack_hooks = @pack_hooks)
        out = Registry::HOOK_KINDS.to_h { |k| [k, {}] }
        @engine.rpg.ordered_packs(pack_hooks.keys).each { |p| pack_hooks[p].each { |k, v| out[k]&.merge!(v) } }
        out
      end

      def live_records = world ? world.geography.records : {}

      def check_pack(name, ops, hooks)
        before = Registry.build(flat_ops(@pack_ops.except(name)), {}, hooks: merged_hooks(@pack_hooks.except(name))).problems
        after = Registry.build(flat_ops(@pack_ops.merge(name => ops)), {}, hooks: merged_hooks(@pack_hooks.merge(name => hooks))).problems
        after - before
      end

      def check_records(records)
        base = Registry.build(flat_ops, {}, hooks: merged_hooks).problems
        Registry.build(flat_ops, records, hooks: merged_hooks).problems - base
      end

      def rebuild!
        was = @enabled
        @defs = Registry.build(flat_ops, live_records, hooks: merged_hooks)
        @enabled = config("enabled", true) != false && policy("enabled") != false && !@defs.empty?
        @defs.problems.each { |p| Log.warn("parties: #{p}") }
        Log.info("parties: #{@defs.ids(:role).size} roles, #{@defs.ids(:reward).size} reward types") if @enabled && !was
        if @started
          @enabled ? start : stop
        end
        @defs
      end

      def definitions_changed! = rebuild!

      # Previews (Studio) against other definitions.
      def with_defs(defs)
        was = @defs
        @defs = defs
        yield
      ensure
        @defs = was
      end

      # -- running -------------------------------------------------------------------------------

      def start
        stop if @running
        @started = true
        return unless @enabled

        unless @loaded
          load_parties!
          @loaded = true
        end
        @running = true
        start_protocol
        subscribe!
        @link ||= CombatLink.new(self)
        @engine.combat.extend_with(@link)
        reconcile_online!
        schedule_deadlines
      end

      # Back to dormant: events, timers and the combat extension go; the
      # parties are saved as they are (so enabling again restores them).
      def stop
        save(force: true) if @running && @save_dirty
        @engine.events.unsubscribe_owner(:parties)
        @engine.scheduler.cancel_owner(:parties)
        @engine.combat.remove_extension(@link) if @link
        @deadline_task = @save_task = @protocol_task = nil
        @running = false
      end

      # After a restart or reload: who is actually online.
      def reconcile_online!
        @parties.each_value do |p|
          p.members.each_value do |m|
            c = present_char(m)
            on = c&.online? ? true : false
            next if m.online == on

            m.online = on
            m.since = on ? nil : (m.since || now)
          end
          p.last_online = now unless p.online.empty?
          repair_leadership(p)
        end
      end

      def subscribe!
        ev = @engine.events
        o = :parties
        %i[character_login character_restored character_reconnect].each { |n| ev.subscribe(n, owner: o) { |e| logged_in(e[:character]) } }
        ev.subscribe(:character_logout, owner: o) { |e| forget_shares(e[:character]) && logged_out(e[:character]) }
        ev.subscribe(:character_linkdead, owner: o) { |e| logged_out(e[:character], linkdead: true) }
        ev.subscribe(:saving_all, owner: o) { save(force: true) }
        ev.subscribe(:after_move, owner: o) do |e|
          a = e[:actor]
          if (p = party_of(a))
            protocol_dirty(p)
            moved(a, e[:from], e[:exit])
          end
        end
        ev.subscribe(:before_get, owner: o) do |e|
          why = loot_restriction(e[:actor], e[:item])
          e.cancel!(why) if why
        end
        ev.subscribe(:transferred, owner: o) { |e| taken(e) }
        ev.subscribe(:resource_changed, owner: o) do |e|
          track_resource(e)
          (p = party_of(e[:entity])) && protocol_dirty(p)
        end
        ev.subscribe(:combat_damage_applied, owner: o) { |e| track_damage(e) }
        ev.subscribe(:combat_damage_mitigated, owner: o) { |e| track_mitigation(e) }
        ev.subscribe(:combat_attack_intercepted, owner: o) { |e| track_intercept(e) }
        ev.subscribe(:combat_action_performed, owner: o) { |e| track_action(e) }
        ev.subscribe(:combat_participant_joined, owner: o) do |e|
          track_joined(e)
          member_combat_changed(e[:actor], true)
        end
        ev.subscribe(:combat_ended, owner: o) do |e|
          encounter_ended(e)
          (e[:engagement]&.members&.keys || []).each { |a| (p = party_of(owner_or_self(a))) && protocol_dirty(p) }
        end
        ev.subscribe(:combat_state_changed, owner: o) { |e| (p = party_of(owner_or_self(e[:entity]))) && protocol_dirty(p) }
        ev.subscribe(:combat_character_defeated, owner: o) { |e| track_fallen(e); member_defeated(e) } # rubocop:disable Style/Semicolon
        ev.subscribe(:combat_reward_distributed, owner: o) { |e| defeat_rewards(e) }
      end

      # Party combat notifications: a member starts fighting (once per
      # fight), a member falls.
      def member_combat_changed(actor, started)
        return unless actor.is_a?(Character) && (p = party_of(actor))

        protocol_dirty(p)
        return unless started

        eng = @engine.combat.engagement_of(actor)
        key = "#{actor.id}:#{eng&.id}"
        return if @notified_fights&.include?(key)

        (@notified_fights ||= []) << key
        @notified_fights.shift while @notified_fights.size > 500
        foes = YamiMUD.best_effort("parties: foes") { @engine.combat.opponents(actor).map { |f| f.respond_to?(:pn) ? f.pn : f.name } } || []
        online_chars(p).each do |c|
          next if c.equal?(actor) || hear_restriction(actor, c, :notice)

          tell(c, "{red}[Party] #{actor.name} is fighting#{" #{foes.first(3).join(', ')}" unless foes.empty?}.{x}")
        end
      end

      def member_defeated(e)
        ent = e[:entity]
        target_defeated(ent)
        return unless ent.is_a?(Character) && (p = party_of(ent))

        online_chars(p).each do |c|
          next if c.equal?(ent) || hear_restriction(ent, c, :notice)

          tell(c, "{red}[Party] #{ent.name} has fallen!{x}")
        end
        protocol_dirty(p)
      end

      # A marked target that is beaten is no longer the party's target.
      def target_defeated(ent)
        @parties.each_value do |p|
          mk = p.marks["target"] or next
          next unless mk["id"] == ent.id

          p.marks.delete("target")
          dirty!(p)
        end
      end

      # -- combat questions ----------------------------------------------------------------------

      def allies?(a, b) = active? && policy("allies") != false && !a.equal?(b) && same_party?(a, b)

      def attack_restriction(controller, tc, target)
        return nil unless active? && !policy("friendly_fire")

        a = owner_or_self(controller)
        b = owner_or_self(tc)
        return nil if a.equal?(b) || !same_party?(a, b)
        return nil if YamiMUD.best_effort("parties: consent") { @engine.combat.consented?(a, b) }

        "#{target.respond_to?(:pn) ? target.pn : target.name} is in your party."
      end

      # -- views for staff ------------------------------------------------------------------------

      def summary(p)
        { "id" => p.id, "name" => p.display_name, "leader" => p.leader&.name, "visibility" => p.visibility, "size" => p.size,
          "occupied" => occupied(p), "loot" => loot_method(p), "rewards" => report_method(p), "created" => p.created,
          "online" => p.online.size, "recruiting" => p.recruiting, "instances" => p.instances, "check" => p.check,
          "marks" => p.marks, "rolls" => rolls_for(p).map { |r| r.except("seed") },
          "members" => p.members.values.map(&:to_h).map { |h| h.merge("online" => p.member(h["id"]).online, "ready" => p.member(h["id"]).ready) } }
      end

      def stats_h
        @stats.merge("parties" => @parties.size, "members" => @by_char.size, "invites" => @invites.values.sum(&:size),
                     "rolls" => @rolls.size, "instances" => @instances.size, "encounters" => @enc.size)
      end
    end
  end
end
