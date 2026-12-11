# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Protocol integration: what GMCP carries, as the text does.
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # GMCP: what this observer perceives, nothing else (no ids, no
      # hidden or covered effects' own texts).
      def effects_payload(e, observer, level)
        mode = fx_mode(observer)
        visible_effects(e, observer, level: level).filter_map do |a, how|
          text = case how
                 when :sound then fx_text(a, "sound", mode: "text", pronoun: look_pronoun(e))
                 when :covered then fx_text(a, "covered", mode: "text", pronoun: look_pronoun(e))
                 when :concealed then fx_text(a, "concealed", mode: "text", pronoun: look_pronoun(e))
                 when :vague then fx_text(a, "vague", mode: "text", pronoun: look_pronoun(e))
                 else fx_text(a, "worn", mode: "text", pronoun: look_pronoun(e)) || fx_text(a, "text", mode: "text", pronoun: look_pronoun(e))
                 end
          next unless text

          names, = colors_of(a)
          out = { "category" => a.defn["category"], "perceived" => how.to_s, "text" => Grammar.cap(ANSI.strip(text)) }
          out["name"] = a.defn.name if how == :full
          out["colors"] = names if how == :full && mode != "off"
          out["item"] = ANSI.strip(worn_text(a.item)) if how == :full && a.item
          # (0.25.0: how strong, where on the body or the machine, and
          # whether it is the entity's own or its equipment's; only when
          # fully seen, never a source's id)
          if how == :full
            out["intensity"] = a.intensity if a.intensity && a.intensity > 1
            out["part"] = a.part.to_s.tr("_", " ") if a.part && a.part_state != :missing
            out["on"] = a.item ? "equipment" : "self"
          end
          out
        end
      end

      # Scores an observer may see: their own entity's, or those of what
      # they own (mounts, companions, vehicles), unless a score is hidden.
      def scores_payload(e, observer)
        return {} unless effects_on? && fx_uses[:scores] && owns?(observer, e)

        entity_scores(e).reject { |sid, _| @defs.score(sid)&.[]("visible") == false }
                        .transform_values { |i| i.slice("points", "thresholds") }
      end
    end
  end
end
