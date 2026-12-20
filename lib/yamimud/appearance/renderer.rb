# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Descriptions (mixed into Appearance::System). Everything is rendered
    # for one observer: what they perceive, what is covered, what they know.
    #
    #   short    "tall, silver-haired man" (no article; Identity adds it)
    #   room     "A tall, silver-haired man is here."
    #   look     the paragraph `look <someone>` shows
    #   examine  look, plus voice, bearing and what is worn layer by layer
    #
    # Description modes (per entity "m", prototype "mode", else policy):
    # generated, custom (the authored text, then what is worn and visible
    # conditions), or hybrid (generated, then the authored text). Authored
    # text is never shown while a disguise hides who someone is.
    module Renderer
      # -- cached building blocks --------------------------------------------------------------------

      def appearance_gen(e) = e.instance_variable_get(:@appearance_gen) || 0
      def bump(e) = e.instance_variable_set(:@appearance_gen, appearance_gen(e) + 1)

      # What is worn, cheaply: the equipment system rebuilds its table of
      # worn items whenever the inventory changes (a new object), items
      # count their own changes (gear_gen), and cosmetic changes bump the
      # holder's appearance generation.
      def worn_signature(e)
        g = @engine.gear
        return 0 unless g.enabled? && Gear.holder?(e)

        w = g.worn_items(e)
        gens = 0
        w.each_key { |i| gens += i.gear_gen }
        [w.object_id, gens]
      end

      # Everything a short description or persona depends on (the look
      # itself is refreshed first, so expiries bump the generation).
      def look_key(e)
        cached_look(e)
        [@defs.version, appearance_gen(e), proto_sig(e), worn_signature(e), e.name]
      end

      def memo(e, kind, extra = nil)
        key = [look_key(e), extra]
        m = e.instance_variable_get(:@appearance_memo)
        m = e.instance_variable_set(:@appearance_memo, {}) if m.nil? || m[:key] != key[0]
        m[:key] = key[0]
        slot = [kind, extra]
        return m[slot] if m.key?(slot)

        m[slot] = yield
      end

      def cached_look(e)
        key = [@defs.version, appearance_gen(e), proto_sig(e), transform_template_sig(e)]
        c = e.instance_variable_get(:@appearance_look)
        if c && c[0] == key && (c[2].nil? || wall_now < c[2])
          @stats[:look_hits] += 1
          return c[1]
        end
        @stats[:look_builds] += 1
        l = look(e)
        e.instance_variable_set(:@appearance_look, [key, l, next_expiry(e)])
        l
      end

      # A prototype edited by builders changes what its instances look like.
      def proto_sig(e)
        return nil unless e.respond_to?(:proto_id) && e.proto_id

        world&.prototype(e.proto_id)&.data&.[]("appearance").object_id
      end

      def transform_template_sig(e) = e.appearance_data? ? e.appearance_data["tf"]&.size : nil

      def next_expiry(e)
        return nil unless e.appearance_data?

        %w[tf dg mods].flat_map { |k| Array(e.appearance_data[k]).filter_map { |x| x["until"]&.to_f } }.min
      end

      def cached_coverage(e)
        key = [@defs.version, worn_signature(e)]
        c = e.instance_variable_get(:@appearance_cov)
        return c[1] if c && c[0] == key

        cov = coverage(e)
        e.instance_variable_set(:@appearance_cov, [key, cov])
        cov
      end

      # Attributes nobody can see right now: concealed by a disguise or a
      # transformation, explicitly by an item, or on a covered part.
      def hidden_attrs(look, cov)
        out = Set.new(look.concealed)
        out.merge(cov.conceals)
        (look.template ? look.template["attrs"] : {}).each do |aid, spec|
          out << aid if spec["part"] && cov.covered.include?(spec["part"])
        end
        out
      end

      def noun_hidden?(look, cov)
        return true if look.disguises.any? { |i| Array(i[:def]["conceals"]).include?("noun") }

        parts = Array(look.template&.[]("noun_parts"))
        !parts.empty? && (parts - cov.covered.to_a).empty?
      end

      # -- words -------------------------------------------------------------------------------------

      def label(spec, v)
        return nil if v.nil? || v == "" || v == []

        case spec["type"]
        when "choice"
          o = Array(spec["options"]).find { |x| x["value"] == v.to_s }
          (o && (o["label"] || o["value"])) || v.to_s
        when "number"
          w = spec["bands"] ? Grammar.band(v, spec["bands"]) : nil
          w || "#{fmt_num(v)}#{spec['unit'] ? " #{spec['unit']}" : ''}"
        when "bool" then v ? (spec["name"] || "").downcase : nil
        else v.to_s
        end
      end

      def short_word(spec, v)
        return nil if v.nil? || v == "" || v == [] || v == false

        case spec["type"]
        when "number"
          spec["bands"] ? Grammar.band(v, spec["bands"]) : nil
        when "choice"
          o = Array(spec["options"]).find { |x| x["value"] == v.to_s }
          return o["short"] if o && o["short"]

          w = label(spec, v)
          spec["short"] ? spec["short"].gsub("{value}", w) : w
        when "marks" then nil
        else
          w = label(spec, v) or return nil
          spec["short"] ? spec["short"].gsub("{value}", w) : w
        end
      end

      def default_noun(e) = e.is_a?(Character) ? "figure" : nil

      # What a shape is called when nothing more shows (a template's
      # unknown_noun overrides it): a vehicle is not a figure (0.22.2).
      def vague_noun(e) = e.is_a?(Vehicle) ? "vehicle" : "figure"

      # -- short ------------------------------------------------------------------------------------

      def short(e, observer = nil, vague: false)
        return e.name unless active? || @previewing

        memo(e, :short, vague) { build_short(e, vague) }
      end

      def build_short(e, vague)
        look = cached_look(e)
        cov = cached_coverage(e)
        tmpl = look.template
        hiding = persona(e, look, cov).instance
        if look.short_override && !vague && hiding.nil?
          return look.short_override.to_s
        end
        return (vague ? vague_noun(e) : e.name) if tmpl.nil? && !e.is_a?(Character)

        hidden = hidden_attrs(look, cov)
        noun = if noun_hidden?(look, cov) || vague then tmpl&.[]("unknown_noun") || vague_noun(e)
               else noun_of(look) || tmpl&.[]("unknown_noun") || default_noun(e) || "figure"
               end
        words = []
        ranked = tmpl ? tmpl["attrs"].select { |_, s| s["short_rank"] }.sort_by { |aid, s| [s["short_rank"], aid] } : []
        ranked.each do |aid, spec|
          next if hidden.include?(aid)
          next if vague && !%w[size build].include?(spec["group"])

          w = short_word(spec, look.attrs[aid]) or next
          words << w
        end
        words = words.first(vague ? 1 : (tmpl&.[]("max_adjectives") || 2))
        words += (cov.adjectives + look.adjectives).uniq.first(1) unless vague
        if tmpl && tmpl["short"] && !vague
          vars = visible_vars(look, hidden).merge("adjectives" => Grammar.adjectives(words), "noun" => noun)
          s = Grammar.fill(tmpl["short"], look.pronoun, vars).squeeze(" ").strip
          return s unless s.empty?
        end
        [Grammar.adjectives(words), noun].reject(&:empty?).join(" ")
      end

      def visible_vars(look, hidden)
        out = {}
        (look.template ? look.template["attrs"] : {}).each do |aid, spec|
          next if hidden.include?(aid)

          v = label(spec, look.attrs[aid])
          out[aid] = v if v
        end
        out
      end

      # -- sections -------------------------------------------------------------------------------

      # Attributes of a section grouped into phrases: attributes sharing a
      # head noun merge ("long silver hair"), phrases attach ("worn in a
      # braid"). Returns [[group, phrase], ...].
      def section_phrases(look, hidden, section, skip_groups: [])
        tmpl = look.template or return []
        groups = {}
        tmpl["attrs"].each do |aid, spec|
          next unless spec["section"] == section
          next if hidden.include?(aid) || skip_groups.include?(spec["group"])

          v = look.attrs[aid]
          next if v.nil? || v == "" || v == [] || v == false

          (groups[spec["group"]] ||= []) << [aid, spec, v]
        end
        groups.map do |g, list|
          list.sort_by! { |aid, spec, _| [spec["order"] || 0, aid] }
          noun = list.find { |_, spec, _| spec["noun"] }&.[](1)&.[]("noun")
          adjs = list.select { |_, spec, _| spec["noun"] && spec["phrase"].nil? }.map { |_, spec, v| label(spec, v) }
          clauses = list.reject { |_, spec, _| spec["noun"] && spec["phrase"].nil? }
                        .map { |_, spec, v| spec["phrase"] ? Grammar.fill(spec["phrase"], look.pronoun, "value" => label(spec, v)) : label(spec, v) }
          phrase = noun ? [(adjs + [noun]).join(" "), *clauses].join(" ") : Grammar.list(clauses)
          phrase = Grammar.with_article(phrase) if noun && !%w[hair skin].include?(noun) && !noun.end_with?("s") && adjs.any? && clauses.empty? && !phrase.match?(/\A(?:a|an)\s/)
          [g, phrase.strip]
        end
      end

      def sentence_section(look, hidden, section)
        tmpl = look.template or return []
        tmpl["attrs"].filter_map do |aid, spec|
          next unless spec["section"] == section
          next if hidden.include?(aid)

          v = look.attrs[aid]
          next if v.nil? || v == "" || v == []

          text = spec["phrase"] || "{value}"
          Grammar.fill(text, look.pronoun, "value" => label(spec, v))
        end
      end

      def mark_sentences(e, look, cov)
        tmpl = look.template or return []
        hidden = hidden_attrs(look, cov)
        out = []
        tmpl["attrs"].each do |aid, spec|
          next unless spec["type"] == "marks"
          next if hidden.include?(aid) && spec["part"]

          Array(look.attrs[aid]).first((spec["max_marks"] || 10).to_i).each do |m|
            m = m.is_a?(Hash) ? m : { "text" => m.to_s }
            part = m["part"]
            next if part && cov.covered.include?(part.to_s)

            vars = { "value" => m["text"], "part" => part ? part_word(e, part) : "body" }
            out << Grammar.fill(spec["phrase"] && part ? spec["phrase"] : m["text"], look.pronoun, vars)
          end
        end
        out
      end

      def part_word(e, part)
        c = @engine.combat
        c.enabled? ? c.part_name(e, part.to_s) : part.to_s.tr("_", " ")
      end

      def feature_sentences(e, look, cov)
        out = []
        lost = e.combat_data? ? Array(e.combat_data["lost"]) : []
        look.features.each do |part, fid|
          next if lost.include?(part)

          if fid.to_s == "none"
            out << Grammar.fill("{He} {is} missing {his} {part}.", look.pronoun, "part" => part_word(e, part))
            next
          end
          d = @defs.feature(fid) or next
          next if d["visible"] == "internal"
          next if d["visible"] != "always" && (cov.covered.include?(part.to_s) || cov.covered.include?(d["part"].to_s))

          text = d["phrase"] || (d["replaces"] ? "{His} {part} {is} replaced by #{Grammar.with_article(d.name.downcase)}." : "{He} {has} #{Grammar.with_article(d.name.downcase)}.")
          out << Grammar.fill(text, look.pronoun, "part" => part_word(e, part), "feature" => d.name.downcase)
        end
        lost.each { |p| out << Grammar.fill("{He} {is} missing {his} {part}.", look.pronoun, "part" => part_word(e, p)) }
        out
      end

      def equipment_sentences(e, look, cov)
        visible = cov.items.select(&:visible)
        return [] if visible.empty?

        max = policy("max_equipment").to_i
        worn = visible.reject(&:hand).sort_by { |w| -w.layer }
        placed = Set.new
        phrases = []
        worn.each do |w|
          next if placed.include?(w.item)

          placed << w.item
          under = w.under.reject { |u| placed.include?(u.item) }
          under.each { |u| placed << u.item }
          text = worn_text(w.item, w.look)
          text += " over #{Grammar.list(under.map { |u| worn_text(u.item, u.look) })}" unless under.empty?
          phrases << text
        end
        out = []
        extra = phrases.size > max ? phrases.size - max : 0
        phrases = phrases.first(max)
        phrases << "other things besides" if extra.positive?
        verb = e.is_a?(Vehicle) ? "{He} {is} fitted with" : "{He} wear{s}"
        out << Grammar.fill("#{verb} #{Grammar.list(phrases)}.", look.pronoun) unless phrases.empty?
        held = visible.select(&:hand).map { |w| worn_text(w.item, w.look) }
        out << Grammar.fill("{He} hold{s} #{Grammar.list(held)}.", look.pronoun) unless held.empty?
        out
      end

      def mode_of(e) = data_of(e)["m"] || proto_look(e)["mode"] || policy("description_mode")

      def custom_text(e)
        t = data_of(e)["d"] || proto_look(e)["description"]
        t = e.description if (t.nil? || t.to_s.empty?) && !e.description.to_s.empty?
        t.to_s.strip.empty? ? nil : t.to_s.strip
      end

      # -- full descriptions ---------------------------------------------------------------------------

      # `level` forces a perception (the Studio's preview of a dim room).
      def describe(e, observer, detail: :look, level: nil)
        return nil unless active? || @previewing

        level ||= perception(observer, e)
        return nil if level == :none

        sig = [:desc, detail, level, observer&.id, appearance_gen(observer || e), appearance_gen(e), worn_signature(e),
               condition_signature(e), @defs.version, persona_for(observer, e).key, light_sig(e), fx_desc_sig(e, observer), sheet?(e, observer, detail), rank_sig(e)]
        cached(e, observer, sig) { build_description(e, observer, detail, level) }
      end

      def light_sig(e)
        env = world&.environment
        room = e.room
        env && room ? [YamiMUD.best_effort("appearance: light") { env.light(room) }, YamiMUD.best_effort("appearance: weather") { env.weather(room) }] : nil
      end

      def build_description(e, observer, detail, level)
        look = cached_look(e)
        cov = cached_coverage(e)
        name = if level == :vague then Grammar.with_article(short(e, observer, vague: true))
               elsif observer then display_name(e, observer)
               else e.name
               end
        title = "{bwhite}#{Grammar.cap(name)}{x}"
        if level == :vague
          glimpse = effect_sentences(e, observer, look, detail, :vague) # (a glow or a hum even a shape gives off)
          return "#{title}\n#{Grammar.paragraph(["You can make out only #{Grammar.with_article(short(e, observer, vague: true))}."] + glimpse)}"
        end

        hidden = hidden_attrs(look, cov)
        if noun_hidden?(look, cov) && !(observer&.equal?(e)) # ("a masked figure": no "she" to give her away)
          look = look.dup
          look.pronoun = @defs.pronoun_set(e.is_a?(Vehicle) ? "it" : "they")
        end
        p = persona_for(observer, e)
        disguised = !p.instance.nil?
        mode = mode_of(e)
        sentences = []
        authored = disguised || persona(e, look, cov).instance ? nil : custom_text(e)
        if mode != "custom" || authored.nil?
          sentences.concat(generated(e, observer, look, cov, hidden, detail, name))
        end
        sentences.concat(features_and_marks(e, look, cov)) if mode == "custom" && authored
        sentences.concat(look.effects.map { |t| Grammar.fill(t, look.pronoun) })
        if (pd = persona(e, look, cov)).instance && observer && !observer.equal?(e) && !disguised
          what = pd.kind == "cover" ? "{His} face is hidden, but you know who it is" : "{He} {is} disguised, but you see through it"
          sentences << Grammar.fill("#{what}.", look.pronoun)
        end
        sentences.concat(equipment_sentences(e, look, cov))
        sentences.concat(rank_sentences(e, look, cov)) unless level == :vague
        sheet = sheet?(e, observer, detail)
        lines_fx = lines_layout? && !sheet && detail != :examine
        sentences.concat(effect_sentences(e, observer, look, detail, level)) unless detail == :examine || sheet || lines_fx
        sentences.concat(physical_conditions(e, look))
        sentences.concat(vehicle_sentences(e, observer, look)) if e.is_a?(Vehicle) || kind_of(e) == "mount"
        max = (look.template&.[]("max_length") || 1500).to_i
        body = Grammar.paragraph(sentences, max: max)
        return sheet_view(e, observer, look, cov, level, name, authored && mode == "custom" ? [authored, body] : [body, (authored if mode == "hybrid")]) if sheet
        parts = [title]
        if authored && mode == "custom"
          parts << authored
          parts << body unless body.empty?
        else
          parts << body unless body.empty?
          parts << authored if authored && mode == "hybrid"
        end
        parts.concat(effect_block(e, observer, look, level)) if lines_fx
        if detail == :examine
          lines = worn_lines(cov)
          parts << "Visible equipment:\n#{lines.join("\n")}" unless lines.empty?
          fx = lines_layout? ? effect_lines(e, observer, look, level).map(&:first) : effect_sentences(e, observer, look, detail, level)
          parts << "Effects:\n#{fx.map { |t| "  #{t}" }.join("\n")}" unless fx.empty?
        end
        parts.join("\n")
      end

      # (1.0.12) Under a description: a divider, then what the observer
      # perceives of its effects, a line each in its own colour (at most
      # max_effect_lines; 'examine' shows them all).
      def effect_block(e, observer, look, level)
        list = effect_lines(e, observer, look, level)
        return [] if list.empty?

        max = policy("max_effect_lines").to_i
        return [] if max.zero?

        f = observer.is_a?(Character) ? @engine.presentation.format_for(observer) : nil
        rule = f ? f.c(:dim, f.divider) : "{dim}#{'-' * 40}{x}"
        out = [rule] + list.first(max).map { |t, _, _| f ? f.wrap(t) : t }
        more = list.size - max
        out << "{dim}...and #{more} more (examine to see them all).{x}" if more.positive?
        out
      end

      # 1.0.0: a player who asked for detail (prefs detail detailed) sees
      # people laid out: a heading, the description, each effect they can
      # perceive on a line of its own in its colour, then what they can see
      # worn and held by slot, each item in the colour of its strongest
      # visible effect. Only what the prose would show: the same perception.
      def sheet?(e, observer, detail)
        detail == :look && observer.is_a?(Character) && !e.is_a?(Vehicle) &&
          Presentation::Prefs.get(@engine, observer, "detail") == "detailed"
      end

      def sheet_view(e, observer, look, cov, level, name, bodies)
        f = @engine.presentation.format_for(observer)
        parts = [f.header(Grammar.cap(name))]
        bodies.compact.reject(&:empty?).each { |b| parts << f.wrap(b) }
        seen = visible_effects(e, observer, level: level)
        fx = effect_lines(e, observer, look, level)
        unless fx.empty?
          parts << f.c(:dim, f.divider)
          fx.each { |t, _, _| parts << f.wrap(t) }
        end
        rows = sheet_rows(e, cov, seen)
        unless rows.empty?
          parts += ["", f.divider, f.subheader("Equipment"), f.table(rows)]
        end
        ranks = level == :vague ? [] : seen_ranks(e, cov)
        parts += ["", f.subheader("Ranks"), f.table(ranks.map { |t, i| [t.name, @engine.gear.rank_label(t, i["rank"])] })] unless ranks.empty?
        f.lines(*parts)
      end

      # -- equipment ranks (1.0.0: Gear::Ranks) ------------------------------------------------------

      def rank_sig(e)
        g = @engine.gear
        g.ranks_on? && Gear.holder?(e) && e.gear_state ? e.gear_state.ranks_sig.hash : nil
      end

      # The ranks an observer can tell, judged only by what they can see
      # (1.0.0 review): what the visible counted pieces add (armor under a
      # closed coat adds nothing; on an averaged track it still counts
      # among the pieces, as a zero), or the best visible weapon (a
      # concealed one is not). Never more than the holder's own score. [[track, {"rank", "score", "full"}]], ranked tracks
      # only; "full": the seen rank is the holder's own.
      def seen_ranks(e, cov)
        g = @engine.gear
        return [] unless g.ranks_on? && Gear.holder?(e)

        shown = cov.items.select(&:visible).to_set { |w| w.item.id }
        g.ranks(e).filter_map do |tid, i|
          t = g.defs.rank(tid) or next
          next unless i["rank"]

          score = if t["measures"] == "weapon"
                    Array(i["weapons"]).select { |w| shown.include?(w["item"]) }.map { |w| w["score"] }.max || 0.0
                  else
                    # (a hidden piece counts as nothing, not as absent: hiding
                    # the weak pieces of an averaged track can't raise it)
                    all = Array(i["items"])
                    sum = all.sum { |x| shown.include?(x["item"]) ? x["adds"] : 0.0 }
                    g.rank_round(t["aggregate"] == "average" && !all.empty? ? sum / all.size : sum)
                  end
          r = g.rank_for(t, score) or next
          [t, { "rank" => r["id"], "score" => score, "full" => r["id"] == i["rank"] }]
        end
      end

      # A seen rank's words ("look"), in the description.
      def rank_sentences(e, look, cov)
        seen_ranks(e, cov).filter_map do |t, i|
          r = @engine.gear.rank_def(t, i["rank"])
          r && r["look"] ? Grammar.fill(r["look"], look.pronoun) : nil
        end
      end

      def sheet_rows(e, cov, seen)
        g = @engine.gear
        worn = g.enabled? ? g.worn_items(e) : {}
        top = seen.select { |a, _| a.item }.sort_by { |a, _| -(a.defn["priority"] || 0) }
        order = g.enabled? ? g.slot_keys(e).keys : []
        rank = ->(w) { k = Array(worn[w.item]).first; [order.index(k) || order.size, w.hand ? 1 : 0, -w.layer] } # (head to foot, as slots are declared)
        cov.items.select(&:visible).sort_by(&rank).map do |w|
          keys = Array(worn[w.item])
          slot = keys.empty? ? (w.hand ? "held" : layer_name(w.layer)) : g.slot_name(keys.first)
          a = top.find { |x, _| x.item.equal?(w.item) }&.first
          label = Grammar.cap(item_noun(w.item))
          label = paint(label, colors_of(a).last.first, "full") if a
          [Grammar.cap(slot.to_s), label]
        end
      end

      def generated(e, observer, look, cov, hidden, detail, name)
        out = []
        with = section_phrases(look, hidden, "lead")
        skip = with.map(&:first)
        np = short_lead(e, look, cov, hidden, skip)
        known = observer && !observer.equal?(e) && name !~ /\A(?:a|an|the|some)\s/i && name != "someone"
        # (1.0.12) a creature told by its own description, with nothing of
        # its look set, is not "a person" first ("A bulwark hound / You see
        # a person. / A heavy-shouldered war hound...")
        return out if !e.is_a?(Character) && np.to_s.match?(/\A(?:person|figure|creature)\z/) && with.empty? &&
                      section_phrases(look, hidden, "body").empty? && !e.description.to_s.strip.empty?

        lead = if observer&.equal?(e) then "Others see #{Grammar.with_article(np)}"
               elsif known then "#{name} is #{Grammar.with_article(np)}"
               else "You see #{Grammar.with_article(np)}"
               end
        lead += " with #{Grammar.list(with.map(&:last))}" unless with.empty?
        if (tl = look.template&.[]("lead"))
          lead = Grammar.fill(tl, look.pronoun, visible_vars(look, hidden).merge("short" => Grammar.with_article(np),
                                                                                   "with" => Grammar.list(with.map(&:last)), "name" => name))
        end
        out << "#{lead}."
        body = section_phrases(look, hidden, "body").map(&:last)
        out << Grammar.fill("{He} {has} #{Grammar.list(body)}.", look.pronoun) unless body.empty?
        out.concat(features_and_marks(e, look, cov))
        out.concat(sentence_section(look, hidden, "detail"))
        if detail == :examine && !look.concealed.include?("voice") && look.disguises.none? { |i| Array(i[:def]["conceals"]).include?("voice") }
          if look.voice
            out << Grammar.fill("{His} voice is #{look.voice}.", look.pronoun)
          else
            out.concat(sentence_section(look, hidden, "voice"))
          end
        end
        out
      end

      def features_and_marks(e, look, cov) = feature_sentences(e, look, cov) + mark_sentences(e, look, cov)

      # The lead noun phrase: like the short description, but leaving out
      # what the "with ..." list says ("a tall, broad-shouldered man with
      # silver hair", not "a silver-haired man with silver hair").
      def short_lead(e, look, cov, hidden, skip_groups)
        tmpl = look.template
        return short(e) if tmpl.nil?

        noun = noun_hidden?(look, cov) ? tmpl["unknown_noun"] || "figure" : noun_of(look) || tmpl["unknown_noun"] || "figure"
        words = tmpl["attrs"].select { |aid, s| s["short_rank"] && !hidden.include?(aid) && !skip_groups.include?(s["group"]) }
                             .sort_by { |aid, s| [s["short_rank"], aid] }
                             .filter_map { |aid, spec| short_word(spec, look.attrs[aid]) }
        words = words.first(tmpl["max_adjectives"] || 2) + (cov.adjectives + look.adjectives).uniq.first(1)
        [Grammar.adjectives(words), noun].reject(&:empty?).join(" ")
      end

      def worn_lines(cov)
        cov.items.select(&:visible).sort_by { |w| [w.hand ? 1 : 0, -w.layer] }.map do |w|
          where = w.hand ? "held" : layer_name(w.layer)
          format("  %-14s %s", "<#{where}>", worn_text(w.item, w.look))
        end
      end

      # Vehicles and mounts: weapons, who is aboard (as the enclosure lets
      # the observer see).
      def vehicle_sentences(v, observer, look)
        vs = @engine.vehicles
        return [] unless vs.enabled? && vs.controllable?(v)

        out = []
        if v.is_a?(Vehicle)
          weapons = YamiMUD.best_effort("appearance: weapons") { vs.weapon_items(v) } || []
          out << Grammar.fill("{He} mount{s} #{Grammar.list(weapons.map { |i| Grammar.with_article(i.name.sub(/\A(?:a|an|the)\s+/i, '')) })}.", look.pronoun) unless weapons.empty?
        end
        riders = (YamiMUD.best_effort("appearance: occupants") { vs.occupants_by_position(v) } || {}).values.flatten
        riders = riders.reject { |o| vs.inside?(o, v) } if vs.respond_to?(:inside?)
        seen = riders.filter_map do |o|
          next "you" if o.equal?(observer)
          next nil unless observer.nil? || perceives?(observer, o)

          display_name(o, observer)
        end
        unless seen.empty?
          verb = kind_of(v) == "mount" ? "riding {him}" : "aboard"
          out << Grammar.fill("#{Grammar.cap(Grammar.list(seen))} #{seen.size == 1 && seen.first != 'you' ? 'is' : 'are'} #{verb}.", look.pronoun)
        end
        out
      end

      # -- room listing ------------------------------------------------------------------------

      def room_line(e, observer)
        level = perception(observer, e)
        return nil if level == :none

        name = display_name(e, observer)
        fx = effects_on? && level == :full ? room_phrase(e, observer, level) : nil
        "#{Grammar.cap(name)} is here#{fx ? ", #{fx}" : ''}."
      end

      # An item looked at: its look, for anyone (items keep no secrets of
      # their own; worn items others can't see are never listed).
      RARITY_COLORS = { "common" => "white", "uncommon" => "bgreen", "rare" => "bblue", "epic" => "bmagenta",
                        "legendary" => "byellow", "mythic" => "bred" }.freeze

      # (1.0.12) The badges under an item's name: its rarity, its
      # ascension, the levels of its other enhancements ("[Epic]
      # [Ascension III] [Refinement 15]"). Words in colour, never colour alone.
      def item_badges(item)
        g = @engine.gear
        return nil unless g&.enabled? && g.gear?(item)

        tags = []
        v = YamiMUD.best_effort("badges: view") { g.view(item) }
        if (r = v&.rarity)
          id = (r["id"] || r.id).to_s
          tags << "{#{r['color'] || RARITY_COLORS[id] || 'white'}}[#{(r['name'] || id).to_s.capitalize}]{x}" unless id == "common"
        end
        asc = YamiMUD.best_effort("badges: ascension") { g.item_ascension(item) } || {}
        asc.each_value { |x| tags << "{#ff8a3d}[#{x['name']}]{x}" }
        (Gear::ItemData.get(item)["enh"] || {}).each do |tid, lvl|
          next if asc.key?(tid) || lvl.to_i <= 0

          d = YamiMUD.best_effort("badges: track") { g.defs.enhancement(tid) }
          tags << "{bcyan}[#{(d&.name || tid.to_s.capitalize)} #{lvl}]{x}"
        end
        socks = Array(Gear::ItemData.get(item)["sock"])
        tags << "{bred}[#{socks.size == 1 ? Grammar.cap(socks.first.dig('item', 'name').to_s.sub(/\A(?:a|an|the)\s+/i, '')) : "#{socks.size} gems"}]{x}" unless socks.empty?
        tags.empty? ? nil : tags.join(" ")
      end

      def item_lines(item, viewer = nil)
        look = item_look(item)
        fx = item_effect_lines(item, viewer, paint: true)
        if lines_layout? && !fx.empty?
          f = viewer.is_a?(Character) ? @engine.presentation.format_for(viewer) : nil
          fx = [f ? f.divider : "{dim}#{'-' * 40}{x}", *fx].reject(&:empty?)
        end
        return fx if look.empty?

        lines = []
        lines << "It is #{Grammar.list(look['colors'].first(2))}." if look["colors"].is_a?(Array) && !look["colors"].empty?
        lines << "It is made of #{look['material']}." if look["material"]
        lines << "It can be worn open or closed (it is #{closed?(item, look) ? 'closed' : 'open'})." if look["closable"]
        lines << "Worn, it is #{layer_name(look.key?('layer') ? layer_number(look['layer']) : 1)}." if look.key?("layer")
        lines + fx
      end

      # What a description's text depends on from effects: the wearer's
      # effects in force, and how this observer wants them shown.
      def fx_desc_sig(e, observer)
        return nil unless effects_on?

        list = wearer_effects(e)
        [list.object_id, observer ? fx_mode(observer) : nil, fx_uses[:states] && list.any? { |a| state_bound?(a.defn) } ? entity_states(e) : nil,
         observer && Gear.holder?(e) ? sense_sig(observer) : nil,
         observer && fx_uses[:observer] ? observer.instance_variable_get(:@flags).hash : nil] # (effects only some observers see)
      end

      def sense_sig(o) = o.respond_to?(:flags) ? o.flags.to_a.grep(/\Asense_|\Adeaf\z/).sort.hash : nil
    end
  end
end
