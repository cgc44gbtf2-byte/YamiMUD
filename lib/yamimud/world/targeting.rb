# frozen_string_literal: true

module YamiMUD
  # Resolves player target specs against entity lists:
  #   "sword", "2.sword" (second match), "all", "all.sword",
  #   "@4f0c2b91d3aa" (exactly one thing: WebUI::Reference)
  module Targeting
    module_function

    # The actor a command runs for: people are matched by what they see of
    # them (Appearance: a stranger by their looks, an acquaintance by the
    # name they know, nobody by a name they haven't learned).
    def as(viewer)
      was = Thread.current[:yamimud_viewer]
      Thread.current[:yamimud_viewer] = viewer
      yield
    ensure
      Thread.current[:yamimud_viewer] = was
    end

    def viewer = Thread.current[:yamimud_viewer]

    def match?(e, word, viewer = self.viewer)
      # (an exact reference, as a client was given: WebUI::Reference)
      return WebUI::Reference.match?(viewer, e, word) if word.start_with?("@")

      app = viewer && viewer.world&.appearance
      return e.matches?(word) unless app&.active? && (e.is_a?(Actor) || e.is_a?(Vehicle))

      app.matches_for?(e, viewer, word)
    end

    # Whether the viewer perceives a person or vehicle at all ("all" means
    # everything they can see).
    def visible?(e, viewer = self.viewer)
      app = viewer && viewer.world&.appearance
      return true unless app&.active? && (e.is_a?(Actor) || e.is_a?(Vehicle)) && !e.equal?(viewer)

      app.perceives?(viewer, e)
    end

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

      list.select { |e| match?(e, word) }[n - 1]
    end

    def find_all(list, spec)
      n, word = parse(spec)
      if n == :all
        word ? list.select { |e| match?(e, word) } : list.select { |e| visible?(e) }
      else
        [find(list, spec)].compact
      end
    end
  end
end
