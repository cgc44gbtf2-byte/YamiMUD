# frozen_string_literal: true

module YamiMUD
  module Achievements
    # The achievements system (engine.achievements). One responsibility
    # per module:
    #
    #   Store        persistence, subjects, units (all-or-nothing changes), audit
    #   Tracking     records kept from the engine's events
    #   Progress     achievements: criteria, earning, review, revocation
    #   Settlement   rewards owed and delivered, part by part, with retries
    #   Titles       titles held, worn, given, passed on, taken back
    #   Boards       leaderboards (cached, paginated) and seasons
    #   Hall         the hall of fame and legacies
    #   Integration  events heard, GMCP
    #   Views        what players, GMCP and the Studio see
    #
    # Dormant without definitions (no pack or record declares any) or with
    # achievements.enabled false: no command works, nothing is heard or
    # saved, and every other system behaves exactly as without it.
    class System
      include Store
      include Tracking
      include Progress
      include Settlement
      include Titles
      include Boards
      include Hall
      include Integration
      include Views

      attr_reader :defs, :engine
      attr_writer :clock

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @enabled = false
        @started = false
        @subjects = {}
        @boards = {}
        @rank = {}
        @state = fresh_state
        @audit = []
        @progress_seen = {}
        @stats = Hash.new(0)
        @command_names = {}
      end

      def world = @engine.world
      def api = @engine.api
      def config(key, default = nil) = @engine.config["achievements.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def active? = @enabled && @running == true
      def policy(key) = @defs.policy[key.to_s]
      def now = @clock ? @clock.call : Time.now.to_f

      def active!
        raise ValidationError, "Nothing is kept on record in this world." unless active?
      end

      def guarded(what)
        yield
      rescue StandardError, ScriptError => e
        Log.exception(e, what)
        nil
      end

      def tell(c, text)
        Presentation::Categories.about("quest") { c.send_text(text) } if c.respond_to?(:send_text)
      end

      # The names the commands go by (config: achievements.commands).
      def command_names=(names)
        @command_names = names
      end

      def command_name(k)
        @command_names[k.to_s] || YamiMUD.best_effort("achievements: command name") { (@engine.config["achievements"] || {}).dig("commands", k.to_s) }&.to_s || k.to_s
      end

      def role_of(c)
        return nil unless c.is_a?(Character)

        (c.respond_to?(:session) && c.session.respond_to?(:account) && c.session.account&.role) ||
          (c.respond_to?(:session) && c.session.respond_to?(:role) && c.session&.role) ||
          YamiMUD.best_effort("achievements: role") { @engine.accounts.find(c.account_name)&.role } || "player"
      end

      def staff?(c) = c.is_a?(Character) && Permissions.rank(role_of(c).to_s) >= Permissions.rank(policy("staff_role").to_s)

      # (a String names the Studio or a script, which has checked for itself)
      def staff!(c)
        raise ValidationError, "That is for staff." unless c.is_a?(String) || staff?(c)
      end

      # Staff and test characters: on no leaderboard, first to nothing.
      def excluded?(c)
        Array(policy("exclude_roles")).include?(role_of(c).to_s) || Array(policy("exclude_flags")).any? { |f| c.flag?(f) }
      end

      # -- definitions -----------------------------------------------------------------------------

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
        @defs.problems.each { |p| Log.warn("achievements: #{p}") }
        if @enabled && !was
          Log.info("achievements: #{@defs.ids(:achievement).size} achievements, #{@defs.ids(:title).size} titles, " \
                   "#{@defs.ids(:record).size} records, #{@defs.ids(:leaderboard).size} leaderboards")
        end
        @rank = {}
        if @started
          @enabled ? start : stop
        end
        @defs
      end

      def definitions_changed! = rebuild!

      # -- running ---------------------------------------------------------------------------------

      def start
        stop if @running
        @started = true
        return unless @enabled

        unless @loaded
          load_states!
          @loaded = true
          index_members!
          migrate_ranked!
          index_settled!
          migrate_seasons!
        end
        index_owed!
        index_expiries!
        @running = true
        subscribe!
        @engine.scheduler.every(policy("tick").to_f, owner: :achievements, name: "achievements.tick") { guarded("achievements tick") { tick! } }
        # (boards whose definition is gone are forgotten; the rest are kept)
        (@boards.keys - @defs.ids(:leaderboard)).each do |id|
          b = @boards.delete(id)
          board_dirty!(b)
        end
      end

      def stop
        @running = false
        @engine.scheduler.cancel_owner(:achievements)
        unsubscribe!
      end

      # What moves with time: seasons that begin and end, periods that
      # roll over, a few characters looked at again, titles that run out.
      def tick!
        return unless active?

        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        guarded("achievement seasons") { seasons_tick! }
        guarded("titles running out") { titles_expiry_tick! }
        guarded("rewards owed") { owed_tick! }
        guarded("leaderboards") { boards_tick! }
        @last_tick_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000).round(3)
      end

      # -- staff -----------------------------------------------------------------------------------

      # Sets or adds to a record by hand (audited). The boards and the
      # achievements that hang on it follow.
      def admin_record!(by, who, rid, value, add: false)
        staff!(by)
        rdef = @defs.record(rid) or raise ValidationError, "There is no record #{rid}."
        c = who.is_a?(Character) ? who : nil
        doc = c ? doc_for(c) : who
        raise ValidationError, "There is nobody by that name." unless doc.is_a?(Hash)
        raise ValidationError, "A record is a number." unless value.is_a?(Numeric) && value.to_f.finite?

        cell = (doc["rec"][rdef.id] ||= {})
        was = cell["l"] || 0
        cell["l"] = add ? was + value : value
        delta = cell["l"] - was
        { "w" => week_key, "m" => month_key, "s" => season_key }.each do |k, key|
          next unless key

          pair = cell[k]
          cell[k] = [key, [(pair && pair[0] == key ? pair[1] : 0) + delta, 0].max]
        end
        subject_dirty!(doc)
        audit!(:record_set, by: by, subject: doc["id"], record: rdef.id, value: cell["l"], was: was)
        record_moved(rdef, [doc], c)
        cell["l"]
      end

      # Staff: validation of what is in force (definitions against the world).
      def validate
        out = @defs.problems.map { |p| { "level" => "error", "text" => p } }
        @defs.all(:achievement).each_value do |a|
          r = a["rewards"] || {}
          Array(r["items"]).each { |i| out << { "level" => "error", "text" => "achievement #{a.id}: reward item #{i['item']} doesn't exist" } unless world&.prototype(i["item"]) }
          (r["currency"] || {}).each_key do |cur|
            next if cur == "default"

            ok = YamiMUD.best_effort("achievements: currency") { eco.currency(cur) }
            out << { "level" => "error", "text" => "achievement #{a.id}: reward currency #{cur} doesn't exist" } unless ok
          end
          (r["stats"] || {}).each_key { |s| out << { "level" => "error", "text" => "achievement #{a.id}: reward stat #{s} doesn't exist" } unless stat_def(s) }
          Array(a["criteria"]).each do |cr|
            out << { "level" => "error", "text" => "achievement #{a.id}: statistic #{cr['stat']} doesn't exist" } if cr["stat"] && !stat_def(cr["stat"])
            out << { "level" => "warning", "text" => "achievement #{a.id}: a seasonal criterion with no season defined or running" } if cr["period"] == "season" && @defs.ids(:season).empty? && !@state["season"]
          end
          out << { "level" => "warning", "text" => "achievement #{a.id}: secret and announced to the world" } if a["secret"] && a["announce"] == "world"
        end
        @defs.all(:title).each_value do |t|
          Array(t["effects"]).each { |m| out << { "level" => "error", "text" => "title #{t.id}: effect on #{m['stat']}, which doesn't exist" } unless stat_def(m["stat"]) }
          out << { "level" => "warning", "text" => "title #{t.id}: rarity #{t['rarity']} is not in the policy's rarities" } if t["rarity"] && !policy("rarities").key?(t["rarity"])
          used = @defs.all(:achievement).values.any? { |a| Array(a.dig("rewards", "titles")).include?(t.id) }
          out << { "level" => "info", "text" => "title #{t.id}: nothing gives it (staff or a script must)" } unless used || t["auto"] || t["staff"]
        end
        @defs.all(:leaderboard).each_value do |b|
          src = b["source"] || {}
          out << { "level" => "error", "text" => "leaderboard #{b.id}: statistic #{src['stat']} doesn't exist" } if src["stat"] && !stat_def(src["stat"])
          out << { "level" => "warning", "text" => "leaderboard #{b.id}: a season's board with no season defined" } if b["period"] == "season" && @defs.ids(:season).empty? && !@state["season"]
        end
        @defs.all(:record).each_value do |r|
          out << { "level" => "warning", "text" => "record_stat #{r.id}: nothing moves it (no source or track; only scripts and staff)" } unless r["source"] || r["track"]
        end
        @state["pending"].each { |p| out << { "level" => "info", "text" => "#{p['name']}: #{p['achievement']} awaits review (#{p['id']})" } }
        owed_subjects.each do |d|
          failed = open_owed(d).count { |r| r["state"] == "failed" }
          next if failed.zero?

          out << { "level" => "error", "text" => "#{d['name']}: #{failed} reward part#{failed == 1 ? '' : 's'} failed (achadmin retry #{d['name'].to_s.downcase})" }
        end
        out
      end

      def stat_def(id) = YamiMUD.best_effort("achievements: stat") { @engine.rpg.defs.stat(id) }
    end
  end
end
