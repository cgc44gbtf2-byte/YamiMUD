# frozen_string_literal: true

module YamiMUD
  module Achievements
    # The hall of fame: what the world remembers (mixed into
    # Achievements::System).
    #
    #   first    the first to earn an achievement (first: true)
    #   unique   a feat only one can hold, and exclusive titles
    #   record   who leads a board the hall follows (hall: true), and who
    #            led it before (`until`)
    #   season   a season's best
    #   legacy   a character who is gone: what they were and had done
    #   feat     what staff saw fit to write down, and achievements with hall: true
    #
    # Entries carry the name as it was: they outlive the character.
    module Hall
      def hall!(kind, doc, text, ref: nil, value: nil, note: nil, by: nil)
        return nil unless doc

        e = { "id" => next_id("h"), "kind" => kind.to_s, "t" => now.round, "subject" => doc["id"], "name" => display_name(doc) || doc["name"], "text" => text.to_s }
        e["title"] = title_text(equipped_title(doc)) if doc["id"].start_with?("c:") && equipped_title(doc)
        e["ref"] = ref if ref
        e["value"] = value if value
        e["note"] = note.to_s[0, 500] if note && !note.to_s.empty?
        e["by"] = actor_ref(by) if by
        @state["hall"] << e
        cap = policy("hall_size").to_i
        if cap.positive? && @state["hall"].size > cap
          # (what was once held goes first; legacies and feats last)
          drop = @state["hall"].find { |h| h["until"] } || @state["hall"].find { |h| %w[record season].include?(h["kind"]) } || @state["hall"].first
          @state["hall"].delete(drop)
        end
        state_dirty!
        publish(:hall_of_fame_entry, entry: e["id"], kind: e["kind"], subject: e["subject"], name: e["name"], text: e["text"])
        e
      end

      # Newest first; kind: one of HALL_KINDS; held: false for what is no
      # longer held. public: without what came from a leaderboard about
      # someone who keeps their standings hidden now (what players see).
      def hall(kind: nil, held: nil, public: false)
        list = @state["hall"]
        list = list.select { |h| hall_public?(h) } if public
        list = list.select { |h| h["kind"] == kind.to_s } if kind
        list = list.select { |h| held ? h["until"].nil? : !h["until"].nil? } unless held.nil?
        list.each_with_index.sort_by { |h, i| [-h["t"].to_i, -i] }.map(&:first)
      end

      def hall_public?(h)
        return true unless h["ref"].to_s.start_with?("board:")

        d = subject(h["subject"])
        d.nil? || d["gone"] || public_subject?(h["subject"])
      end

      def hall_page(kind: nil, page: 1, per: nil, held: nil, public: true)
        list = hall(kind: kind, held: held, public: public)
        per = (per || policy("page_size")).to_i.clamp(1, 200)
        pages = [(list.size.to_f / per).ceil, 1].max
        page = page.to_i.clamp(1, pages)
        { "kind" => kind, "total" => list.size, "page" => page, "pages" => pages, "entries" => list[(page - 1) * per, per].to_a }
      end

      # Staff write a feat down (roleplay, a world-level event: nothing
      # qualifies for it automatically).
      def hall_add!(by, who, text, note: nil)
        staff!(by)
        doc = who.is_a?(Character) ? doc_for(who) : who
        raise ValidationError, "There is nobody by that name." unless doc.is_a?(Hash)

        t = text.to_s.strip.gsub(/\s+/, " ")
        raise ValidationError, "Say what they did (3 to 200 characters, no colour codes)." unless t.length.between?(3, 200) && !t.match?(/[{}\e\x00-\x1f]/)

        e = hall!("feat", doc, t, note: note, by: by)
        audit!(:hall_added, by: by, subject: doc["id"], entry: e["id"], text: t)
        e
      end

      def hall_remove!(by, id)
        staff!(by)
        e = @state["hall"].find { |h| h["id"] == id.to_s } or raise ValidationError, "The hall has no entry #{id}."
        @state["hall"].delete(e)
        state_dirty!
        audit!(:hall_removed, by: by, subject: e["subject"], entry: e["id"], text: e["text"])
        e
      end

      # A character who is gone for good (dead, retired, deleted): what
      # they were is written into the hall, they leave every board, and
      # nothing more is recorded for them. Their achievements and records
      # stay on file. Returns the hall entry.
      def legacy!(by, who, note: nil)
        staff!(by) if by
        doc = who.is_a?(Character) ? doc_for(who) : who
        raise ValidationError, "There is nobody by that name." unless doc.is_a?(Hash) && doc["id"].start_with?("c:")
        raise ValidationError, "#{doc['name']} is remembered already." if doc["gone"]

        earned = earned_list(doc)
        best = @defs.all(:record).values.select { |r| r["visibility"] == "public" }
                    .map { |r| [r, value_of(doc, r.id)] }.select { |_, v| v.positive? }
                    .sort_by { |r, v| [-v, r.name] }.first(policy("legacy_records").to_i)
        e = nil
        unit(doc) do
          e = hall!("legacy", doc, "#{earned.size} achievements, #{points_of(doc)} points", note: note, by: by)
          e["titles"] = held_titles(doc).map { |t, _| title_text(t) }.first(10)
          e["records"] = best.map { |r, v| [r.name, v] }
          e["firsts"] = @state["firsts"].count { |_, f| f["subject"] == doc["id"] }
          doc["gone"] = now.round
          subject_dirty!(doc)
          @boards.each_value { |b| b["e"].delete(doc["id"]) && board_dirty!(b) }
          @state["holders"].delete_if { |_, k| k == doc["id"] }
          @state["hall"].each { |h| h["until"] ||= now.round if h["subject"] == doc["id"] && h["kind"] == "record" }
          @rank = {}
          eligibility_changed!(doc)
          audit!(:legacy_recorded, by: by, subject: doc["id"], entry: e["id"])
        end
        e
      end
    end
  end
end
