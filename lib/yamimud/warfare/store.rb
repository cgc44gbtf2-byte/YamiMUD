# frozen_string_literal: true

module YamiMUD
  module Warfare
    # What warfare remembers (mixed into Warfare::System).
    #
    # Files: warfare/factions/<id>.json (one faction: members, ranks,
    # applications, invitations, supplies, history), warfare/wars/<id>.json
    # (one war: sides, phase, score, contribution, rewards paid),
    # warfare/state.json (diplomacy, proposals, cooldowns, objectives,
    # NPC units, the sequence), warfare/history.json (finished wars) and
    # warfare/audit.json. Every change is queued into the world's next
    # snapshot (World#queue_write), so a capture is written in the same
    # transaction as the territory it took and the money it moved; after a
    # crash the world comes back to one consistent moment.
    module Store
      FACTION_DIR = "warfare/factions"
      WAR_DIR = "warfare/wars"
      STATE = "warfare/state.json"
      HISTORY = "warfare/history.json"
      AUDIT = "warfare/audit.json"

      def store = @engine.respond_to?(:store) ? @engine.store : nil
      def safe_file(id) = id.to_s.gsub(/[^a-zA-Z0-9_-]/, "_")

      def read_doc(path)
        pend = world&.pending_document(path)
        return nil if pend == :deleted
        return pend if pend

        store&.read_json(path)
      end

      def read_dir(dir)
        st = store or return []
        st.list(dir).filter_map do |rel|
          doc = read_doc(rel)
          doc.is_a?(Hash) && doc["id"].is_a?(String) ? doc : nil
        rescue StandardError => e
          Log.warn("warfare: skipping #{rel}: #{e.message}")
          nil
        end
      end

      def load_states!
        @factions = read_dir(FACTION_DIR).to_h { |f| [f["id"], f] }
        @wars = read_dir(WAR_DIR).to_h { |w| [w["id"], w] }
        s = read_doc(STATE)
        @state = s.is_a?(Hash) ? s : {}
        %w[diplomacy proposals cooldowns objectives units].each { |k| @state[k] = {} unless @state[k].is_a?(Hash) }
        @state["seq"] = @state["seq"].to_i
        h = read_doc(HISTORY)
        @history = h.is_a?(Hash) && h["wars"].is_a?(Array) ? h["wars"] : []
        a = read_doc(AUDIT)
        @audit = a.is_a?(Hash) && a["log"].is_a?(Array) ? a["log"] : []
        reindex_members!
        Log.info("warfare: #{@factions.size} factions, #{@wars.count { |_, w| live_war?(w) }} wars in progress") unless @factions.empty?
      rescue StandardError => e
        Log.warn("warfare: could not read warfare state: #{e.message}")
      end

      def faction_dirty!(f)
        id = f["id"]
        world&.queue_write("#{FACTION_DIR}/#{safe_file(id)}.json", -> { @factions[id] ? Gear.deep_copy(@factions[id]) : :delete })
      end

      def war_dirty!(w)
        id = w["id"]
        world&.queue_write("#{WAR_DIR}/#{safe_file(id)}.json", -> { Gear.deep_copy(@wars[id]) })
      end

      def state_dirty! = world&.queue_write(STATE, -> { Gear.deep_copy(@state) })

      def forget_faction!(id)
        @factions.delete(id)
        world&.queue_write("#{FACTION_DIR}/#{safe_file(id)}.json", :delete)
        reindex_members!
      end

      def next_id(prefix)
        @state["seq"] += 1
        state_dirty!
        "#{prefix}#{@state['seq']}"
      end

      # Character id -> faction ids (factions are few; members many).
      def reindex_members!
        @member_idx = Hash.new { |h, k| h[k] = [] }
        @factions.each_value { |f| (f["members"] || {}).each_key { |cid| @member_idx[cid] << f["id"] } }
      end

      def faction_history!(f, event, **info)
        entry = { "t" => now.round, "event" => event.to_s }.merge(clean(info))
        (f["history"] ||= []) << entry
        cap = policy("history_size").to_i
        f["history"] = f["history"].last(cap) if cap.positive? && f["history"].size > cap
        faction_dirty!(f)
        entry
      end

      def war_history!(w, event, **info)
        entry = { "t" => now.round, "event" => event.to_s }.merge(clean(info))
        (w["log"] ||= []) << entry
        w["log"] = w["log"].last(500) if w["log"].size > 500
        war_dirty!(w)
        entry
      end

      def audit!(event, by: nil, **info)
        entry = { "t" => now.round, "event" => event.to_s, "by" => actor_ref(by) }.merge(clean(info))
        @audit << entry
        cap = policy("audit_size").to_i
        @audit.shift(@audit.size - cap) if cap.positive? && @audit.size > cap
        Log.audit("WARFARE #{event} by #{entry['by']}#{info.empty? ? '' : " #{clean(info).to_a.first(3).map { |k, v| "#{k}=#{v}" }.join(' ')}"}")
        world&.queue_write(AUDIT, -> { { "format" => 1, "log" => @audit.dup } })
        entry
      end

      def audit_log(n = 100, faction: nil, war: nil)
        list = @audit
        list = list.select { |e| e["faction"] == faction.to_s || e["other"] == faction.to_s } if faction
        list = list.select { |e| e["war"] == war.to_s } if war
        list.last(n.to_i.clamp(1, 5000)).reverse
      end

      def archive_war!(w)
        @history << war_summary(w)
        @history = @history.last(1000)
        world&.queue_write(HISTORY, -> { { "format" => 1, "wars" => @history.dup } })
      end

      def clean(info)
        info.transform_keys(&:to_s).compact.transform_values { |v| v.is_a?(Symbol) ? v.to_s : v }
      end

      def actor_ref(by)
        case by
        when Character then "c:#{by.id}"
        when nil then "system"
        else by.to_s
        end
      end
    end
  end
end
