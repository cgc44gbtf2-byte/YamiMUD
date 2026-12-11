# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Movement and action flourishes (0.25.0): an effect's `move` phrase
    # added to arrival and departure lines ("Varek arrives from the north,
    # trailing crimson embers."), and `actions` lines on what an entity
    # does (a combat action by its id, a vehicle's mode, power or state, a
    # summoning or dismissal). Words only: no trail is left in the world;
    # anything lasting belongs to the system that owns it. Each is shown
    # to whoever perceives the effect, and rate-limited per entity.
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # Whether anything moves with a phrase (cached per definitions).
      def motion_used?
        return @motion_used[1] if @motion_used && @motion_used[0] == @defs.version

        @motion_used = [@defs.version, @defs.all(:effect).values.any? { |d| d["move"] }]
        @motion_used[1]
      end

      def actions_used?
        return @actions_used[1] if @actions_used && @actions_used[0] == @defs.version

        @actions_used = [@defs.version, @defs.all(:effect).values.any? { |d| d["actions"] || d["summon"] || d["dismiss"] }]
        @actions_used[1]
      end

      # Called as an entity starts to move: nil (nothing to add, or too
      # soon since the last time), else a proc giving each observer's line:
      # the base line with the first effect they fully perceive that has a
      # `move` phrase.
      def motion_flourish(e)
        return nil unless effects_on? && motion_used?

        now = wall_now
        gap = policy("movement_flourish").to_f
        last = e.instance_variable_get(:@fx_move_flourish)
        return nil if gap.positive? && last && now - last < gap
        return nil unless wearer_effects(e).any? { |a| a.defn["move"] }

        e.instance_variable_set(:@fx_move_flourish, now)
        lambda do |observer, text|
          next text if observer.equal?(e) || fx_mode(observer) == "off"

          a = visible_effects(e, observer).find { |x, how| how == :full && x.defn["move"] }&.first or next text
          phrase = fx_text(a, "move", mode: fx_mode(observer) == "color" ? "full" : fx_mode(observer), pronoun: look_pronoun(e))
          phrase ? with_phrase(text, phrase) : text
        end
      end

      # "X arrives from the north." + "trailing embers" =>
      # "X arrives from the north, trailing embers."
      def with_phrase(text, phrase)
        m = text.match(/([.!])((?:\{[^}]*\})*)\s*\z/) or return "#{text} #{Grammar.cap(phrase)}."
        "#{m.pre_match}, #{phrase}#{m[1]}#{m[2]}"
      end

      # An entity did something (`name`: a combat action's id, mode_<id>,
      # power_on, power_off, state_<id>, summon, dismiss, or a pack's own):
      # each effect with a line for it says so to those who see it, at most
      # once per action_flourish seconds per entity and action.
      def effect_action(e, name)
        return [] unless effects_on? && actions_used? && e && e.respond_to?(:room) && e.room

        name = name.to_s
        e.instance_variable_set(:@fx_last_action, [{ "summon" => "summoned", "dismiss" => "dismissed" }[name] || name, wall_now])
        gap = policy("action_flourish").to_f
        last = e.instance_variable_get(:@fx_action_times)&.[](name)
        return [] if gap.positive? && last && wall_now - last < gap

        list = wearer_effects(e).select { |a| a.defn.dig("actions", name) || (%w[summon dismiss].include?(name) && a.defn[name]) }
        return [] if list.empty?

        (e.instance_variable_get(:@fx_action_times) || e.instance_variable_set(:@fx_action_times, {}))[name] = wall_now
        said = []
        e.room.contents.each do |o|
          next unless o.is_a?(Character)
          next if fx_mode(o) == "off"

          seen = o.equal?(e) ? list.map { |a| [a, :full] } : visible_effects(e, o).select { |x, how| how == :full && list.any? { |l| l.key == x.key } }
          seen.each do |a, _|
            tpl = a.defn.dig("actions", name) || a.defn[name]
            own = o.equal?(e)
            next if own && !a.item # (others see "her eyes flare"; she knows what she did)

            t = Grammar.fill(tpl, own ? @defs.pronoun_set("it") : look_pronoun(e), fx_vars(a, fx_mode(o), own ? "your" : owner_word(e, o)))
            o.send_text(Grammar.cap(t))
            said << [o, a.id]
          end
        end
        said
      end

      # The placeholders of an effect's text, for lines filled outside
      # fx_text.
      def fx_vars(a, mode, owner_ref)
        names, codes = colors_of(a)
        style = Array(a.defn["style"])
        v = { "color" => paint(names[0], codes[0], mode, style), "color2" => paint(names[1] || names[0], codes[1] || codes[0], mode, style),
              "item" => item_noun(a.item), "owner" => owner_ref.to_s, "part" => a.part.to_s.tr("_", " ") }
        v["Color"] = Grammar.cap(v["color"])
        v
      end

      # Movement and actions noticed (subscribed in System#start).
      def fx_moved(e)
        e.instance_variable_set(:@fx_moved_at, wall_now) if e
      end
    end
  end
end
