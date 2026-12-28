# frozen_string_literal: true

require "cgi"

module YamiMUD
  module Presentation
    # Markdown as HTML for web pages (1.0.30): the documentation site
    # (bin/gen-docs-html) and any page that shows text people wrote. The game
    # itself never uses it: Telnet clients get plain and coloured text as
    # they always did, and `require "yamimud"` doesn't load it.
    #
    #   require "yamimud/presentation/markdown"
    #   YamiMUD::Presentation::Markdown.html("# Hello\n\n*there*")
    #
    # Whatever the text is, the HTML is safe to show: HTML written in the
    # Markdown comes out as text, no attribute the author wrote survives, and
    # a link or picture may only point to http, https, mailto or a relative
    # address. There is no way to turn that off, so there is no trusted mode
    # to use by mistake.
    #
    # Dependencies: kramdown, and rouge for coloured code. Without kramdown
    # the text comes back escaped inside <pre>; without rouge, code is plain.
    # Thread-safety: each call stands alone.
    module Markdown
      SCHEMES = %w[http https mailto].freeze
      LANGUAGES = { "dsl" => "ruby", "gmcp" => "json", "rb" => "ruby", "yml" => "yaml", "sh" => "shell", "console" => "shell" }.freeze
      MAX_INPUT = 5_000_000 # characters
      # Options a document may not set for itself ({::options .../}).
      LOCKED = %i[template syntax_highlighter syntax_highlighter_opts math_engine math_engine_opts parse_block_html parse_span_html].freeze

      module_function

      def available? = OptionalGem.available?("kramdown")

      # text::  the Markdown (tables, footnotes and fenced code included).
      # links:: a callable given each relative address, returning the one to
      #         use (the documentation site turns .md into .html).
      #
      # Returns HTML (a fragment, no <html> around it).
      # Raises ArgumentError for text longer than MAX_INPUT.
      def html(text, links: nil)
        text = text.to_s.encode("UTF-8", invalid: :replace, undef: :replace)
        raise ArgumentError, "Markdown longer than #{MAX_INPUT} characters" if text.size > MAX_INPUT
        return "<pre>#{CGI.escapeHTML(text)}</pre>\n" unless available?

        doc = Kramdown::Document.new(hold(fences(text)), input: "kramdown", syntax_highlighter: nil, math_engine: nil, auto_ids: true,
                                                   smart_quotes: "apos,apos,quot,quot", hard_wrap: false, forbidden_inline_options: LOCKED.dup)
        out, = converter.convert(doc.root, doc.options.merge(links: links, template: "", syntax_highlighter: nil, math_engine: nil))
        out.gsub(HELD, "&lt;")
      rescue Kramdown::Error # (nested beyond reason: shown as written)
        "<pre>#{CGI.escapeHTML(text)}</pre>\n"
      end

      # Source code as HTML, coloured when rouge is there and knows the language.
      # "dsl" is Ruby and "gmcp" JSON (its package name apart).
      #
      # Returns <pre><code> with everything escaped.
      def code(source, language = nil)
        lang = LANGUAGES.fetch(language.to_s.downcase, language.to_s.downcase)
        body = if !lang.empty? && OptionalGem.available?("rouge") && (lexer = Rouge::Lexer.find(lang))
                 Rouge::Formatters::HTML.new.format(lexer.new.lex(source.to_s))
               else
                 CGI.escapeHTML(source.to_s)
               end
        name = lang.gsub(/[^a-z0-9_-]/, "")
        %(<pre class="highlight"><code#{%( class="language-#{name}") unless name.empty?}>#{body}</code></pre>\n)
      end

      # The style sheet for coloured code ("" without rouge).
      def stylesheet
        return "" unless OptionalGem.available?("rouge")

        Rouge::Themes::Github.render(scope: ".highlight")
      end

      # An address, if it may be linked to (nil if not).
      def safe_url(url)
        plain = CGI.unescapeHTML(url.to_s).gsub(/[\u0000-\u0020\u007f-\u009f]/, "")
        return nil if plain.start_with?("//") || plain.include?("\\")

        scheme = plain[/\A([^\/?#:]*):/, 1]
        scheme.nil? || SCHEMES.include?(scheme.downcase) ? url.to_s.strip : nil
      end

      # ```ruby fences, which kramdown itself writes ~~~ ruby.
      def fences(text) = text.gsub(/^( {0,3})```[ \t]*([\w+-]*)[ \t]*$/) { "#{Regexp.last_match(1)}~~~#{" #{Regexp.last_match(2)}" unless Regexp.last_match(2).empty?}" }

      # HTML is text here, so kramdown never sees a tag: every "<" stands aside
      # as this character (of a private range, taken out of what came in) and
      # is written back as "&lt;". A page full of <placeholders> would
      # otherwise be read as elements never closed. Addresses in angle
      # brackets stay links. What got by would still be escaped below.
      HELD = "\u{E000}"
      def hold(text) = text.delete(HELD).gsub(%r{<(?!https?://|mailto:)}, HELD)
      def release(text) = text.tr(HELD, "<")

      # kramdown's HTML writer without its ways to pass anything through.
      def converter
        @converter ||= Class.new(Kramdown::Converter::Html) do
          # Every element is cleaned just before it is written, wherever it
          # stands: attributes an author wrote ({: onclick="..."}) are dropped.
          def convert(node, indent = -@indent) = super(clean!(node), indent)

          def inner(node, indent)
            node.children.each { |c| clean!(c) }
            super
          end

          def clean!(node)
            return node unless node.attr

            keep = { a: %w[href title], img: %w[src alt title], ol: %w[start] }.fetch(node.type, []) + %w[id]
            node.attr.delete_if { |k, v| !keep.include?(k.to_s) || (k.to_s == "id" && v.to_s !~ /\A[\p{Alnum}_:.-]+\z/) }
            node
          end

          def convert_html_element(node, indent)
            tag = escape("<#{node.value}>")
            "#{tag}#{inner(node, indent)}#{escape("</#{node.value}>")}"
          end

          def convert_raw(node, _indent) = escape(node.value.to_s)
          def convert_xml_comment(_node, _indent) = ""
          def convert_xml_pi(node, _indent) = escape(node.value.to_s)
          def convert_comment(_node, _indent) = ""
          def convert_math(node, _indent) = "<code>#{escape(node.value.to_s)}</code>"
          def convert_codeblock(node, _indent) = Markdown.code(Markdown.release(node.value.to_s), node.options[:lang])

          # (its attributes are kept apart from the text's own)
          def convert_abbreviation(node, _indent)
            title = @root.options[:abbrev_defs][node.value].to_s
            %(<abbr#{%( title="#{escape(title)}") unless title.empty?}>#{escape(node.value)}</abbr>)
          end

          def convert_a(node, indent)
            to = Markdown.safe_url(node.attr["href"])
            return inner(node, indent) unless to

            to = @options[:links].call(to) if @options[:links] && to !~ /\A[a-z][a-z0-9+.-]*:/i
            title = %( title="#{escape(node.attr['title'])}") if node.attr["title"]
            %(<a href="#{escape(to)}"#{title}#{%( rel="noopener nofollow") if to.match?(/\Ahttps?:/i)}>#{inner(node, indent)}</a>)
          end

          def convert_img(node, _indent)
            from = Markdown.safe_url(node.attr["src"])
            return escape(node.attr["alt"].to_s) unless from

            %(<img src="#{escape(from)}" alt="#{escape(node.attr['alt'].to_s)}" />)
          end

          private

          def escape(text) = CGI.escapeHTML(text.to_s)
        end
      end
    end
  end
end
