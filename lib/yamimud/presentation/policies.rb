# frozen_string_literal: true

module YamiMUD
  module Presentation
    # The game's policies and terms of service: at the "Account name:" prompt,
    # so that they can be read before there is an account, and in the game
    # (`policies`).
    #
    # A plain text with "## " before each section's title: server.policy_file, or
    # docs/POLICIES.md while the game goes by the engine's name. A game with
    # another name has none until it names its own. Read again when the file
    # has changed.
    class Policies
      Section = Struct.new(:number, :title, :lines)
      # What only whoever runs a server can say: "[...]" on these lines is
      # filled in from the settings, or said to be missing.
      BLANKS = { /\APrivacy contact:/i => "server.policy_contact", /\AData retention:/i => "server.policy_retention" }.freeze

      def initialize(engine)
        @engine = engine
      end

      def path
        own = @engine.config["server.policy_file"].to_s
        return @engine.config.path_for("server.policy_file") unless own.empty?

        File.join(ROOT, "docs", "POLICIES.md") if Brand.logo(@engine.config["server.name"])
      end

      def any? = !document.nil?

      # {title:, about: [lines], sections: [Section], end: [lines]}, or nil.
      def document
        file = path
        stamp = file && File.file?(file) ? [file, File.mtime(file), File.size(file)] : nil
        return nil unless stamp
        return @document if @stamp == stamp

        @document = parse(File.read(file, encoding: "UTF-8").scrub)
        @stamp = stamp
        @document
      end

      def parse(text)
        doc = { title: nil, about: [], sections: [], end: [] }
        into = doc[:about]
        text.each_line(chomp: true) do |line|
          case line
          when /\A# +(.+)/ then doc[:title] ||= $1.strip
          when /\A## +(.+)/
            doc[:sections] << Section.new(doc[:sections].size + 1, $1.strip.sub(/\A\d+\.\s*/, ""), [])
            into = doc[:sections].last.lines
          when /\A(?:---+|\*\*\*+)\s*\z/ then into = doc[:end]
          else into << line.rstrip
          end
        end
        doc
      end

      # What somebody asked for: nothing (the list), a number, words of a
      # title, "all".
      def text(f, asked = nil, word: "policies")
        doc = document or return "This game has published no policies."

        words = asked.to_s.strip.downcase
        return contents(f, doc, word) if words.empty?
        return [contents(f, doc, word), *doc[:sections].map { |s| section(f, s) }, *body(f, doc[:end])].join("\n\n") if words == "all"

        s = find(doc, words) or return "There is no such section. '#{word}' lists them."
        [section(f, s), "", f.c(:dim, "'#{word} #{s.number % doc[:sections].size + 1}' is the next one.")].join("\n")
      end

      private

      def find(doc, words)
        return doc[:sections].find { |s| s.number == words.to_i } if words.match?(/\A\d{1,4}\z/)

        doc[:sections].find { |s| s.title.downcase.start_with?(words) } || doc[:sections].find { |s| s.title.downcase.include?(words) }
      end

      def contents(f, doc, word)
        name = @engine.config["server.name"].to_s
        rows = doc[:sections].map { |s| "  #{s.number.to_s.rjust(2)}  #{s.title}" }
        [f.header(Brand.logo(name) ? Brand.name(name) : ANSI.escape(name), (doc[:title] || "Policies").sub(/\A#{Regexp.escape(name)}\s*[:\-]\s*/i, "")),
         *squeeze(body(f, doc[:about])), "", *rows, "", *body(f, doc[:end]).reject(&:empty?), "",
         *f.wrap("'#{word} 1' shows the first, '#{word} fair play' the one of that name, '#{word} all' all of them.").split("\n").map { |l| f.c(:dim, l) }].join("\n")
      end

      def section(f, s) = [f.header("#{s.number}. #{s.title}"), *squeeze(body(f, s.lines))].join("\n")

      def body(f, lines)
        dot = f.list(["."]).delete_suffix(".") # (as this reader's lists have them)
        lines.flat_map do |line|
          line = fill(line)
          if (item = line[/\A[-*] +(.+)/, 1])
            f.wrap(ANSI.escape(item), indent: 4).split("\n").each_with_index.map { |l, i| i.zero? ? "#{dot}#{l.strip}" : "    #{l.strip}" }
          else
            f.wrap(ANSI.escape(line)).split("\n", -1).then { |l| l.empty? ? [""] : l }
          end
        end
      end

      def fill(line)
        key = BLANKS.find { |re, _| re.match?(line) }&.last or return line
        return line unless line.match?(/\[[^\]]*\]/)

        given = @engine.config[key].to_s.strip
        line.sub(/\[[^\]]*\]/) { given.empty? ? "not published yet. Ask a member of the staff ('wizlist')." : given }
      end

      # No blank lines at the ends, never two in a row.
      def squeeze(lines) = lines.join("\n").gsub(/\n{3,}/, "\n\n").gsub(/\A\n+|\n+\z/, "").split("\n", -1)
    end
  end
end
