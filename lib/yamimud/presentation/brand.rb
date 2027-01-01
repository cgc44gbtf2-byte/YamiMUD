# frozen_string_literal: true

module YamiMUD
  module Presentation
    # The engine's logo in text, for a game that goes by the engine's name: in
    # the greeting and at the head of `who` and `wizlist`. A game with a name
    # of its own has its own name there and no logo.
    #
    # Only ASCII: what a client can show is not known yet when it connects.
    module Brand
      RUBY = "{#ff3b57}"
      GEM = [' __ ____ __', '/_//____\\\\_\\', '\\ \\\\    // /', ' \\ \\\\  // /', '  \\ \\\\// /', '   \\_\\/_/'].freeze
      YAMI = ['__   __              _  ',
              '\\ \\ / /_ _ _ __ ___ (_) ',
              ' \\ V / _` | \'_ ` _ \\| | ',
              '  | | (_| | | | | | | | ',
              '  |_|\\__,_|_| |_| |_|_| '].freeze
      MUD = [' __  __ _   _ ____', '|  \\/  | | | |  _ \\', '| |\\/| | | | | | | |', '| |  | | |_| | |_| |', '|_|  |_|\\___/|____/'].freeze
      GEM_WIDTH = 15

      module_function

      # Whether a name is the engine's: "full" for YamiMUD itself, "mark" for a
      # longer one (YamiMUD II), nil for a game's own.
      def logo(name)
        t = name.to_s.strip.downcase
        t == "yamimud" ? "full" : (t.start_with?("yamimud ") ? "mark" : nil)
      end

      # A game's name in a line of text, the engine's in its two colours.
      def name(text) = text.to_s.sub(/\AYamiMUD\b/) { "Yami#{RUBY}MUD{bwhite}" }

      # The gem with the word beside it, and more lines below the word.
      def picture(title, *lines)
        word = if logo(title) == "full"
                 YAMI.zip(MUD).map { |a, b| "{bwhite}#{a}#{RUBY}#{b}{x}" }
               else
                 ["", "", "{bwhite}#{name(title)}{x}"]
               end
        word += lines.compact
        Array.new([GEM.size, word.size].max) do |i|
          " {#ec032c}#{word[i].to_s.empty? ? GEM[i] : GEM[i].to_s.ljust(GEM_WIDTH)}{x}#{word[i]}"
        end.join("\n")
      end
    end
  end
end
