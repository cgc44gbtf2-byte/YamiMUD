# frozen_string_literal: true

module YamiMUD
  # Resolves player target specs against entity lists:
  #   "sword", "2.sword" (second match), "all", "all.sword"
  module Targeting
    module_function

    def parse(spec)
      s = spec.to_s.strip.downcase
      return [:all, nil] if s == "all"

      if (m = s.match(/\Aall\.(.+)\z/))
        [:all, m[1]]
      elsif (m = s.match(/\A(\d{1,7})\.(.+)\z/)) # (a longer number names nothing)
        [m[1].to_i, m[2]]
      else
        [1, s]
      end
    end

    def find(list, spec)
      n, word = parse(spec)
      return nil if n == :all || n < 1 || word.to_s.empty?

      list.select { |e| e.matches?(word) }[n - 1]
    end

    def find_all(list, spec)
      n, word = parse(spec)
      if n == :all
        word ? list.select { |e| e.matches?(word) } : list.dup
      else
        [find(list, spec)].compact
      end
    end
  end
end
