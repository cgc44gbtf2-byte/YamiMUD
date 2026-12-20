# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Text rendering: texts, colours, display modes, sentences, tags.
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # -- text --------------------------------------------------------------------------------------

      # The viewer's display preference: full, simple, color, text, off.
      # A client without colour gets words for colour-only indicators.
      def fx_mode(viewer)
        m = (viewer.respond_to?(:appearance_data?) && viewer.appearance_data? && viewer.appearance_data.dig("fx", "mode")) || policy("effect_display") || "full"
        sess = viewer.respond_to?(:session) ? viewer.session : nil
        m = "simple" if m == "color" && sess && sess.respond_to?(:color) && !sess.color
        m
      end

      def colors_of(a)
        cu = a.custom || {}
        st = cu["style"] && (a.defn["styles"] || {})[cu["style"]]
        stage = a.intensity ? stage_texts(a.defn, a.intensity) : nil
        names = Array(cu["colors"]).empty? ? Array(st&.[]("colors") || stage&.[]("colors") || a.defn["colors"]) : Array(cu["colors"])
        pal = policy("palette") || {}
        codes = names.each_with_index.map { |n, i| pal[n] || Array(a.defn["ansi"])[i] || Array(a.defn["ansi"]).first }
        [names, codes]
      end

      def paint(word, code, mode, style = [])
        return word.to_s if word.to_s.empty? || code.nil? || %w[text simple].include?(mode)

        "{#{code}}#{style.map { |s| "{#{s}}" }.join}#{word}{x}"
      end

      # One of an effect's texts, filled: colours, the item, pronouns.
      def fx_text(a, key, mode: "full", pronoun: nil, owner_ref: nil)
        d = a.defn
        cu = a.custom || {}
        st = cu["style"] && (d["styles"] || {})[cu["style"]]
        body = %w[text detail worn].include?(key)
        tpl = (body && cu["text"] && d.dig("customize", "text")) ? cu["text"] : nil
        tpl ||= st&.[](key)
        # (0.25.0: what it is doing, a missing or damaged point, its intensity)
        tpl ||= d.dig("state_text", a.state) if body && a.state
        tpl ||= d["missing"] if body && a.part_state == :missing
        tpl ||= d["damaged"] if body && a.part_state == :damaged
        tpl ||= stage_texts(d, a.intensity)&.[](key) if a.intensity
        tpl ||= d[key]
        tpl ||= @defs.effect_category(d["category"])&.[](key) if key == "short"
        return nil if tpl.nil? || tpl.to_s.strip.empty?

        names, codes = colors_of(a)
        style = Array(d["style"])
        vars = { "color" => paint(names[0], codes[0], mode, style), "color2" => paint(names[1] || names[0], codes[1] || codes[0], mode, style),
                 "item" => item_noun(a.item), "item_a" => a.item ? Grammar.with_article(item_noun(a.item)) : "",
                 "owner" => owner_ref.to_s, "part" => a.part.to_s.tr("_", " "), "intensity" => a.intensity.to_s }
        vars["Color"] = Grammar.cap(vars["color"])
        Grammar.fill(tpl, pronoun || @defs.pronoun_set("it"), vars).strip
      end

      def item_noun(item)
        return "" unless item

        n = (item_look(item)["name"] || item.name).to_s
        n.sub(/\A(?:a|an|the|some)\s+/i, "")
      end

      # Sentences for a description of `e` seen by `observer`: the effects
      # they can perceive, at most max_effect_sentences (two joined with
      # "while"), the rest summed up; examining lists them all.
      def effect_sentences(e, observer, look, detail, level)
        mode = observer ? fx_mode(observer) : "full"
        return [] if mode == "off"

        seen = visible_effects(e, observer, level: level).sort_by { |a, _| [-(a.defn["priority"] || 0), a.item ? 1 : 0] }
        return [] if seen.empty?

        p = look.pronoun
        texts = seen.filter_map do |a, how|
          case how
          when :sound then fx_text(a, "sound", mode: mode, pronoun: p)
          when :covered then fx_text(a, "covered", mode: mode, pronoun: p)
          when :concealed then fx_text(a, "concealed", mode: mode, pronoun: p)
          when :vague then fx_text(a, "vague", mode: mode, pronoun: p)
          else
            mode == "simple" ? simple_phrase(a, p, mode) : (fx_text(a, "worn", mode: mode, pronoun: p) || fx_text(a, "text", mode: mode, pronoun: p))
          end
        end.uniq.map { |t| t.match?(/[.!?]\s*(\{[^}]*\})*\z/) ? t : "#{t}." } # (fragments end as sentences)
        return [] if texts.empty?

        if mode == "color"
          dots = seen.map { |a, _| names, codes = colors_of(a); paint("*", codes[0], "full") + names[0].to_s }.uniq
          return [Grammar.fill("{His} equipment shows #{Grammar.list(dots)}.", p)]
        end
        if detail == :examine
          return texts.map { |t| Grammar.cap(t) }
        end

        max = policy("max_effect_sentences").to_i
        return [] if max.zero?

        shown = texts.first(max)
        out = if shown.size >= 2 && max >= 2
                [shown[0].sub(/[.!]\s*\z/, "") + ", while " + shown[1].sub(/\A(\{[^}]*\})*([A-Z])/) { "#{Regexp.last_match(1)}#{Regexp.last_match(2).downcase}" }] + shown.drop(2)
              else shown
              end
        out << Grammar.fill("Other effects play about {his} equipment.", p) if texts.size > max
        out
      end

      # (1.0.12) A whole effect line in the effect's colour (its colour
      # words keep theirs): "lines" layout, a colour display.
      def line_paint(t, a, mode, how = :full)
        return t if t.nil? || t.to_s.empty? || %w[text simple].include?(mode)

        code = how == :full ? colors_of(a).last.first : "dim"
        return t unless code

        "{#{code}}#{t.to_s.gsub('{x}', "{x}{#{code}}")}{x}"
      end

      def lines_layout? = policy("effect_layout").to_s != "prose"

      # (1.0.12) What a person is known by in a room: an effect they chose
      # or earned for themselves (a halo, glowing eyes) before one that
      # comes on its own (an aura from their gear, their gear's rank); then
      # the higher priority; then of the person before about them before
      # their gear.
      def signature_effect(list)
        list.max_by do |x|
          # (derived: on its own, or from something else, "rank:weapon",
          # "resonance:ascendance"; chosen: applied to the person themselves)
          derived = x.defn["auto"] || (!Array(x.sources).empty? && Array(x.sources).all? { |src| src.to_s.include?(":") })
          [derived ? 0 : 1, x.defn["priority"] || 0, x.item.nil? ? (x.defn["scope"].to_s == "entity" ? 2 : 1) : 0]
        end
      end

      # The effects of `e` an observer perceives, each its own sentence in
      # its own colour, strongest first: [[text, effect, how]].
      def effect_lines(e, observer, look, level)
        mode = observer ? fx_mode(observer) : "full"
        return [] if mode == "off"

        seen = visible_effects(e, observer, level: level).sort_by { |a, _| [-(a.defn["priority"] || 0), a.item ? 1 : 0] }
        p = look.pronoun
        done = {}
        seen.filter_map do |a, how|
          t = case how
              when :sound then fx_text(a, "sound", mode: mode, pronoun: p)
              when :covered then fx_text(a, "covered", mode: mode, pronoun: p)
              when :concealed then fx_text(a, "concealed", mode: mode, pronoun: p)
              when :vague then fx_text(a, "vague", mode: mode, pronoun: p)
              else
                mode == "simple" ? simple_phrase(a, p, mode) : (fx_text(a, "worn", mode: mode, pronoun: p) || fx_text(a, "text", mode: mode, pronoun: p))
              end
          next unless t

          t = Grammar.cap(t.match?(/[.!?]\s*(\{[^}]*\})*\z/) ? t : "#{t}.")
          key = ANSI.strip(t)
          next if done[key]

          done[key] = true
          [line_paint(t, a, mode, how), a, how]
        end
      end

      # The colour a person's line in a room takes: their strongest effect
      # they show fully (nil: none).
      def lead_color(e, observer, level)
        return nil if %w[off text simple].include?(fx_mode(observer))

        list = visible_effects(e, observer, level: level).select { |_, how| how == :full }.map(&:first)
        a = signature_effect(list.select { |x| x.defn["room"] }) || list.max_by { |x| x.defn["priority"] || 0 }
        a && colors_of(a).last.first
      end

      def simple_phrase(a, p, mode)
        s = fx_text(a, "short", mode: mode, pronoun: p) or return fx_text(a, "text", mode: mode, pronoun: p)
        a.item ? "#{Grammar.fill('{His}', p)} #{item_noun(a.item)} is #{s}" : Grammar.fill("{He} {is} #{s}", p)
      end

      # The room line's phrase ("Aria is here, wreathed in a golden aura."):
      # a wearer's projected effect, else the first visible item effect with
      # a room text.
      def room_phrase(e, observer, level)
        mode = fx_mode(observer)
        return nil if mode == "off"

        seen = visible_effects(e, observer, level: level).select { |_, how| how == :full }
        # (1.0.12) what is most their own first: an effect of the person
        # (a halo), then one about them (an aura), then their gear's
        a = signature_effect(seen.map(&:first).select { |x| x.defn["room"] })
        a && fx_text(a, "room", mode: mode == "color" ? "full" : mode, pronoun: look_pronoun(e))
      end

      def look_pronoun(e) = cached_look(e).pronoun

      # "Aria's" or "the masked figure's": as this observer knows the owner.
      def owner_word(holder, observer) = possessive_word(display_name(holder, observer))

      # The brief tag for listings ("(wreathed in crimson flame)"): what
      # the viewer fully perceives of the item, through the same rule.
      def item_tag(item, viewer)
        return nil unless effects_on?

        mode = fx_mode(viewer)
        return nil if mode == "off"

        list = visible_item_effects(item, viewer).filter_map { |a, how| how == :full ? a : nil }
        return nil if list.empty?

        if mode == "color"
          return list.map { |a| _, codes = colors_of(a); paint("*", codes[0], "full") + colors_of(a).first.first.to_s }.uniq.join(" ")
        end

        words = list.filter_map { |a| fx_text(a, "short", mode: mode) }.uniq.first(2)
        words.empty? ? nil : Grammar.list(words)
      end

      # Lines for looking at an item itself: detailed texts of what the
      # viewer perceives, a sound or a vague glimpse otherwise.
      def item_effect_lines(item, viewer, paint: false)
        return [] unless effects_on?

        mode = viewer ? fx_mode(viewer) : "full"
        return [] if mode == "off"

        it = @defs.pronoun_set("it")
        visible_item_effects(item, viewer).filter_map do |a, how|
          t = case how
              when :sound then fx_text(a, "sound", mode: mode, pronoun: it)
              when :vague then fx_text(a, "vague", mode: mode, pronoun: it)
              when :covered then fx_text(a, "covered", mode: mode, pronoun: it)
              when :concealed then fx_text(a, "concealed", mode: mode, pronoun: it)
              else fx_text(a, "detail", mode: mode, pronoun: it) || fx_text(a, "text", mode: mode, pronoun: it)
              end
          t && (paint && lines_layout? ? line_paint(Grammar.cap(t), a, mode, how) : Grammar.cap(t))
        end
      end
    end
  end
end
