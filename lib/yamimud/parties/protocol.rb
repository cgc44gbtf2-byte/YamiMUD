# frozen_string_literal: true

module YamiMUD
  module Parties
    # What members see of each other, and Party.* GMCP (mixed into
    # Parties::System).
    #
    #   Party.Info     the party: id, name, leader, visibility, size, methods, marks, ready check
    #   Party.Members  each member as the viewer may see them
    #   Party.Invites  invitations waiting for the viewer
    #
    # A member's row holds what the party policy and the member allow:
    # location only as show_location says (and never past an instance's
    # edge, nor when the member has hidden it), resources the policy
    # lists, fighting or not, level, equipment ranks (when the game has
    # them), active companion and mount, combat states, ready-check answer.
    # Changes mark the party; one flush per protocol_interval sends each
    # member only the packages whose content changed.
    module Protocol
      PACKAGES = %w[Info Members Invites].freeze

      # -- member rows ---------------------------------------------------------------------------

      def member_row(viewer, p, m)
        row = { "id" => m.id, "name" => m.name, "position" => m.pos, "role" => m.role && @defs.role(m.role)&.name,
                "role_id" => m.role, "online" => m.online, "ready" => m.ready, "following" => m.follow && p.member(m.follow)&.name }.compact
        c = present_char(m)
        unless c && m.online
          row["away"] = m.since && (now - m.since).round
          return row
        end
        same_instance = instance_of(viewer.room) == instance_of(c.room)
        row["here"] = same_instance && viewer.room.equal?(c.room)
        row["location"] = location_for(viewer, c, m, same_instance)
        row["resources"] = resources_row(c)
        row["fighting"] = combat_engaged?(c) ? true : false
        lv = level_of(c)
        row["level"] = lv.round(2) if lv
        row["ranks"] = ranks_row(c) if policy("show_ranks")
        comp = companions_row(c)
        row["companions"] = comp unless comp.empty?
        mount = YamiMUD.best_effort("parties: mount") { (vs = @engine.vehicles).enabled? ? vs.vehicle_of(c)&.name : nil }
        row["mount"] = mount if mount
        st = states_row(c)
        row["states"] = st unless st.empty?
        row.compact
      end

      def location_for(viewer, c, m, same_instance)
        return nil if policy("show_location") == "never"
        return nil if m.privacy["location"] == false && !viewer.id.eql?(m.id)
        return "elsewhere" unless same_instance
        return nil if policy("show_location") == "area" && !viewer.room&.area.equal?(c.room&.area)

        location_words(viewer, c.room)
      end

      def resources_row(c)
        rpg = @engine.rpg
        return [] unless rpg.enabled? && rpg.resources?

        want = Array(policy("resources")).map(&:to_s)
        (rpg.resource_sheet(c) || []).filter_map do |r|
          next unless want.empty? || want.include?(r["id"])

          max = r["max"].to_f
          { "id" => r["id"], "name" => r["name"], "abbrev" => r["abbrev"], "value" => r["value"].to_f.round(1), "max" => max.round(1),
            "pct" => max.positive? ? (100.0 * r["value"].to_f / max).round : 0 }
        end
      end

      def ranks_row(c)
        g = @engine.gear
        return nil unless g.enabled? && g.ranks_on?

        g.ranks(c).filter_map { |tid, i| (t = g.defs.rank(tid)) && i["rank"] ? [t.name, g.rank_name(t, i["rank"])] : nil }.to_h
      end

      def companions_row(c)
        cs = @engine.companions
        return [] unless cs.enabled?

        YamiMUD.best_effort("parties: companions") { cs.companions_of(c, "active").map(&:name) } || []
      end

      def states_row(c)
        cs = @engine.combat
        return [] unless cs.enabled? && c.respond_to?(:combat_data?)

        cs.states(c).keys.map { |id| cs.defs.state(id)&.name || id }
      end

      # -- GMCP -----------------------------------------------------------------------------------

      def start_protocol
        @protocol_dirty = {}
        @protocol_sent = {}
        @protocol_task = nil
      end

      def register_gmcp
        %w[Party.Info Party.Members Party.Invites].each { |n| @engine.register_gmcp_package(n, owner: :parties) { active? } }
      end

      def protocol_dirty(p)
        return unless @protocol_dirty

        online_chars(p).each { |c| @protocol_dirty[c.id] = c }
        arm_protocol
      end

      def protocol_dirty_char(c)
        return unless c && @protocol_dirty

        @protocol_dirty[c.id] = c
        arm_protocol
      end

      def arm_protocol
        @protocol_task ||= @engine.scheduler.after(policy("protocol_interval").to_f, owner: :parties, name: "parties.protocol") { flush_protocol }
      end

      def flush_protocol
        @protocol_task = nil
        list = @protocol_dirty.values
        @protocol_dirty.clear
        list.each { |c| send_protocol(c) if c.online? }
      end

      def send_protocol(c, force: false)
        s = c.respond_to?(:session) && c.session or return
        sent = (@protocol_sent[c.id] ||= {})
        payloads(c).each do |pkg, data|
          sig = data.hash
          next if !force && sent[pkg] == sig

          sent[pkg] = sig
          s.gmcp("Party.#{pkg}", data)
          @stats[:gmcp] += 1
        end
        @protocol_sent.shift while @protocol_sent.size > 5000
      end

      def protocol_force(c) = send_protocol(c, force: true)

      # Out of the party: an empty party for their client.
      def protocol_clear(c)
        @protocol_sent.delete(c.id)
        send_protocol(c, force: true) if c.respond_to?(:online?) && c.online?
      end

      def payloads(c)
        p = party_of(c)
        {
          "Info" => p ? info_payload(c, p) : { "in_party" => false },
          "Members" => { "members" => p ? p.members.values.map { |m| member_row(c, p, m) } : [] },
          "Invites" => { "invites" => invites_for(c).map { |ip, i| { "party" => ip.id, "name" => ip.display_name, "by" => i["by_name"], "expires" => (i["until"] - now).round } } }
        }
      end

      def info_payload(c, p)
        { "in_party" => true, "id" => p.id, "name" => p.display_name, "leader" => p.leader&.name, "visibility" => p.visibility,
          "size" => p.size, "occupied" => occupied(p), "max" => policy("max_size"), "loot" => loot_method(p), "rewards" => report_method(p),
          "master" => p.master && p.member(p.master)&.name, "recruiting" => p.recruiting && p.recruiting["note"],
          "marks" => marks_for(p, c), "check" => p.check && { "label" => p.check["label"], "kind" => p.check["kind"],
                                                              "expires" => (p.check["until"] - now).round, "answered" => p.check["answers"].keys.size },
          "you" => p.member(c.id)&.pos }.compact
      end
    end
  end
end
