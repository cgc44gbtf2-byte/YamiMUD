# frozen_string_literal: true

module YamiMUD
  module Achievements
    # What the system remembers (mixed into Achievements::System).
    #
    # Files: achievements/subjects/<key>.json (one character, account or
    # faction: records, achievements earned, titles, settings),
    # achievements/boards/<id>.json (one leaderboard's entries),
    # achievements/state.json (the season, the hall of fame, world-firsts,
    # exclusive titles' holders, achievements awaiting review) and
    # achievements/audit.json. Every change is queued into the world's
    # next snapshot (World#queue_write), so after a crash the records, the
    # rewards and the money they paid come back to one consistent moment.
    #
    # Changes that pay rewards or move titles run in a unit (#unit: the
    # economy's own atomic block): if anything in it fails, the documents
    # and the money are put back, and its events are dropped.
    module Store
      SUBJECT_DIR = "achievements/subjects"
      BOARD_DIR = "achievements/boards"
      STATE = "achievements/state.json"
      AUDIT = "achievements/audit.json"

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
          Log.warn("achievements: skipping #{rel}: #{e.message}")
          nil
        end
      end

      def fresh_state
        { "seq" => 0, "hall" => [], "firsts" => {}, "unique" => {}, "holders" => {}, "pending" => [], "season" => nil,
          "seasons" => [], "season_runs" => {} }
      end

      def load_states!
        @subjects = read_dir(SUBJECT_DIR).to_h { |s| [s["id"], s] }
        @boards = read_dir(BOARD_DIR).to_h { |b| [b["id"], b] }
        s = read_doc(STATE)
        @state = fresh_state.merge(s.is_a?(Hash) ? s : {})
        a = read_doc(AUDIT)
        @audit = a.is_a?(Hash) && a["log"].is_a?(Array) ? a["log"] : []
        @rank = {}
        @names = nil
        Log.info("achievements: #{@subjects.size} subjects, #{@boards.size} leaderboards") unless @subjects.empty?
      rescue StandardError => e
        Log.warn("achievements: could not read state: #{e.message}")
      end

      def subject_dirty!(doc)
        id = doc["id"]
        world&.queue_write("#{SUBJECT_DIR}/#{safe_file(id)}.json", -> { @subjects[id] ? Gear.deep_copy(@subjects[id]) : :delete })
      end

      def board_dirty!(b)
        id = b["id"]
        world&.queue_write("#{BOARD_DIR}/#{safe_file(id)}.json", -> { @boards[id] ? Gear.deep_copy(@boards[id]) : :delete })
      end

      def state_dirty! = world&.queue_write(STATE, -> { Gear.deep_copy(@state) })

      def next_id(prefix)
        @state["seq"] += 1
        state_dirty!
        "#{prefix}#{@state['seq']}"
      end

      # -- subjects --------------------------------------------------------------------------------

      def ckey(c) = "c:#{c.respond_to?(:id) ? c.id : c}"
      def akey(c) = "a:#{(c.respond_to?(:account_name) ? c.account_name : c).to_s.downcase}"
      def fkey(id) = "f:#{id}"

      def subject(key) = key && @subjects[key.to_s]
      def subjects = @subjects.values

      def subject!(key, name: nil)
        key = key.to_s
        doc = @subjects[key]
        unless doc
          doc = { "id" => key, "name" => name || key.split(":", 2).last, "rec" => {}, "ach" => {}, "titles" => {}, "since" => now.round }
          @subjects[key] = doc
          @names = nil
          eco.on_rollback { @subjects.delete(key) } if in_unit?
        end
        doc
      end

      # The character's own document, kept up to date with who they are.
      def doc_for(c)
        doc = subject!(ckey(c), name: c.name)
        acct = c.account_name.to_s.downcase
        x = excluded?(c)
        if doc["name"] != c.name || doc["account"] != acct || (doc["x"] == true) != x
          changed = (doc["x"] == true) != x
          doc["name"] = c.name
          doc["account"] = acct
          x ? doc["x"] = true : doc.delete("x")
          @names = nil
          ((@members ||= {})["a:#{acct}"] ||= {})[doc["id"]] = true
          subject_dirty!(doc)
          # (a role or a flag that changes who counts: the rankings follow at once)
          guarded("achievements: eligibility of #{c.name}") { eligibility_changed!(doc) } if changed
        end
        doc
      end

      def account_doc(c) = subject!(akey(c), name: c.account_name.to_s)

      # A subject by a name players type (a character's).
      def subject_named(word)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        @names ||= @subjects.each_value.select { |d| d["id"].start_with?("c:") }.to_h { |d| [d["name"].to_s.downcase, d["id"]] }
        subject(@names[w] || "c:#{w}")
      end

      # -- units -----------------------------------------------------------------------------------

      def eco = @engine.economy
      def in_unit? = YamiMUD.best_effort("achievements: unit") { eco.in_unit? } == true

      # One all-or-nothing change to the given documents, the state and the audit.
      def unit(*docs)
        docs = docs.flatten.compact.uniq
        eco.atomic do
          eco.on_rollback do
            docs.each { |d| subject_dirty!(d) }
            state_dirty!
            @rank = {}
          end
          docs.each { |d| eco.guard(d) { subject_dirty!(d) } }
          eco.guard(@state) { state_dirty! }
          copy = @audit.dup
          eco.on_rollback do
            @audit.replace(copy)
            world&.queue_write(AUDIT, -> { { "format" => 1, "log" => @audit.dup } })
          end
          yield
        end
      end

      # Events after the outermost unit commits.
      def publish(name, **payload)
        return @engine.events.publish(name, **payload) unless in_unit?

        eco.after_commit { @engine.events.publish(name, **payload) }
        nil
      end

      def after_commit(&blk) = in_unit? ? eco.after_commit(&blk) : blk.call

      # -- audit -----------------------------------------------------------------------------------

      def audit!(event, by: nil, **info)
        entry = { "t" => now.round, "event" => event.to_s, "by" => actor_ref(by) }.merge(clean(info))
        @audit << entry
        cap = policy("audit_size").to_i
        @audit.shift(@audit.size - cap) if cap.positive? && @audit.size > cap
        Log.audit("ACHIEVEMENTS #{event} by #{entry['by']}#{info.empty? ? '' : " #{clean(info).to_a.first(3).map { |k, v| "#{k}=#{v}" }.join(' ')}"}")
        world&.queue_write(AUDIT, -> { { "format" => 1, "log" => @audit.dup } })
        entry
      end

      def audit_log(n = 100, subject: nil)
        list = @audit
        list = list.select { |e| e["subject"] == subject.to_s } if subject
        list.last(n.to_i.clamp(1, 5000)).reverse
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
