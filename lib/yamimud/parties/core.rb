# frozen_string_literal: true

module YamiMUD
  module Parties
    # Lookups, permissions, messages, events, persistence and the one timer
    # that handles every deadline (mixed into Parties::System).
    #
    # Membership is an index (character id => party id): finding a
    # character's party is one hash lookup. Nothing polls: changes mark
    # what changed (protocol, saving) and one scheduled task wakes at the
    # earliest deadline (an invitation or ready check running out, a
    # leader's grace ending, an abandoned party expiring).
    module Core
      FILE = "parties/parties.json"
      FORMAT = 1

      # -- lookups -------------------------------------------------------------------------------

      def party(id) = @parties[id.to_s]
      def parties = @parties.values
      def party_of(char) = char && (pid = @by_char[char.respond_to?(:id) ? char.id : char.to_s]) && @parties[pid]
      def in_party?(char) = !party_of(char).nil?
      def member_of(char) = (p = party_of(char)) && p.member(char.id)

      # The online character behind a member (nil: offline).
      def char_of(member)
        c = world&.character(member.name)
        c if c && c.id == member.id && c.online?
      end

      # Present in the world (online or link-dead).
      def present_char(member)
        c = world&.character(member.name)
        c if c && c.id == member.id && c.world
      end

      def online_chars(party) = party.members.values.filter_map { |m| char_of(m) }
      def present_chars(party) = party.members.values.filter_map { |m| present_char(m) }

      # Same party (a companion counts as its owner's).
      def same_party?(a, b)
        a = owner_or_self(a)
        b = owner_or_self(b)
        return false unless a.is_a?(Character) && b.is_a?(Character)

        pa = @by_char[a.id]
        pa && pa == @by_char[b.id]
      end

      def owner_or_self(e)
        return e if e.is_a?(Character) || e.nil?

        cs = @engine.companions
        o = YamiMUD.best_effort("parties: owner") { cs.enabled? && cs.companion?(e) ? cs.owner_of(e) : nil }
        o.is_a?(Character) ? o : e
      end

      def find_member(party, word)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        list = party.members.values
        list.find { |m| m.name.downcase == w } || list.find { |m| m.name.downcase.start_with?(w) }
      end

      # -- permissions ---------------------------------------------------------------------------

      def needed(perm) = (policy("permissions") || {})[perm.to_s] || DEFAULT_PERMISSIONS[perm.to_s] || "leader"

      def allowed?(party, char, perm)
        m = party.member(char.id) or return false
        m.rank >= Parties.position_rank(needed(perm))
      end

      def require!(party, char, perm)
        return if allowed?(party, char, perm)

        raise ValidationError, "Only the party's #{needed(perm) == 'leader' ? 'leader' : 'leader and assistants'} can do that."
      end

      def require_party!(char)
        party_of(char) or raise ValidationError, "You aren't in a party."
      end

      # -- messages ------------------------------------------------------------------------------

      def tell(c, text) = c.respond_to?(:send_text) && c.send_text(text)

      # Every online member (but `except`); kept in the party's history.
      def notify(party, text, except: nil, kind: "notice", record: true)
        record(party, kind, nil, ANSI.strip(text)) if record
        online_chars(party).each { |c| tell(c, "{cyan}[Party]{x} #{text}") unless except && c.equal?(except) }
      end

      # to: the member ids who received it (chat and announcements: those
      # who could hear it); nil for notices every member is told.
      def record(party, kind, from, text, to: nil)
        size = policy("history_size").to_i
        return if size.zero?

        n = party.props["hseq"] = party.props["hseq"].to_i + 1
        party.history << { "n" => n, "t" => now.round(1), "kind" => kind, "from" => from, "text" => text.to_s[0, 500], "to" => to }.compact
        prune_history(party)
        dirty!(party, protocol: false)
      end

      def prune_history(party)
        size = policy("history_size").to_i
        keep = policy("history_seconds").to_f
        party.history.shift while party.history.size > size
        party.history.shift while keep.positive? && party.history.first && party.history.first["t"].to_f < now - keep
      end

      def publish(name, **data) = @engine.events.publish(name, data)

      # -- changes -------------------------------------------------------------------------------

      # Something about a party changed: its members' clients hear of it
      # (change-only, throttled) and it is saved (throttled).
      def dirty!(party, protocol: true)
        party.touch!
        @save_dirty = true
        @save_task ||= @engine.scheduler.after(2.0, owner: :parties, name: "parties.save") { save }
        protocol_dirty(party) if protocol
        schedule_deadlines
      end

      def index!(party)
        party.ids.each { |id| @by_char[id] = party.id }
      end

      # -- persistence ---------------------------------------------------------------------------

      def load_parties!
        @parties = {}
        @by_char = {}
        @instances = {}
        mode = policy("persistence")
        return if mode == "none"

        doc = @engine.store.read_json(FILE)
        return unless doc.is_a?(Hash) && doc["format"] == FORMAT

        # A temporary party survives a hot reboot, never a cold start.
        return if mode == "temporary" && !(@engine.respond_to?(:resuming_copyover?) && @engine.resuming_copyover?)

        Array(doc["parties"]).each do |h|
          p = Party.from_h(h)
          next if p.members.empty?

          # Nobody in two parties: the first one read keeps them.
          p.members.delete_if { |id, _| @by_char.key?(id) }
          next if p.members.empty?

          repair_leadership(p)
          @parties[p.id] = p
          index!(p)
        rescue StandardError => e
          Log.warn("parties: skipping a saved party: #{e.message}")
        end
        (doc["instances"] || {}).each do |key, h|
          next unless h.is_a?(Hash) && @parties.key?(h["party"].to_s)

          @instances[key.to_s] = h
        end
        @parties.each_value { |p| p.instances.select! { |k| @instances.key?(k) } }
        restore_rolls(doc)
        Log.info("parties: #{@parties.size} restored") unless @parties.empty?
      rescue StandardError => e
        Log.warn("parties: could not read #{FILE}: #{e.message}")
      end

      # Pending loot rolls (1.0.0): kept when their party and their item are
      # still where they were; otherwise the item's reservation is released
      # (it is free to those who earned it, then to anyone).
      def restore_rolls(doc)
        @roll_seq = doc["roll_seq"].to_i
        (doc["rolls"] || {}).each do |id, r|
          next unless r.is_a?(Hash) && r["item"] && r["eligible"].is_a?(Array)

          item = world&.find(r["item"])
          if @parties.key?(r["party"].to_s) && item && roll_item_in_place?(r, item)
            @rolls[id.to_s] = r.merge("id" => id.to_s, "answers" => (r["answers"].is_a?(Hash) ? r["answers"] : {}))
            @roll_seq = [@roll_seq, r["n"].to_i].max
          elsif item&.[](Loot::KEY).is_a?(Hash) && item[Loot::KEY]["roll"] == id.to_s
            item.delete_prop(Loot::KEY)
          end
        end
      end

      # Exactly one leader, a valid one; assistants within the limit.
      def repair_leadership(p)
        leaders = p.members.values.select(&:leader?)
        leaders.drop(1).each { |m| m.pos = "member" }
        if leaders.empty? && (first = p.members.values.max_by { |m| [m.rank, -m.joined] })
          first.pos = "leader"
        end
        max = policy("max_assistants").to_i
        p.assistants.drop(max).each { |m| m.pos = "member" }
        p.members.each_value { |m| m.role = nil if m.role && !@defs.role(m.role) }
      end

      def save(force: false)
        @save_task = nil
        return unless @save_dirty || force

        @save_dirty = false
        return if policy("persistence") == "none" || !@engine.respond_to?(:store)

        doc = { "format" => FORMAT, "saved" => now.round(1), "parties" => @parties.values.map(&:to_h),
                "instances" => @instances.empty? ? nil : @instances, "rolls" => @rolls.empty? ? nil : @rolls,
                "roll_seq" => @roll_seq.positive? ? @roll_seq : nil }.compact
        if force
          @engine.store.transaction { |tx| tx.write_json(FILE, doc) }
        else
          @engine.store.transaction_async(label: "parties") { |tx| tx.write_json(FILE, doc) }
        end
      rescue StandardError => e
        Log.warn("parties: save failed: #{e.message}")
      end

      # -- deadlines -----------------------------------------------------------------------------

      # One task, set for the earliest deadline of all.
      def schedule_deadlines
        return unless @running

        at = next_deadline
        if at.nil?
          @deadline_task&.cancel!
          @deadline_task = @deadline_at = nil
          return
        end
        return if @deadline_task&.live? && @deadline_at && @deadline_at <= at

        @deadline_task&.cancel!
        @deadline_at = at
        delay = [at - now, 0.05].max
        # A deadline that is still due right after its run means nothing
        # could act on it: never spin on it (a second at most).
        delay = [delay, 1.0].max if @deadline_spins.to_i > 2
        @deadline_task = @engine.scheduler.after(delay, owner: :parties, name: "parties.deadlines") do
          @deadline_task = nil
          @deadline_at = nil
          run_deadlines
        end
      end

      def next_deadline
        list = []
        @invites.each_value { |by| by.each_value { |i| list << i["until"] } }
        lg = policy("leader_grace").to_f
        mg = policy("member_grace").to_f
        ex = policy("expire_seconds").to_f
        @parties.each_value do |p|
          anyone = !p.online.empty?
          p.members.each_value do |m|
            next if m.online || m.since.nil?

            # (a leader's grace matters only while someone online could
            # take over; with everyone away it waits for a login, which
            # resumes it: logged_in)
            list << m.since + lg if m.leader? && anyone
            list << m.since + mg if mg.positive?
          end
          list << p.last_online + ex if ex.positive? && p.online.empty?
          list << p.check["until"] if p.check
          p.marks.each_value { |mk| list << mk["until"] if mk["until"] }
        end
        @rolls.each_value { |r| list << r["until"] }
        list.compact.min
      end

      def run_deadlines
        t = now
        @stats[:deadline_runs] += 1
        expire_invites(t)
        @parties.values.each do |p|
          next unless @parties.key?(p.id)

          offline_deadlines(p, t)
          next unless @parties.key?(p.id)

          finish_ready_check(p) if p.check && p.check["until"] <= t
          expired = p.marks.select { |_, mk| mk["until"] && mk["until"] <= t }.keys
          unless expired.empty?
            expired.each { |k| p.marks.delete(k) }
            dirty!(p)
          end
        end
        @rolls.values.select { |r| r["until"] <= t }.each { |r| resolve_roll(r) }
        nxt = next_deadline
        @deadline_spins = nxt && nxt <= t ? @deadline_spins.to_i + 1 : 0
        if @deadline_spins.to_i > 2
          Log.warn("parties: a deadline stays due (#{@deadline_spins} runs); checking it once a second") if @deadline_spins == 3
          @stats[:deadline_spins] += 1
        end
        schedule_deadlines
      end
    end
  end
end
