# frozen_string_literal: true

module YamiMUD
  module Gameplay
    # Quests from quest records.
    #
    # A quest is offered by NPCs made from its "giver" prototype (or, with
    # no giver, can be taken anywhere with `quest accept`). "requires" must
    # hold to accept it; "objectives" must all be met to complete it, at the
    # giver again. visit and talk objectives are recorded as they happen
    # while the quest is active; collect, deliver and flag are checked when
    # completing, and deliver items are handed over then. Rewards are paid
    # in one step. Non-repeatable quests can be completed once. (1.0.10) A
    # repeatable quest may have a "reset" (seconds): it can be taken again
    # only that long after it was last completed (recorded per character,
    # across restarts). Requirements may be negated ("!quest:x") for
    # branching questlines: taking one branch closes the other.
    #
    # Branches. Quests sharing a "branch" (a group id) are
    # mutually exclusive: one character takes only one of them. The choice
    # is recorded (quest_log["branches"][group]) on acceptance or, with
    # branch_lock "complete", on completion; an abandoned quest keeps an
    # acceptance-locked choice and frees a completion-locked one. Active
    # and completed quests both count, so two branches are never held at
    # once; "!quest:x" means x was neither taken nor completed. Completion
    # checks all of it again, so nothing pays for two branches. Characters
    # that already hold conflicting quests (from before 1.0.11) are
    # reconciled at login: the first choice stands, the others are
    # suspended (kept in quest_log["suspended"], never deleted), and no
    # reward already earned is taken back.
    #
    # Events: quest_accepted, quest_progress, quest_completed,
    # quest_abandoned (actor, quest id, record). before_quest_complete may
    # be cancelled by content packs to add their own conditions.
    class Quests
      MAX_ACTIVE = 25

      Status = Struct.new(:objective, :done, :have, keyword_init: true)

      def initialize(system)
        @system = system
        @engine = system.engine
        @world = system.engine.world
      end

      def get(key) = @system.index.get("quest", key)

      def active?(actor, quest) = actor.quest_log["active"].key?(quest.key)
      def completions(actor, quest) = actor.quest_log["completed"][quest.key].to_i

      def objectives(quest) = Array(quest["objectives"]).filter_map { |t| safe { Rules.objective(t) } }
      def requirements(quest) = Array(quest["requires"]).filter_map { |t| safe { Rules.requirement(t) } }

      # Quests the actor could accept from this giver NPC now.
      def offered_by(actor, npc)
        return [] unless npc.is_a?(Mobile) && npc.proto_id

        Array(@system.quests_by_giver[npc.proto_id]).select { |q| refusal(actor, q).nil? }
      end

      def active(actor) = actor.quest_log["active"].keys.filter_map { |k| get(k) }

      # -- branches (1.0.11) ---------------------------------------------------------------------

      def branch_of(quest) = quest["branch"].to_s.then { |b| b.empty? ? nil : b }
      def branch_lock(quest) = quest["branch_lock"].to_s == "complete" ? "complete" : "accept"
      def branch_quests(group) = Array(@system.quests_by_branch[group])
      def branch_choice(actor, group) = actor.quest_log.dig("branches", group)

      # The quest of the group this character has chosen, taken or
      # completed, other than `quest` (nil: the branch is open to them).
      def branch_conflict(actor, quest)
        group = branch_of(quest) or return nil
        chosen = branch_choice(actor, group)
        return get(chosen["quest"]) || chosen["quest"] if chosen && chosen["quest"] != quest.key

        branch_quests(group).find { |q| q.key != quest.key && (active?(actor, q) || completions(actor, q).positive?) }
      end

      def branch_refusal(actor, quest, verb)
        other = branch_conflict(actor, quest) or return nil
        name = other.respond_to?(:name) ? other.name : other.to_s
        "You can't #{verb} #{quest.name}: you chose #{name} instead (they are opposing paths)."
      end

      def choose_branch!(actor, quest, how)
        group = branch_of(quest) or return
        return if branch_choice(actor, group)

        (actor.quest_log["branches"] ||= {})[group] = { "quest" => quest.key, "at" => Time.now.utc.iso8601, "on" => how }
        @engine.events.publish(:quest_branch_chosen, actor: actor, quest: quest.key, branch: group, on: how)
      end

      # Characters holding quests of opposing branches (taken before 1.0.11
      # enforced it): the earliest choice stands (a completed branch first,
      # then the one accepted first); the other active quests are suspended,
      # not deleted. Completed quests and their rewards are never touched.
      # Returns what was suspended.
      def reconcile_branches!(actor)
        suspended = []
        @system.quests_by_branch.each do |group, quests|
          held = quests.select { |q| active?(actor, q) || completions(actor, q).positive? }
          chosen = branch_choice(actor, group)
          next if held.size <= 1 && (chosen.nil? || held.all? { |q| q.key == chosen["quest"] })

          keep = (chosen && quests.find { |q| q.key == chosen["quest"] }) ||
                 held.select { |q| completions(actor, q).positive? }.min_by { |q| actor.quest_log.dig("last", q.key).to_s } ||
                 held.min_by { |q| actor.quest_log.dig("active", q.key, "since").to_s }
          next unless keep

          unless chosen
            (actor.quest_log["branches"] ||= {})[group] = { "quest" => keep.key, "at" => Time.now.utc.iso8601, "on" => "reconciled" }
          end
          held.each do |q|
            next if q.key == keep.key || !active?(actor, q)

            (actor.quest_log["suspended"] ||= {})[q.key] = actor.quest_log["active"].delete(q.key).merge(
              "why" => "branch #{group}: #{keep.key} was chosen", "at" => Time.now.utc.iso8601
            )
            suspended << q
          end
        end
        return suspended if suspended.empty?

        actor.quests_changed!
        names = suspended.map(&:name).join(", ")
        actor.send_text("{yellow}#{names} #{suspended.size == 1 ? 'is' : 'are'} set aside: you had already chosen another path. " \
                        "Nothing you earned was taken away.{x}") if actor.respond_to?(:send_text)
        suspended.each { |q| @engine.events.publish(:quest_suspended, actor: actor, quest: q.key, record: q.data) }
        suspended
      end

      # Why the actor cannot accept a quest now (nil if they can).
      def refusal(actor, quest)
        return "You are already on #{quest.name}." if active?(actor, quest)
        return "You have already completed #{quest.name}." if completions(actor, quest).positive? && !quest["repeatable"]
        if (wait = reset_remaining(actor, quest)).positive?
          return "#{quest.name} can be taken again in #{wait > 59 * 60 ? "#{(wait / 3600.0).ceil} hour(s)" : "#{(wait / 60.0).ceil} minute(s)"}."
        end
        return "You already have #{MAX_ACTIVE} quests." if actor.quest_log["active"].size >= MAX_ACTIVE
        if (why = branch_refusal(actor, quest, "take"))
          return why
        end

        unmet = requirements(quest).reject { |r| met?(actor, r) }
        return nil if unmet.empty?

        "You are not ready for #{quest.name} (#{unmet.map { |r| describe_requirement(r, actor) }.join('; ')})."
      end

      # Seconds until a repeatable quest with a reset period can be taken again.
      def reset_remaining(actor, quest)
        period = quest["reset"].to_f
        return 0 unless quest["repeatable"] && period.positive?

        last = actor.quest_log.dig("last", quest.key) or return 0
        (Time.parse(last.to_s) + period - Time.now).ceil.clamp(0, period.ceil)
      rescue ArgumentError
        0
      end

      def met?(actor, req)
        if req.negated
          # "!quest:x": x neither taken (active) nor completed
          if req.kind == "quest" && (q = get(req.ref))
            return !(active?(actor, q) || completions(actor, q).positive?)
          end

          return !met?(actor, req.dup.tap { |r| r.negated = false })
        end

        case req.kind
        when "when" then @engine.conditions.met?(req.ref, actor: actor)
        when "quest"
          q = get(req.ref)
          q ? completions(actor, q).positive? : actor.quest_log["completed"][req.ref].to_i.positive?
        when "flag" then actor.flag?(req.ref)
        when "faction"
          s = actor.standing(req.ref)
          case req.op
          when ">=" then s >= req.value
          when "<=" then s <= req.value
          when ">" then s > req.value
          when "<" then s < req.value
          else s == req.value
          end
        end
      end

      def describe_requirement(req, actor = nil)
        if req.kind == "when"
          r = @engine.conditions.ask(req.ref, actor: actor)
          return r.quiet || r.need.to_s.empty? ? "something else comes first" : r.need
        end
        if req.negated
          inner = req.dup.tap { |r| r.negated = false }
          return case req.kind
                 when "quest" then "not after taking #{get(req.ref)&.name || req.ref}"
                 when "flag" then "not with #{req.ref.tr('_', ' ')}"
                 else "not #{describe_requirement(inner)}"
                 end
        end
        case req.kind
        when "quest" then "complete #{get(req.ref)&.name || req.ref} first"
        when "flag" then "needs #{req.ref.tr('_', ' ')}"
        when "faction" then "standing with #{@system.factions.get(req.ref)&.name || req.ref} #{req.op} #{req.value}"
        end
      end

      def accept(actor, quest, giver: nil)
        reason = refusal(actor, quest) and raise ValidationError, reason
        if quest["giver"] && giver&.proto_id != quest["giver"]
          raise ValidationError, "Only #{proto_name(quest['giver'])} can give you #{quest.name}."
        end

        actor.quest_log["active"][quest.key] = { "done" => [], "since" => Time.now.utc.iso8601 }
        choose_branch!(actor, quest, "accept") if branch_lock(quest) == "accept"
        actor.quests_changed!
        @engine.events.publish(:quest_accepted, actor: actor, quest: quest.key, record: quest.data)
        # Objectives already met on acceptance (standing in the room, ...).
        note(actor, "visit", actor.room.id) if actor.room
        quest
      end

      def abandon(actor, quest)
        actor.quest_log["active"].delete(quest.key) or raise ValidationError, "You are not on #{quest.name}."
        # an acceptance-locked branch stays chosen; a completion-locked one was never recorded
        actor.quests_changed!
        @engine.events.publish(:quest_abandoned, actor: actor, quest: quest.key, record: quest.data)
      end

      # Each objective with whether it is met.
      def status(actor, quest)
        log = actor.quest_log["active"][quest.key] || { "done" => [] }
        objectives(quest).map do |o|
          if o.counted?
            have = log.dig("counts", o.key).to_i
            Status.new(objective: o, done: have >= o.count, have: have)
          elsif o.event?
            Status.new(objective: o, done: log["done"].include?(o.key))
          elsif o.kind == "flag"
            Status.new(objective: o, done: actor.flag?(o.ref))
          else
            have = count_items(actor, o.ref)
            Status.new(objective: o, done: have >= o.count, have: have)
          end
        end
      end

      def describe(o, quest_status = nil)
        text = case o.kind
               when "visit" then "visit #{@world.room(o.ref)&.name || o.ref}"
               when "talk" then "talk to #{proto_name(o.ref)}"
               when "collect" then "carry #{o.count} x #{proto_name(o.ref)}"
               when "deliver" then "bring #{o.count} x #{proto_name(o.ref)}"
               when "flag" then o.ref.tr("_", " ")
               when "kill" then "defeat #{o.count} x #{proto_name(o.ref)}"
               end
        text += " (#{[quest_status.have, o.count].min}/#{o.count})" if quest_status&.have
        text
      end

      # A defeat counted for kill objectives (Combat rewards call this once
      # per defeat, for each eligible player). op (1.0.0): the defeat's
      # operation: whoever else credits the same kill of the same defeat
      # (a party's quest reward) is refused (RewardLedger), across restarts.
      def note_kill(actor, proto, op: nil)
        out = []
        RewardLedger.once(actor, op && "kill:#{op}:#{proto}") { out = count_kill(actor, proto) }
        out
      end

      def count_kill(actor, proto)
        progressed = []
        actor.quest_log["active"].each do |key, log|
          quest = get(key) or next
          objectives(quest).each do |o|
            next unless o.kind == "kill" && o.ref == proto

            counts = (log["counts"] ||= {})
            next if counts[o.key].to_i >= o.count

            counts[o.key] = counts[o.key].to_i + 1
            progressed << quest
            actor.send_text("{cyan}Quest #{quest.name}: #{describe(o)} (#{counts[o.key]}/#{o.count}).{x}")
            @engine.events.publish(:quest_progress, actor: actor, quest: key, objective: o.key, record: quest.data)
          end
        end
        actor.quests_changed! unless progressed.empty?
        progressed
      end

      # Records a visit/talk objective for every active quest that has it.
      # Returns the quests that progressed.
      def note(actor, kind, ref)
        progressed = []
        actor.quest_log["active"].each do |key, log|
          quest = get(key) or next
          objectives(quest).each do |o|
            next unless o.kind == kind && o.ref == ref && !log["done"].include?(o.key)

            log["done"] << o.key
            progressed << quest
            actor.send_text("{cyan}Quest #{quest.name}: #{describe(o)} - done.{x}")
            @engine.events.publish(:quest_progress, actor: actor, quest: key, objective: o.key, record: quest.data)
          end
        end
        actor.quests_changed! unless progressed.empty?
        progressed
      end

      # Completes a quest: checks, hands over deliveries and pays rewards in
      # one step. Returns a list of reward descriptions.
      def complete(actor, quest, giver: nil)
        raise ValidationError, "You are not on #{quest.name}." unless active?(actor, quest)
        if quest["giver"] && giver&.proto_id != quest["giver"]
          raise ValidationError, "Return to #{proto_name(quest['giver'])} to complete #{quest.name}."
        end

        # checked again at completion: an opposing branch, or a
        # requirement that no longer holds, pays nothing (holding both
        # branches from before 1.0.11, the first taken stands)
        reconcile_branches!(actor) if branch_of(quest)
        raise ValidationError, "#{quest.name} was set aside: you had already chosen another path." unless active?(actor, quest)
        if (why = branch_refusal(actor, quest, "complete"))
          raise ValidationError, why
        end
        broken = requirements(quest).select(&:negated).reject { |r| met?(actor, r) }
        unless broken.empty?
          raise ValidationError, "You can't complete #{quest.name} (#{broken.map { |r| describe_requirement(r, actor) }.join('; ')})."
        end

        missing = status(actor, quest).reject(&:done)
        raise ValidationError, "Still to do: #{missing.map { |s| describe(s.objective, s) }.join('; ')}." unless missing.empty?

        rewards = quest["rewards"] || {}
        Array(rewards["items"]).each { |ref| raise ValidationError, "#{quest.name} cannot be completed: reward #{ref} no longer exists." unless @world.prototype(ref) }
        ev = @engine.events.publish(:before_quest_complete, actor: actor, quest: quest.key, record: quest.data, giver: giver)
        raise ValidationError, (ev.cancel_reason || "You cannot complete #{quest.name} yet.") if ev.cancelled?

        objectives(quest).select { |o| o.kind == "deliver" }.each { |o| take_items(actor, o.ref, o.count, giver) }
        got = pay(actor, rewards, quest)
        actor.quest_log["active"].delete(quest.key)
        actor.quest_log["completed"][quest.key] = completions(actor, quest) + 1
        choose_branch!(actor, quest, "complete")
        (actor.quest_log["last"] ||= {})[quest.key] = Time.now.utc.iso8601 if quest["repeatable"]
        actor.quests_changed!
        @engine.events.publish(:quest_completed, actor: actor, quest: quest.key, record: quest.data, rewards: rewards)
        got
      end

      def proto_name(ref) = @world.prototype(ref)&.name || ref

      private

      def safe
        yield
      rescue ValidationError
        nil
      end

      # Stacks count by their quantity (ten ore in one stack are ten
      # ore; before, a stack counted as one and a quest asking for ten could
      # never be finished with stacked materials), and a delivery takes
      # exactly what is asked, splitting a stack if it holds more.
      def units(item) = stacks? ? Gear::ItemData.qty(item) : 1
      def stacks? = @engine.respond_to?(:gear) && @engine.gear&.enabled?

      def count_items(actor, proto) = actor.items.select { |i| i.proto_id == proto }.sum { |i| units(i) }

      def take_items(actor, proto, count, giver)
        left = count
        actor.items.select { |i| i.proto_id == proto }.each do |item|
          break if left <= 0

          n = units(item)
          if n > left
            part = @engine.gear.split_stack(item, left)
            giver ? @world.transfer(part, giver, actor: actor, reason: :quest) : @world.destroy(part)
            left = 0
          else
            giver ? @world.transfer(item, giver, actor: actor, reason: :quest) : @world.destroy(item)
            left -= n
          end
        end
      end

      def pay(actor, rewards, quest)
        got = []
        rewards.each do |k, v|
          case k
          when "items"
            Array(v).each do |ref|
              got << @world.spawn(ref, into: actor, spawned_by: "quest:#{quest.key}").name
            rescue ValidationError => e
              got << "(#{e.message})" # a world-unique reward someone already has
            end
          when "reputation"
            v.each do |f, n|
              @system.factions.adjust(actor, f, n, reason: :quest)
              got << "#{n.positive? ? '+' : ''}#{n} standing with #{@system.factions.get(f)&.name || f}"
            end
          when "flags"
            Array(v).each { |f| actor.set_flag(f) }
          else
            n = @engine.economy.issue(to: actor, cur: k, amount: v.to_i, source: "quest", meta: { "quest" => quest.key })
            got << @engine.economy.fmt(k, n)
          end
        end
        got
      end
    end
  end
end
