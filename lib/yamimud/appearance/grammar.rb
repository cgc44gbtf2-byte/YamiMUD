# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Small, predictable English helpers for generated descriptions: articles,
    # lists, pronoun tokens with verb agreement, capitals, tidying and length
    # limits. Pure functions; no game state.
    #
    # Pronoun tokens in description text: {he} {him} {his} {himself} (and
    # capitalised {He} {His} ...), with verbs that agree: {is} {has} {was}
    # {does}, and {s}/{es} after a verb ("{He} wear{s}" → "she wears",
    # "they wear").
    module Grammar
      module_function

      SILENT_H = %w[honest honor honour hour heir herb].freeze
      YOU_SOUND = /\A(?:uni|use|usu|ura|eu|ewe|one\b|once\b|u[bcfhjkqrst][aeiou])/i

      def article(phrase)
        w = phrase.to_s.strip
        return "" if w.empty?

        first = w.downcase.split(/[\s,-]/).first.to_s
        vowel = if SILENT_H.any? { |h| first.start_with?(h) } then true
                elsif first.match?(YOU_SOUND) then false
                elsif first.match?(/\A[aeiou]/) then true
                elsif first.match?(/\A[aefhilmnorsx]\z/) then true # a letter read alone: "an X-shaped scar"
                else false
                end
        vowel ? "an" : "a"
      end

      def with_article(phrase)
        w = phrase.to_s.strip
        return w if w.empty? || w.match?(/\A(?:a|an|the|some|his|her|their|its|your|my|one|two|three|several|many)\s/i)

        "#{article(w)} #{w}"
      end

      # "a", "a and b", "a, b and c" (oxford: "a, b, and c").
      def list(items, conj: "and", oxford: true)
        items = items.map(&:to_s).reject { |x| x.strip.empty? }
        case items.size
        when 0 then ""
        when 1 then items[0]
        when 2 then "#{items[0]} #{conj} #{items[1]}"
        else "#{items[0..-2].join(', ')}#{oxford ? ',' : ''} #{conj} #{items[-1]}"
        end
      end

      # Sentences start with a capital, after any colour codes.
      def cap(text) = text.to_s.sub(/\A((?:\{[a-z#0-9]+\})*\s*)([a-z])/) { "#{Regexp.last_match(1)}#{Regexp.last_match(2).upcase}" }

      VERBS = { "is" => %w[is are], "has" => %w[has have], "was" => %w[was were], "does" => %w[does do],
                "s" => ["s", ""], "es" => ["es", ""] }.freeze

      # Fills pronoun and verb tokens, then {key} from vars (unknown tokens
      # are left out). `p` is a pronoun set (Registry::PRONOUNS).
      def fill(text, p, vars = {})
        plural = p["plural"]
        text.to_s.gsub(/\{([A-Za-z_][A-Za-z0-9_]*)\}/) do
          tok = Regexp.last_match(1)
          low = tok.downcase
          val = if %w[he him his himself].include?(low) then p[low]
                elsif VERBS.key?(low) then VERBS[low][plural ? 1 : 0]
                elsif vars.key?(low) then vars[low].to_s
                elsif vars.key?(tok) then vars[tok].to_s
                elsif tok.match?(/\A[a-z]+\z/) && !COLOR_WORDS.include?(tok) then ""
                else next "{#{tok}}" # (colour codes stay)
                end
          tok.match?(/\A[A-Z]/) ? cap(val) : val
        end
      end

      COLOR_WORDS = %w[x red green yellow blue magenta cyan white black dim bold bred bgreen byellow bblue bmagenta bcyan
                       bwhite bblack underline italic reset].freeze

      # Joins sentences, tidies spacing and punctuation, drops empty and
      # repeated sentences, and keeps within `max` characters (at a sentence
      # end, never mid-word).
      def paragraph(sentences, max: nil)
        seen = {}
        out = []
        sentences.each do |s|
          t = tidy(s)
          next if t.empty?

          key = t.downcase.gsub(/[^a-z0-9]+/, " ").strip
          next if seen[key]

          seen[key] = true
          out << t
        end
        text = out.join(" ")
        return text if max.nil? || text.length <= max

        kept = []
        len = 0
        out.each do |s|
          break if len + s.length + (kept.empty? ? 0 : 1) > max

          kept << s
          len += s.length + 1
        end
        kept.empty? ? "#{text[0, max - 1].sub(/\s+\S*\z/, '')}..." : kept.join(" ")
      end

      def tidy(s)
        t = s.to_s.gsub(/[ \t]+/, " ").gsub(/\s+([,.;:!?])/, '\1').gsub(/,(?=[^\s])/, ", ").gsub(/,\s*,/, ",")
        t = t.gsub(/\b(with|and|of|in|over)\s*([.,;])/, '\2').gsub(/,\s*\./, ".").strip
        return "" if t.empty? || t.match?(/\A[\s.,;:!?]*\z/)

        t = cap(t)
        t.match?(/[.!?]["')]?\z|\{x\}\z/) ? t : "#{t}."
      end

      # Adjectives before a noun: "tall, silver-haired".
      def adjectives(list) = list.map(&:to_s).reject(&:empty?).uniq.join(", ")

      # "tall" from a number and its bands ([[upper limit, word], ...]).
      def band(value, bands)
        v = value.to_f
        Array(bands).each { |limit, word| return word if v <= limit.to_f }
        nil
      end
    end
  end
end
