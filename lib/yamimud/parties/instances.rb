# frozen_string_literal: true

module YamiMUD
  module Parties
    # Interfaces for instances and dungeons (mixed into Parties::System).
    # This is not a dungeon system: it is what one builds on, so parties
    # work the same way in every instance a game or a future engine
    # system creates (docs/PARTIES.md#instances).
    #
    # An instance is claimed by a party under a key the instance system
    # chooses. It keeps a roster: the members who may be in it. Joining
    # the party never adds anyone to a roster (a replacement is added on
    # purpose, by those the policy allows, and must meet the instance's
    # requirements); leaving the party removes them. Eligibility is always
    # checked now: on the roster, still in the party, still meeting the
    # requirements. Objectives, checkpoints and boss encounters are kept
    # with the claim; completion rewards are granted once.
    module Instances
      def instance(key) = @instances[key.to_s]
      def instances_of(party) = party.instances.filter_map { |k| @instances[k] }

      # Whether each member could enter (group entry eligibility): {member id => nil or why}.
      def entry_check(party, requirements = nil)
        party.members.values.to_h do |m|
          c = present_char(m)
          [m.id, c ? instance_requirement(c, party, requirements) : "not in the game"]
        end
      end

      def instance_requirement(c, party, requirements)
        if requirements.is_a?(Hash) && !requirements.empty?
          ok, why = Gear::Conditions.check(@engine, c, requirements)
          return why || "doesn't meet the requirements" unless ok
        end
        @defs.hooks[:requirements].each do |id, hook|
          v = guarded("party requirement #{id}") { hook.call(c, party, { action: :instance }, @engine.api) }
          return v if v.is_a?(String)
          return "not allowed (#{id})" if v == false
        end
        nil
      end

      # Claims an instance for a party. roster: the members to admit (all
      # who are eligible now, by default). by: who asked (their party
      # permission "ready" is needed: leaders and assistants).
      def instance_claim(party, key, requirements: nil, roster: nil, by: nil, data: {})
        active!
        k = key.to_s
        raise ValidationError, "instance key: up to 120 characters" if k.empty? || k.length > 120
        raise ValidationError, "That instance is already claimed." if @instances.key?(k)

        require!(party, by, "ready") if by
        checks = entry_check(party, requirements)
        ids = (roster || party.ids).map { |x| x.respond_to?(:id) ? x.id : x.to_s }
        ids = ids.select { |id| party.member?(id) && checks[id].nil? }
        raise ValidationError, "No one in the party can enter." if ids.empty?

        @instances[k] = { "key" => k, "party" => party.id, "roster" => ids, "requirements" => requirements, "created" => now.round(1),
                          "objectives" => {}, "checkpoints" => [], "encounters" => {}, "completed" => nil, "data" => Gear.deep_copy(data) }.compact
        party.instances << k
        publish(:party_instance_claimed, party: party, key: k, roster: ids, excluded: checks.compact)
        dirty!(party)
        @instances[k]
      end

      # Why `char` may not be in instance `key` now (nil: they may).
      def instance_eligible(char, key)
        i = @instances[key.to_s] or return "no such instance"
        p = @parties[i["party"]] or return "its party is gone"
        return "not in the instance's party" unless p.member?(char.id) && @by_char[char.id] == p.id
        return "not on the instance's roster" unless i["roster"].include?(char.id)

        instance_requirement(char, p, i["requirements"])
      end

      # A replacement (or a returning member) joins the roster: a party
      # member, chosen by those the policy allows, meeting the requirements.
      def instance_add(actor, key, char)
        i = @instances[key.to_s] or raise ValidationError, "No such instance."
        p = @parties[i["party"]] or raise ValidationError, "Its party is gone."
        who = (policy("instances") || {})["replacement"].to_s
        raise ValidationError, "This game doesn't allow replacements." if who == "never"

        need = who == "assistant" ? "assistant" : "leader"
        m = actor && p.member(actor.id)
        raise ValidationError, "Only the party's #{need == 'leader' ? 'leader' : 'leader and assistants'} can do that." unless m && m.rank >= Parties.position_rank(need)
        raise ValidationError, "#{char.name} isn't in the party." unless p.member?(char.id)
        raise ValidationError, "#{char.name} is already on the roster." if i["roster"].include?(char.id)

        why = instance_requirement(char, p, i["requirements"])
        raise ValidationError, "#{char.name} can't enter: #{why}." if why

        i["roster"] << char.id
        publish(:party_instance_roster_changed, party: p, key: i["key"], added: char.id, by: actor)
        dirty!(p)
        i
      end

      def instance_member_left(p, id)
        instances_of(p).each do |i|
          next unless i["roster"].delete(id)

          publish(:party_instance_roster_changed, party: p, key: i["key"], removed: id)
        end
      end

      def instance_dungeon_check(actor, key, label = nil)
        raise ValidationError, "No such instance." unless @instances.key?(key.to_s)

        ready_check(actor, label || "enter #{key}", kind: "instance", data: { "instance" => key.to_s })
      end

      # Shared objectives: progress any member's actions make for all.
      def instance_objective(key, objective, amount = 1, target: nil)
        i = @instances[key.to_s] or raise ValidationError, "No such instance."
        o = (i["objectives"][objective.to_s] ||= { "progress" => 0.0, "target" => target })
        o["target"] = target if target
        o["progress"] = (o["progress"].to_f + amount.to_f).clamp(0, 1e9)
        done = o["target"] && o["progress"] >= o["target"].to_f
        o["done"] = true if done
        p = @parties[i["party"]]
        publish(:party_instance_objective, party: p, key: i["key"], objective: objective.to_s, progress: o["progress"], done: done ? true : false)
        dirty!(p, protocol: false) if p
        o
      end

      def instance_checkpoint(key, id, room)
        i = @instances[key.to_s] or raise ValidationError, "No such instance."
        i["checkpoints"].reject! { |c| c["id"] == id.to_s }
        i["checkpoints"] << { "id" => id.to_s, "room" => room.respond_to?(:id) ? room.id : room.to_s, "at" => now.round(1) }
        p = @parties[i["party"]]
        publish(:party_instance_checkpoint, party: p, key: i["key"], checkpoint: id.to_s)
        dirty!(p, protocol: false) if p
        i["checkpoints"].last
      end

      # Reconnection and re-entry: [key, room] of the latest checkpoint of
      # an instance `char` may (still) be in, or nil.
      def instance_reentry(char)
        p = party_of(char) or return nil
        instances_of(p).reverse_each do |i|
          next if i["completed"] || instance_eligible(char, i["key"])

          cp = i["checkpoints"].last or next
          room = world&.room(cp["room"]) or next
          return [i["key"], room]
        end
        nil
      end

      # A boss (or any) encounter: who on the roster took part, from the
      # encounter's contributions. Kept with the claim.
      def instance_encounter(key, encounter_id, engagement)
        i = @instances[key.to_s] or raise ValidationError, "No such instance."
        e = engagement && @enc[engagement.id]
        took = (e ? e["c"] : {}).select { |id, s| i["roster"].include?(id) && (s["actions"].to_i.positive? || s["taken"].to_f.positive?) }
        i["encounters"][encounter_id.to_s] = { "at" => now.round(1), "members" => took.keys }
        p = @parties[i["party"]]
        publish(:party_instance_encounter, party: p, key: i["key"], encounter: encounter_id.to_s, members: took.keys)
        dirty!(p, protocol: false) if p
        took.keys
      end

      # Completion: the party's completion rewards (party_reward per:
      # completion) to the eligible roster, once.
      def instance_complete(key, shares: nil, rewards: nil)
        i = @instances[key.to_s] or raise ValidationError, "No such instance."
        return {} if i["completed"]

        p = @parties[i["party"]]
        i["completed"] = now.round(1)
        recipients = shares || i["roster"].filter_map do |id|
          c = p && (m = p.member(id)) && present_char(m)
          c && instance_eligible(c, key).nil? ? [c, 1.0] : nil
        end.to_h
        given = grant(:completion, recipients, key: "i:#{i['key']}:#{i['created']}", only: rewards)
        publish(:party_instance_completed, party: p, key: i["key"], recipients: recipients.keys.map(&:id), given: given)
        dirty!(p, protocol: false) if p
        given
      end

      def instance_release(key)
        i = @instances.delete(key.to_s) or return nil
        p = @parties[i["party"]]
        p&.instances&.delete(i["key"])
        publish(:party_instance_released, party: p, key: i["key"])
        dirty!(p, protocol: false) if p
        i
      end
    end
  end
end
