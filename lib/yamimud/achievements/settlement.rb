# frozen_string_literal: true

module YamiMUD
  module Achievements
    # Rewards, settled one part at a time (mixed into Achievements::System;
    # 1.0.0 hardening).
    #
    # Earning an achievement writes one settlement record for each part of
    # its rewards (a title, an amount of one currency, a stack of one
    # item, a standing, a statistic, a recipe, a companion, a flag, an
    # unlock, a look, a hook) into the document of the character it is
    # owed to: the character who earned it, even when the achievement is
    # the account's. Each record has its own operation id,
    #
    #   ach:<achievement>:<holder>:<n>:<part>
    #
    # (n: which time it was earned) and is delivered once:
    #
    #   pending  owed; tried now if the character is here, at login, and
    #            on the tick after a growing delay
    #   done     delivered; never delivered again, whatever happens to
    #            the achievement later (a revocation, a re-award, a restart)
    #   failed   tried policy.reward_retries times; waits for staff
    #            ('achadmin retry')
    #
    # Each failure is kept on the record (error, tries) and audited. Items
    # are counted one at a time, so a stack that fails half way delivers
    # the rest next time, never twice. Money and statistics also carry the
    # operation id to the ledger, which refuses a second payment. Titles
    # taken back with a revocation are owed again if it is earned again;
    # nothing else is.
    #
    # The achievement's holder (the character, or the account) keeps
    # every operation it ever issued and who it was owed to ("settled"):
    # whichever character of an account earns it again after a
    # revocation, nothing already issued is issued again, and the record
    # stays with its first recipient. Money is issued within the
    # economy's issuing limits, in tranches, each with its own operation
    # id; what the limits hold back stays owed and is paid as they allow.
    module Settlement
      PART_KINDS = %w[title currency item reputation stat recipe companion flag unlock cosmetic hook].freeze

      # The economy's limits hold some of it back for now: owed, not failed.
      class Waiting < StandardError; end

      def owed_base(adef, doc, k) = "ach:#{adef.id}:#{doc['id']}:#{k}"

      # The parts of an achievement's rewards: [part key, kind, data].
      def reward_parts(adef)
        r = adef["rewards"] or return []
        out = []
        Array(r["titles"]).each { |t| out << ["title:#{t}", "title", { "title" => t }] }
        # (a currency's part key is the currency alone: the operation id money had before 1.0.0's hardening)
        (r["currency"] || {}).each { |cur, n| out << [cur.to_s, "currency", { "currency" => cur, "amount" => n.to_i }] }
        Array(r["items"]).each_with_index { |i, x| out << ["item:#{i['item']}:#{x}", "item", { "item" => i["item"], "want" => i["count"].to_i }] }
        (r["reputation"] || {}).each { |f, n| out << ["reputation:#{f}", "reputation", { "faction" => f, "amount" => n.to_i }] }
        # (likewise: a statistic's operation id is the one it had)
        (r["stats"] || {}).each { |s, n| out << ["stat:#{s}", "stat", { "stat" => s, "amount" => n }] }
        Array(r["recipes"]).each { |x| out << ["recipe:#{x}", "recipe", { "recipe" => x }] }
        Array(r["companions"]).each { |x| out << ["companion:#{x}", "companion", { "template" => x }] }
        Array(r["flags"]).each { |x| out << ["flag:#{x}", "flag", { "flag" => x }] }
        Array(r["unlocks"]).each { |x| out << ["unlock:#{x}", "unlock", { "unlock" => x }] }
        Array(r["cosmetics"]).each { |x| out << ["cosmetic:#{x}", "cosmetic", { "cosmetic" => x }] }
        Array(r["hooks"]).each { |x| out << ["hook:#{x}", "hook", { "hook" => x }] }
        out
      end

      def owed(cdoc) = (cdoc["owed"] ||= {})
      def open_owed(cdoc) = (cdoc["owed"] || {}).values.reject { |r| r["state"] == "done" }

      # Writes what is owed for each time an entry was earned and nothing
      # was owed for yet. The amounts are fixed now: a definition changed
      # later doesn't change what was promised. Returns the operations of
      # this achievement still owed. (inside the unit that earns)
      def schedule_rewards!(cdoc, adef, doc, entry)
        settled = (doc["settled"] ||= {})
        while entry["paid"].to_i < entry["n"].to_i
          k = entry["paid"].to_i + 1
          entry["paid"] = k
          base = owed_base(adef, doc, k)
          reward_parts(adef).each_with_index do |(part, kind, data), i|
            op = "#{base}:#{part}"
            # (issued already, to this character or another of the account: a revocation and a re-award change nothing)
            next if settled.key?(op) || owed(cdoc).key?(op)

            if kind == "currency"
              data = data.merge("cur" => resolve_currency(data["currency"], cdoc))
              data["lop"] = ledger_op(data.merge("base" => base, "ach" => adef.id, "op" => "#{base}:#{part}"), data["cur"])
            end
            owed(cdoc)[op] = { "op" => op, "base" => base, "holder" => doc["id"], "ach" => adef.id, "n" => k, "i" => i, "kind" => kind,
                               "state" => "pending", "t" => now.round, "tries" => 0 }.merge(data)
            settled[op] = cdoc["id"]
          end
        end
        subject_dirty!(doc)
        subject_dirty!(cdoc)
        owed_changed!(cdoc)
        open_owed(cdoc).select { |r| r["ach"] == adef.id }.map { |r| r["op"] }
      end

      # Delivers what is owed to a character who is here. due: only what
      # is due (the tick); else everything pending (login, earning).
      # Returns what was given, as texts.
      def deliver_owed!(c, cdoc = doc_for(c), only: nil, due: false)
        got = []
        list = open_owed(cdoc).select { |r| r["state"] == "pending" && (only.nil? || only.include?(r["op"])) }
        list = list.select { |r| r["next"].to_f <= now } if due
        return got if list.empty?

        @paying = @paying.to_i + 1
        begin
          list.sort_by { |r| [r["t"].to_i, r["ach"].to_s, r["n"].to_i, r["i"].to_i] }.each do |rec|
            text = deliver_one!(c, cdoc, rec)
            got << text if text
          end
        ensure
          @paying -= 1
        end
        subject_dirty!(cdoc)
        owed_changed!(cdoc)
        world.mark_dirty(c) if world.respond_to?(:mark_dirty)
        got
      end

      def deliver_one!(c, cdoc, rec)
        rec["tries"] = rec["tries"].to_i + 1
        adef = @defs.achievement(rec["ach"])
        text = deliver_part(c, cdoc, rec, adef)
        rec["state"] = "done"
        rec["done"] = now.round
        %w[error next].each { |k| rec.delete(k) }
        publish(:achievement_rewarded, character: c, achievement: rec["ach"], rewards: [text].compact, op: rec["op"])
        text
      rescue Waiting => e
        reward_waiting!(c, rec, e)
        nil
      rescue StandardError, ScriptError => e
        reward_failed!(c, rec, e)
        nil
      end

      # Held back by the economy's limits: tried again later, and not
      # counted toward giving up.
      def reward_waiting!(c, rec, err)
        first = rec["error"] != err.message
        rec["tries"] = [rec["tries"].to_i - 1, 0].max
        rec["error"] = err.message.to_s[0, 200]
        rec["state"] = "pending"
        rec["next"] = (now + policy("retry_delay").to_f).round
        audit!(:reward_waiting, subject: ckey(c), achievement: rec["ach"], reward: rec["op"], error: rec["error"]) if first
      end

      # A currency named "default" is settled once, when the reward is
      # owed: the default where the character was then (or the world's).
      def resolve_currency(cur, cdoc)
        return cur.to_s unless cur.to_s == "default"

        eco.default_currency(online_character(cdoc)).to_s
      end

      # Money, in tranches within the issuing limits. Each tranche has its
      # own ledger operation id (the first is the one money always had),
      # and the record keeps how much was issued: a retry pays only the rest.
      def deliver_currency(c, cdoc, rec)
        cur = (rec["cur"] ||= resolve_currency(rec["currency"], cdoc))
        lop = (rec["lop"] ||= ledger_op(rec, cur))
        want = rec["amount"].to_i
        paid_now = 0
        while rec["issued"].to_i < want
          k = rec["tranche"].to_i
          op = "#{lop}#{k.zero? ? '' : ":#{k + 1}"}"
          left = want - rec["issued"].to_i
          n = if eco.ledger.op_seen?(op)
                # (issued before this record could say so: what the ledger recorded, or all that was left)
                issued_by(op, cur) || left
              else
                allowed = eco.ledger.issuable("achievement", cur, left)
                break if allowed <= 0

                eco.issue(to: c, cur: cur, amount: allowed, source: "achievement", op: op, cap: false, meta: { "achievement" => rec["ach"] })
                paid_now += allowed
                allowed
              end
          rec["issued"] = rec["issued"].to_i + [n, left].min
          rec["tranche"] = k + 1
          subject_dirty!(cdoc)
        end
        left = want - rec["issued"].to_i
        text = paid_now.positive? ? eco.fmt(cur, paid_now) : nil
        tell(c, "{yellow}You receive #{text}; the rest follows as the treasury allows.{x}") if text && left.positive?
        raise Waiting, "#{eco.fmt(cur, left)} of #{eco.fmt(cur, want)} waits for the issuing limits" if left.positive?

        text
      end

      # The ledger operation id of a currency part's first tranche: the
      # base and the currency paid, as money always had. A "default" part
      # whose currency the same reward also names outright gets one of its
      # own ("<base>:default:<currency>"): both amounts are paid, neither is
      # taken for the other.
      def ledger_op(rec, cur)
        return rec["op"] unless rec["base"]

        named = rec["currency"].to_s == "default" &&
                ((@defs.achievement(rec["ach"])&.dig("rewards", "currency") || {}).keys.map(&:to_s) - ["default"]).include?(cur.to_s)
        named ? "#{rec['base']}:default:#{cur}" : "#{rec['base']}:#{cur}"
      end

      def issued_by(op, cur)
        tx = eco.ledger.op_transaction(op) or return nil
        n = Array(tx["legs"]).sum { |id, c2, d| id != Economy::Ledger::ISSUER && c2.to_s == cur.to_s && d.to_i.positive? ? d.to_i : 0 }
        n.positive? ? n : nil
      end

      def reward_failed!(c, rec, err)
        rec["error"] = err.message.to_s[0, 200]
        last = rec["tries"].to_i >= policy("reward_retries").to_i
        rec["state"] = last ? "failed" : "pending"
        rec["next"] = (now + policy("retry_delay").to_f * (2**(rec["tries"].to_i - 1))).round unless last
        Log.warn("achievements: reward #{rec['op']} for #{c.name} failed (try #{rec['tries']}): #{rec['error']}")
        audit!(:reward_failed, subject: ckey(c), achievement: rec["ach"], reward: rec["op"], error: rec["error"], tries: rec["tries"],
                               final: last ? true : nil)
        tell(c, "{yellow}Part of a reward could not be given yet#{last ? '; staff have been told' : ''}.{x}")
      end

      # One part. Raises if it can't be given now (it is tried again).
      def deliver_part(c, cdoc, rec, adef)
        from = "achievement:#{rec['ach']}"
        case rec["kind"]
        when "title"
          tdef = @defs.title(rec["title"]) or raise ValidationError, "title #{rec['title']} is not defined"
          grant_title!(c, tdef.id, from: from)
          "the title #{title_text(tdef)}"
        when "currency"
          deliver_currency(c, cdoc, rec)
        when "item"
          # (one at a time: what was made is counted, so a retry makes only the rest)
          made = []
          eco.on_rollback { made.each { |x| world.destroy(x) if x.world } } if in_unit?
          while rec["got"].to_i < rec["want"].to_i
            made << world.spawn(rec["item"], into: c, spawned_by: from)
            rec["got"] = rec["got"].to_i + 1
            subject_dirty!(cdoc)
          end
          n = rec["want"].to_i
          name = made.first&.name || world.prototype(rec["item"])&.[]("name") || rec["item"]
          n > 1 ? "#{n} x #{name}" : name
        when "reputation"
          @engine.gameplay.factions.adjust(c, rec["faction"], rec["amount"].to_i, reason: :achievement)
          n = rec["amount"].to_i
          "#{n.positive? ? '+' : ''}#{n} standing with #{@engine.gameplay.factions.get(rec['faction'])&.name || rec['faction']}"
        when "stat"
          @engine.rpg.progress(c, rec["stat"], rec["amount"], op_id: rec["op"], reason: :achievement)
          "#{rec['amount'].to_f.positive? ? '+' : ''}#{rec['amount']} #{@engine.rpg.defs.stat(rec['stat'])&.name || rec['stat']}"
        when "recipe"
          @engine.gear.crafting.learn(c, rec["recipe"]) ? "the recipe #{rec['recipe'].tr('_', ' ')}" : nil
        when "companion"
          e = @engine.companions.grant!(c, rec["template"], source: "achievement") or raise ValidationError, "companion #{rec['template']} could not be given"
          e.respond_to?(:name) ? e.name : rec["template"]
        when "flag"
          set_reward_flag!(c, rec["flag"])
          nil
        when "unlock"
          cdoc["unlocks"] = (Array(cdoc["unlocks"]) | [rec["unlock"]])
          set_reward_flag!(c, rec["unlock"])
          "access: #{rec['unlock'].tr('_', ' ')}"
        when "cosmetic"
          cdoc["cosmetics"] = (Array(cdoc["cosmetics"]) | [rec["cosmetic"]])
          "the look #{rec['cosmetic'].tr('_', ' ')}"
        when "hook"
          hook = @defs.hooks[:rewards][rec["hook"]] or raise ValidationError, "reward #{rec['hook']} has no achievement_reward hook"
          raise ValidationError, "achievement #{rec['ach']} is no longer defined" unless adef

          text = hook.call(c, adef, api)
          text.is_a?(String) && !text.empty? ? text : nil
        else
          raise ValidationError, "unknown reward #{rec['kind']}"
        end
      end

      def set_reward_flag!(c, f)
        had = c.flag?(f)
        c.set_flag(f)
        eco.on_rollback { c.clear_flag(f) } if in_unit? && !had
      end

      # The holder's index of what it issued, made at start from what is on
      # file: the records characters hold, and achievements paid before
      # settlement records existed (each time they were paid, every part
      # but the titles counts as issued, so revoking and earning it again
      # issues nothing twice).
      def index_settled!
        @subjects.each_value do |d|
          (d["owed"] || {}).each_value do |r|
            holder = subject(r["holder"] || r["base"].to_s[/\Aach:[^:]+:(.+):\d+\z/, 1]) or next
            (holder["settled"] ||= {})[r["op"]] ||= d["id"]
          end
        end
        @subjects.each_value do |d|
          (d["ach"] || {}).each do |aid, entry|
            next unless (adef = @defs.achievement(aid)) && entry["paid"].to_i.positive?

            settled = (d["settled"] ||= {})
            who = entry["who"] || d["id"]
            (1..entry["paid"].to_i).each do |k|
              base = owed_base(adef, d, k)
              reward_parts(adef).each do |part, kind, _|
                op = "#{base}:#{part}"
                next if settled.key?(op) || kind == "title"

                settled[op] = who
                subject_dirty!(d)
              end
            end
          end
        end
      end

      # Old saves (before settlement records): entries whose rewards were
      # not all paid become records owed to the character who earned them.
      def migrate_owed!(cdoc)
        docs_of(cdoc).each do |doc|
          (doc["ach"] || {}).each do |aid, entry|
            next unless entry["paid"].to_i < entry["n"].to_i && (adef = @defs.achievement(aid))
            next unless (entry["who"] || (doc["id"].start_with?("c:") ? doc["id"] : nil)) == cdoc["id"]

            unit(doc, cdoc) { schedule_rewards!(cdoc, adef, doc, entry) }
          end
        end
      end

      # A character who is here: what is owed to them, delivered (login).
      def settle!(c, due: false)
        cdoc = doc_for(c)
        migrate_owed!(cdoc)
        got = []
        unit(cdoc) { got = deliver_owed!(c, cdoc, due: due) }
        tell(c, "{byellow}Rewards owed to you{x}: #{got.join(', ')}.") unless got.empty?
        got
      end

      # Staff: what failed for good is tried again (op: one record).
      def retry_owed!(by, who, op: nil)
        staff!(by)
        cdoc = who.is_a?(Character) ? doc_for(who) : who
        raise ValidationError, "There is nobody by that name." unless cdoc.is_a?(Hash)

        list = open_owed(cdoc).select { |r| op.nil? || r["op"] == op.to_s }
        raise ValidationError, "Nothing is owed to #{cdoc['name']}#{op ? " under #{op}" : ''}." if list.empty?

        list.each do |r|
          r["state"] = "pending"
          r["tries"] = 0
          r.delete("next")
        end
        subject_dirty!(cdoc)
        owed_changed!(cdoc)
        audit!(:reward_retried, by: by, subject: cdoc["id"], rewards: list.size)
        c = world.find(cdoc["id"].split(":", 2).last)
        settle!(c) if c.is_a?(Character) && c.world
        list.size
      end

      # Which characters have something open (kept as records change; read
      # by the tick and by validation, never by scanning every subject).
      def owed_changed!(cdoc)
        @owed_index ||= {}
        open_owed(cdoc).empty? ? @owed_index.delete(cdoc["id"]) : @owed_index[cdoc["id"]] = true
      end

      def owed_subjects = (@owed_index || {}).keys.filter_map { |k| subject(k) }

      def index_owed!
        @owed_index = {}
        @subjects.each_value { |d| @owed_index[d["id"]] = true if d["owed"] && !open_owed(d).empty? }
      end

      # The tick: what is due for characters who are here.
      def owed_tick!
        (@owed_index || {}).keys.each do |k|
          c = world.find(k.split(":", 2).last)
          next unless c.is_a?(Character) && c.world && c.online?

          guarded("rewards of #{c.name}") { settle!(c, due: true) }
        end
      end

      # Everyone an achievement's rewards were owed to (from its holder's
      # index), with its earner: alternates and characters who are away too.
      def recipients_of(doc, aid)
        keys = (doc["settled"] || {}).filter_map { |op, who| op.start_with?("ach:#{aid}:") ? who : nil }
        keys << doc.dig("ach", aid, "who")
        keys.compact.uniq.filter_map { |k| subject(k) }
      end

      # Taking an achievement back: title rewards still owed are not given,
      # and titles taken back are owed again if it is earned again. A
      # permanent title, and everything else that was given, stays given.
      def revoke_title_rewards!(doc, aid, recipients)
        settled = (doc["settled"] ||= {})
        recipients.each do |r|
          before = owed(r).size
          owed(r).delete_if do |op, rec|
            next false unless rec["ach"] == aid && rec["kind"] == "title"

            tdef = @defs.title(rec["title"])
            gone = rec["state"] != "done" || !(tdef && tdef["permanent"])
            settled.delete(op) if gone
            gone
          end
          if owed(r).size != before
            subject_dirty!(r)
            owed_changed!(r)
          end
        end
        # (titles issued before settlement records existed)
        settled.delete_if do |op, _|
          tid = op[/\Aach:#{Regexp.escape(aid)}:.+:\d+:title:(.+)\z/, 1] or next false
          tdef = @defs.title(tid)
          !(tdef && tdef["permanent"])
        end
        subject_dirty!(doc)
      end
    end
  end
end
