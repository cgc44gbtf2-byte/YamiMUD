# frozen_string_literal: true

module YamiMUD
  module Achievements
    # Titles: held, worn, given, passed on and taken back (mixed into
    # Achievements::System).
    #
    # A title is a name, not a power: it changes no statistic unless its
    # definition lists `effects` (modifiers applied while it is worn, and
    # only then). Its `kind` says what it is (an office, an honour, a
    # trade, a reputation, natural strength, a feat, an event), so a
    # world can show ranks apart from honours.
    #
    # Nobody wears a title they don't hold: holding is a record in their
    # (or their account's) document, written only by an achievement's
    # reward, an automatic title's own conditions, a transfer the title
    # allows, staff, or trusted pack code.
    module Titles
      def title_text(tdef) = tdef ? (tdef["text"] || tdef.name).to_s : ""

      def title_color(tdef)
        col = tdef["color"] || policy("rarities")[tdef["rarity"].to_s]
        col && ANSI::CODES.key?(col.to_s) ? col.to_s : nil
      end

      def title_shown(tdef)
        col = title_color(tdef)
        col ? "{#{col}}#{title_text(tdef)}{x}" : title_text(tdef)
      end

      def live_title?(entry) = !entry.nil? && (entry["until"].nil? || entry["until"].to_f > now)

      def title_doc(cdoc, tdef)
        tdef["scope"] == "account" && cdoc["account"] ? subject!("a:#{cdoc['account']}", name: cdoc["account"]) : cdoc
      end

      # [definition, entry] for every title a character holds now.
      def held_titles(who)
        cdoc = who.is_a?(Hash) ? who : subject(ckey(who))
        return [] unless cdoc

        docs_of(cdoc).flat_map do |d|
          (d["titles"] || {}).filter_map { |tid, e| (t = @defs.title(tid)) && live_title?(e) ? [t, e] : nil }
        end.uniq { |t, _| t.id }.sort_by { |t, _| [t["order"].to_i, t.name.downcase] }
      end

      def holds_title?(who, tid) = held_titles(who).any? { |t, _| t.id == tid.to_s }

      # Whether a character meets what a title asks of whoever wears it.
      def title_eligible?(c, tdef, cdoc = nil)
        req = tdef["requires"]
        return true if Array(req).empty?

        cdoc ||= c ? doc_for(c) : nil
        cdoc ? criteria_met(c, cdoc, cdoc, req)["done"] : false
      end

      def equipped_title(who)
        cdoc = who.is_a?(Hash) ? who : subject(ckey(who))
        tid = cdoc && cdoc["title"] or return nil
        held_titles(cdoc).find { |t, _| t.id == tid }&.first
      end

      # The name with the title worn: "Sir Kael", "Kael the Shadow King",
      # "Kael, Conqueror of the North".
      def decorated_name(c, name = nil, color: true)
        name ||= c.name
        t = active? ? equipped_title(c) : nil
        return name unless t

        text = color ? title_shown(t) : title_text(t)
        fmt = t["format"] || { "prefix" => "%{title} %{name}", "standalone" => "%{name}, %{title}" }.fetch(t["position"], "%{name} %{title}")
        fmt.gsub("%{name}", name).gsub("%{title}", text)
      end

      # A line about a character (in a room, or looked at), with the title
      # they wear put to their name: only for a viewer who sees them
      # under their own name. Someone unrecognized, disguised or only
      # vaguely seen is shown as they were, so a title gives no name away.
      def title_line(text, c, viewer)
        return text unless active? && c.is_a?(Character) && policy("look_titles") != false && text.to_s.include?(c.name)
        return text unless equipped_title(c)

        app = @engine.appearance
        if app.active? && viewer && !viewer.equal?(c)
          known = YamiMUD.best_effort("achievements: seen as") { app.perception(viewer, c) == :full && app.display_name(c, viewer) == c.name }
          return text unless known == true
        end
        text.sub(c.name) { decorated_name(c) }
      end

      # -- giving and taking -----------------------------------------------------------------------

      # Gives a title. who: a Character, or (away) their document. from:
      # where it came from ("achievement:<id>", "auto", "transfer:<id>",
      # "script"...). by: staff, for titles only staff give. Returns the
      # entry (nil: they hold it already).
      def grant_title!(who, tid, from: nil, by: nil, seconds: nil, note: nil)
        active!
        tdef = @defs.title(tid) or raise ValidationError, "There is no title #{tid}."
        c = who.is_a?(Character) ? who : nil
        cdoc = c ? doc_for(c) : who
        raise ValidationError, "There is nobody by that name." unless cdoc.is_a?(Hash)

        staff!(by) if by
        if tdef["staff"] && !by && !staff_source?(from)
          raise ValidationError, "#{tdef.name} is given by staff."
        end
        doc = title_doc(cdoc, tdef)
        old = doc.dig("titles", tdef.id)
        return nil if live_title?(old) && old["until"].nil?

        entry = nil
        unit(doc, cdoc) do
          if tdef["exclusive"]
            prev = @state["holders"][tdef.id]
            if prev && prev != doc["id"] && (pdoc = subject(prev))
              pc = world.find(prev.split(":", 2).last)
              remove_title!(pc.is_a?(Character) ? pc : nil, pdoc, pdoc, tdef.id, why: "passed to #{cdoc['name']}")
            end
            @state["holders"][tdef.id] = doc["id"]
            @state["hall"].each { |h| h["until"] ||= now.round if h["ref"] == "title:#{tdef.id}" }
            hall!("unique", cdoc, "Holds the title #{title_text(tdef)}", ref: "title:#{tdef.id}") unless cdoc["x"]
            state_dirty!
          end
          secs = seconds || tdef["duration"]
          entry = { "t" => now.round, "from" => (from || (by ? "staff" : "script")).to_s }
          entry["until"] = (now + secs.to_f).round if secs
          entry["by"] = actor_ref(by) if by
          entry["note"] = note.to_s[0, 300] if note && !note.to_s.empty?
          (doc["titles"] ||= {})[tdef.id] = entry
          expiry_add!(doc, tdef.id, entry["until"])
          subject_dirty!(doc)
          audit!(:title_granted, by: by, subject: cdoc["id"], title: tdef.id, note: note) if by
          publish(:title_granted, character: c, subject: cdoc["id"], title: tdef.id, from: entry["from"], until: entry["until"], by: by)
        end
        if c
          tell(c, "{yellow}You now hold the title #{title_shown(tdef)}{yellow}#{entry['until'] ? " (for #{duration_text(entry['until'] - now)})" : ''}. " \
                  "'#{command_name('title')} equip #{tdef.name.downcase}' wears it.{x}")
          refresh_titles_protocol(c)
        end
        entry
      end

      # Only what staff themselves decided may give a title that is staff's to give.
      def staff_source?(from)
        aid = from.to_s[/\Aachievement:(.+)\z/, 1] or return false
        a = @defs.achievement(aid)
        !a.nil? && (a["manual"] == true || a["review"] == true)
      end

      # The characters a document's titles are worn by: itself, or (an
      # account's) every character of the account, here or not.
      def wearer_docs(doc) = doc["id"].start_with?("a:") ? members_of(doc["id"]).filter_map { |k| subject(k) } : [doc]

      def online_character(doc)
        c = world.find(doc["id"].split(":", 2).last)
        c.is_a?(Character) && c.world ? c : nil
      end

      # Takes a title from whoever holds it: the record, an exclusive
      # title's reservation (and its place in the hall becomes "until
      # now"), and every character wearing it, online or not, with its
      # effects. (inside a unit, or on its own)
      def remove_title!(c, doc, cdoc, tid, why: nil)
        return false unless doc.dig("titles", tid)

        doc["titles"].delete(tid)
        if @state["holders"][tid] == doc["id"]
          @state["holders"].delete(tid)
          @state["hall"].each { |h| h["until"] ||= now.round if h["ref"] == "title:#{tid}" }
        end
        subject_dirty!(doc)
        state_dirty!
        told = []
        wearer_docs(doc).each do |pd|
          p = online_character(pd)
          told << p if p
          next unless pd["title"] == tid

          pd.delete("title")
          subject_dirty!(pd)
          after_commit { apply_title_effects(p) } if p
        end
        told |= [c] if c
        tdef = @defs.title(tid)
        publish(:title_revoked, character: c, subject: cdoc["id"], title: tid, why: why)
        told.each do |p|
          after_commit do
            tell(p, "{yellow}You no longer hold the title #{tdef ? title_text(tdef) : tid}#{why ? " (#{why})" : ''}.{x}")
            refresh_titles_protocol(p)
          end
        end
        true
      end

      # -- running out ----------------------------------------------------------------------------
      #
      # Temporary titles run out on time whether or not anyone holding
      # them is here: an index of [until, holder, title] is kept (made
      # once at start, added to as titles are given) and the tick takes
      # out what is due.

      def expiry_add!(doc, tid, until_t)
        return unless until_t

        (@expiry ||= []) << [until_t.to_f, doc["id"], tid]
        @expiry.sort_by!(&:first)
      end

      def index_expiries!
        @expiry = []
        @subjects.each_value do |d|
          (d["titles"] || {}).each { |tid, e| @expiry << [e["until"].to_f, d["id"], tid] if e["until"] }
        end
        @expiry.sort_by!(&:first)
      end

      def titles_expiry_tick!
        t = now
        while (x = @expiry&.first) && x[0] <= t
          @expiry.shift
          _, key, tid = x
          doc = subject(key) or next
          e = doc.dig("titles", tid) or next
          next if e["until"].nil? || e["until"].to_f > t # (given again since, for longer)

          guarded("title #{tid} of #{key}") do
            unit(doc) { remove_title!(key.start_with?("c:") ? online_character(doc) : nil, doc, doc, tid, why: "it has run out") }
          end
        end
      end

      # Staff take a title back. A permanent one needs force.
      def revoke_title!(by, who, tid, force: false, note: nil)
        staff!(by)
        tdef = @defs.title(tid)
        c = who.is_a?(Character) ? who : nil
        cdoc = c ? doc_for(c) : who
        raise ValidationError, "There is nobody by that name." unless cdoc.is_a?(Hash)

        doc = docs_of(cdoc).find { |d| d.dig("titles", tid.to_s) } or raise ValidationError, "#{cdoc['name']} doesn't hold #{tdef ? tdef.name : tid}."
        raise ValidationError, "#{tdef.name} is permanent: it is only taken back with force." if tdef && tdef["permanent"] && !force

        c ||= world.find(cdoc["id"].split(":", 2).last).then { |x| x.is_a?(Character) ? x : nil }
        unit(doc, cdoc) do
          remove_title!(c, doc, cdoc, tid.to_s, why: "revoked")
          audit!(:title_revoked, by: by, subject: cdoc["id"], title: tid.to_s, note: note, forced: force ? true : nil)
        end
        true
      end

      # -- wearing ---------------------------------------------------------------------------------

      def find_held(c, word)
        w = word.to_s.downcase.strip
        list = held_titles(c).map(&:first)
        list.find { |t| t.id == w || t.id == w.tr(" ", "_") } || list.find { |t| t.name.downcase == w || title_text(t).downcase == w } ||
          list.find { |t| t.name.downcase.start_with?(w) || title_text(t).downcase.include?(w) }
      end

      def equip_title!(c, word)
        active!
        tdef = word.is_a?(Def) ? word : find_held(c, word)
        raise ValidationError, "You hold no title called #{word} ('#{command_name('titles')}')." unless tdef && holds_title?(c, tdef.id)
        raise ValidationError, "You no longer meet what #{tdef.name} asks of whoever wears it." unless title_eligible?(c, tdef)

        cdoc = doc_for(c)
        return tdef if cdoc["title"] == tdef.id

        was = cdoc["title"]
        cdoc["title"] = tdef.id
        subject_dirty!(cdoc)
        apply_title_effects(c)
        publish(:title_equipped, character: c, title: tdef.id, was: was)
        refresh_titles_protocol(c)
        tdef
      end

      def unequip_title!(c)
        active!
        cdoc = doc_for(c)
        was = cdoc.delete("title") or raise ValidationError, "You wear no title."
        subject_dirty!(cdoc)
        apply_title_effects(c)
        publish(:title_unequipped, character: c, title: was)
        refresh_titles_protocol(c)
        was
      end

      # Hands a title to someone else, where its definition allows it.
      def transfer_title!(c, word, to)
        active!
        tdef = find_held(c, word) or raise ValidationError, "You hold no title called #{word}."
        raise ValidationError, "#{tdef.name} can't be passed on." unless tdef["transferable"]
        raise ValidationError, "They must be here to receive it." unless to.is_a?(Character) && to.online? && to.room.equal?(c.room)
        raise ValidationError, "It is yours already." if same_player?(c, to) && tdef["scope"] == "account"
        raise ValidationError, "It is yours already." if to.equal?(c)

        cdoc = doc_for(c)
        tdoc = doc_for(to)
        from = title_doc(cdoc, tdef)
        dest = title_doc(tdoc, tdef)
        entry = from.dig("titles", tdef.id) or raise ValidationError, "You hold no title called #{word}."
        raise ValidationError, "#{to.name} holds #{tdef.name} already." if live_title?(dest.dig("titles", tdef.id))
        raise ValidationError, "#{to.name} doesn't meet what #{tdef.name} asks." unless title_eligible?(to, tdef, tdoc)

        unit(from, dest, cdoc, tdoc) do
          remove_title!(c, from, cdoc, tdef.id, why: "given to #{to.name}")
          (dest["titles"] ||= {})[tdef.id] = entry.merge("t" => now.round, "from" => "transfer:#{c.id}")
          expiry_add!(dest, tdef.id, entry["until"])
          if tdef["exclusive"]
            @state["holders"][tdef.id] = dest["id"]
            @state["hall"].each { |h| h["until"] ||= now.round if h["ref"] == "title:#{tdef.id}" }
            hall!("unique", tdoc, "Holds the title #{title_text(tdef)}", ref: "title:#{tdef.id}") unless tdoc["x"]
          end
          subject_dirty!(dest)
          state_dirty!
          audit!(:title_transferred, by: c, subject: tdoc["id"], title: tdef.id, from: cdoc["id"])
          publish(:title_transferred, character: to, from: c, title: tdef.id)
        end
        tell(to, "{yellow}#{c.name} passes the title #{title_shown(tdef)}{yellow} to you.{x}")
        refresh_titles_protocol(to)
        tdef
      end

      # Effects are explicit: only a worn title's own `effects`, as
      # modifiers of source "title", and only while policy.title_effects.
      def apply_title_effects(c)
        return unless c.is_a?(Character) && c.world

        rpg = @engine.rpg
        YamiMUD.best_effort("achievements: title effects off") { rpg.remove_modifiers(c, source: "title") }
        t = equipped_title(c)
        return unless t && policy("title_effects") != false && !Array(t["effects"]).empty?

        t["effects"].each_with_index do |m, i|
          guarded("title #{t.id} effect") { rpg.apply_modifier(c, m.merge("id" => "title:#{t.id}:#{i}", "source" => "title")) }
        end
      end

      # What time and change do to a character's titles: temporary ones
      # run out, those that lapse go when their conditions no longer hold,
      # automatic ones come when theirs do, and a worn title its wearer no
      # longer qualifies for comes off.
      def titles_check!(c)
        cdoc = doc_for(c)
        docs_of(cdoc).each do |d|
          (d["titles"] || {}).to_a.each do |tid, e|
            tdef = @defs.title(tid)
            if !live_title?(e)
              unit(d, cdoc) { remove_title!(c, d, cdoc, tid, why: "it has run out") }
            elsif tdef && tdef["lapse"] && !title_eligible?(c, tdef, cdoc)
              unit(d, cdoc) { remove_title!(c, d, cdoc, tid, why: "you no longer qualify") }
            end
          end
        end
        @defs.all(:title).each_value do |t|
          next unless t["auto"] && !t["staff"] && !holds_title?(cdoc, t.id) && title_eligible?(c, t, cdoc)
          next if t["exclusive"] && @state["holders"][t.id]

          grant_title!(c, t.id, from: "auto")
        end
        worn = cdoc["title"] && @defs.title(cdoc["title"])
        if cdoc["title"] && !(worn && holds_title?(cdoc, worn.id) && title_eligible?(c, worn, cdoc))
          cdoc.delete("title")
          subject_dirty!(cdoc)
          apply_title_effects(c)
          tell(c, "{yellow}You no longer wear your title.{x}")
          refresh_titles_protocol(c)
        end
      end

      def duration_text(secs)
        s = secs.to_f
        return "#{(s / 86_400).round} days" if s >= 172_800
        return "#{(s / 3600).round} hours" if s >= 7200

        "#{[(s / 60).round, 1].max} minutes"
      end
    end
  end
end
