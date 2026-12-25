# frozen_string_literal: true

module YamiMUD
  module Presentation
    # (1.0.19) The character score sheet: one overview of a character, in
    # sections, each read from the system that keeps that information (no
    # calculation of its own, nothing changed by looking). The engine's
    # sections are below; packs add, replace or remove sections with
    # `score_section` (docs/SCORE.md), or add rows to one with `extends:`.
    #
    # A section's views return rows: [label, value] pairs (aligned), plain
    # strings (one line each), or nil (nothing to show). Every view is
    # guarded: a system that is off, missing or failing leaves its section
    # out, never the sheet.
    class Score
      Section = Struct.new(:id, :title, :priority, :default, :visible, :compact, :standard, :detailed, :extends,
                           :command, :source, :config, keyword_init: true) do
        def views? = !(visible.nil? && compact.nil? && standard.nil? && detailed.nil?)
      end

      MODES = %w[compact standard detailed].freeze
      SETTING = "score_sheet"

      # What a section's views are given (also the content API's `view`).
      class View
        attr_reader :char, :engine, :f, :mode, :api
        attr_accessor :config

        def initialize(score, char, f, mode, api)
          @score = score
          @char = char
          @engine = score.engine
          @f = f
          @mode = mode
          @api = api
          @config = {}
        end

        def compact? = @mode == "compact"
        def detailed? = @mode == "detailed"
        def bar(value, max, size: 14) = @f.bar(value.to_f, max.to_f, size: size)
        def pct(value, max) = max.to_f.positive? ? "#{(100.0 * value.to_f / max.to_f).round}%" : "-"
        def num(v) = v.to_f == v.to_f.round ? v.to_f.round.to_s : v.to_f.round(1).to_s
        def link(cmd, label = cmd) = "{send:#{cmd.to_s.delete("{}\n")}}#{ANSI.escape(label.to_s)}{/send}"
        def dim(text) = @f.c(:dim, text.to_s)
        def good(text) = @f.c(:success, text.to_s)
        def warn(text) = @f.c(:warning, text.to_s)
        def bad(text) = @f.c(:error, text.to_s)
        def signed(v) = @f.signed(v)
        def system?(name) = @engine.respond_to?(name) && (s = @engine.public_send(name)) && (!s.respond_to?(:enabled?) || s.enabled?)
      end

      attr_reader :engine

      def initialize(engine)
        @engine = engine
      end

      # -- sections ------------------------------------------------------------------

      # Every section in force: the engine's, then packs' by id in the order
      # packs load (a pack's replaces an earlier one of the same id, options
      # alone configure it, remove: true takes one away).
      # Sections that extend another are kept apart (#extensions).
      def sections
        list = Builtin.sections.to_h { |s| [s.id, s] }
        content_sections.each do |s|
          next if s.extends

          base = list[s.id]
          if s.source == :remove
            gone = list.delete(s.id)
            (@removed ||= {})[s.id] = gone if gone
          elsif base && !s.views?
            # options only (title, priority, default, config): the section stays
            list[s.id] = base.dup.tap do |b|
              b.title = s.title if s.source[:title]
              b.priority = s.priority if s.priority
              b.default = s.default unless s.default.nil?
              b.config = (b.config || {}).merge(s.config || {})
            end
          else
            s.default = base ? base.default : true if s.default.nil?
            s.priority ||= base&.priority || 500
            list[s.id] = s
          end
        end
        list.values.sort_by { |s| [s.priority.to_i, s.id] }
      end

      def extensions(id) = content_sections.select { |s| s.extends == id.to_s }.sort_by { |s| [s.priority.to_i, s.id] }

      def content_sections
        return [] unless @engine.respond_to?(:content) && @engine.content

        # (load order: a later pack configures or replaces an earlier one's)
        @engine.content.all(:score_section).map do |d|
          id = d.id.to_s.split(":").last
          Section.new(id: id, title: (d[:title] || id.tr("_", " ").capitalize).to_s, priority: d[:priority],
                      default: d[:default].nil? ? nil : d[:default] != false, extends: d[:extends]&.to_s,
                      command: d[:command]&.to_s, source: d[:remove] ? :remove : d,
                      config: d[:config].is_a?(Hash) ? d[:config].transform_keys(&:to_s) : {},
                      visible: d.hooks[:visible], compact: d.hooks[:compact], standard: d.hooks[:standard], detailed: d.hooks[:detailed])
        end
      rescue StandardError
        []
      end

      def section(id) = sections.find { |s| s.id == id.to_s }

      # A section named by a player: its id or title, or the start of
      # either when only one section starts so. (1.0.20) Two that do are
      # named back (ValidationError), never chosen between.
      def find(word)
        w = word.to_s.downcase.strip.tr(" ", "_")
        return nil if w.empty?

        all = sections
        exact = all.find { |s| s.id == w || s.title.downcase.tr(" ", "_") == w }
        return exact if exact

        hits = all.select { |s| s.id.start_with?(w) || s.title.downcase.start_with?(w.tr("_", " ")) }
        if hits.empty? && (gone = removed_section(w))
          # (1.0.21) a section this game took off the sheet: say where it went
          raise ValidationError, "#{gone.title} is not on the score sheet in this game: see '#{gone.command}'."
        end
        return hits.first if hits.size <= 1

        raise ValidationError, "'#{word.to_s.strip}' could be #{hits.map(&:id).join(' or ')}: give more of the name."
      end

      # A section a pack removed, by its exact id or title, when its own
      # command still answers.
      def removed_section(w)
        @removed = {}
        sections
        gone = @removed.values.find { |s| s.id == w || s.title.downcase.tr(" ", "_") == w }
        return nil unless gone&.command

        @engine.commands.lookup(gone.command, "player") ? gone : nil
      rescue StandardError
        nil
      end

      # -- customization (kept with the character) ---------------------------------------

      def prefs(char)
        h = char.setting(SETTING)
        h = h.is_a?(Hash) ? JSON.parse(JSON.generate(h)) : {}
        { "hidden" => Array(h["hidden"]).map(&:to_s), "shown" => Array(h["shown"]).map(&:to_s),
          "order" => Array(h["order"]).map(&:to_s), "mode" => MODES.include?(h["mode"]) ? h["mode"] : "standard" }
      end

      # (1.0.21) Kept tidy: a section that no longer exists (a pack took it
      # away) is dropped from the choices when they are next changed. Only
      # changing them writes; looking never does.
      def save_prefs(char, h)
        known = sections.map(&:id)
        h = h.merge("hidden" => h["hidden"] & known, "shown" => h["shown"] & known, "order" => h["order"] & known)
        char.set_setting(SETTING, h)
      end
      def reset(char) = char.set_setting(SETTING, nil)

      def shown?(s, p)
        return false if p["hidden"].include?(s.id)

        s.default != false || p["shown"].include?(s.id)
      end

      # Sections in the reader's order: those they placed, then the rest by priority.
      def ordered(p)
        all = sections
        placed = p["order"].filter_map { |id| all.find { |s| s.id == id } }.uniq
        # (1.0.21) a section the saved order does not name (new since it was
        # saved) goes where the game puts it: after the last one before it
        (all - placed).each do |s|
          at = placed.rindex { |o| o.priority.to_i <= s.priority.to_i }
          placed.insert(at ? at + 1 : 0, s)
        end
        placed
      end

      def hide!(char, s)
        p = prefs(char)
        p["hidden"] |= [s.id]
        p["shown"] -= [s.id]
        save_prefs(char, p)
      end

      def show!(char, s)
        p = prefs(char)
        p["hidden"] -= [s.id]
        p["shown"] |= [s.id] if s.default == false
        save_prefs(char, p)
      end

      # Moves a section to place n (1 = first) among the sections; (1.0.20)
      # a place outside 1..count is refused. Returns the place it now has.
      def move!(char, s, n)
        p = prefs(char)
        order = ordered(p).map(&:id) - [s.id]
        n = n.to_i
        raise ValidationError, "The place must be from 1 to #{order.size + 1}." unless n.between?(1, order.size + 1)

        order.insert(n - 1, s.id)
        p["order"] = order
        save_prefs(char, p)
        order.index(s.id) + 1
      end

      def mode!(char, mode)
        p = prefs(char)
        p["mode"] = mode
        save_prefs(char, p)
      end

      # -- rendering ---------------------------------------------------------------

      # The sheet. which: :default (the reader's sections), :full (every
      # section that applies). mode: compact, standard or detailed.
      def sheet(char, f, which: :default, mode: nil, api: nil)
        p = prefs(char)
        mode ||= p["mode"]
        view = View.new(self, char, f, mode, api)
        list = ordered(p).select { |s| which == :full || shown?(s, p) }
        parts = [f.header("Character overview")]
        head = identity_head(view)
        parts << head unless head.empty?
        list.each do |s|
          next if s.id == "identity" && mode == "compact" && head.include?("\n") # (the head says it already)

          body = render(s, view, mode)
          next if body.nil? || body.strip.empty?

          parts << ""
          parts << heading(f, s)
          parts << body
        end
        parts << ""
        parts << f.hint(foot(f, which, mode))
        f.lines(*parts)
      end

      # One section in full ('score <section>').
      def one(char, f, s, api: nil)
        view = View.new(self, char, f, "detailed", api)
        body = render(s, view, "detailed")
        return f.lines(f.header(s.title), "  Nothing to show.") if body.nil? || body.strip.empty?

        more = s.command ? f.hint("More: #{view.link(s.command)}") : nil
        f.lines(f.header(s.title), body, *(more ? ["", more] : []))
      end

      def heading(f, s) = f.subheader("{send:score #{s.id}}#{ANSI.escape(s.title)}{/send}")

      def foot(f, which, mode)
        bits = []
        bits << "'{send:score full}score full{/send}' for everything" unless which == :full
        bits << "'score <section>' for one in full"
        bits << "'{send:score customize}score customize{/send}' to choose" unless mode == "compact"
        bits.join("  ·  ")
      end

      # The name, with what a pack adds under it (a civilization, a standing).
      def identity_head(view)
        c = view.char
        t = Builtin.title_of(view)
        line = "{bold}#{ANSI.escape(c.name)}{x}#{t ? " #{view.f.c(:accent, t)}" : ''}"
        sub = content_sections.select { |s| s.extends == "name" }.filter_map do |s|
          rows = call(s, s.standard || s.compact, view)
          Array(rows).map { |r| r.is_a?(Array) ? r.compact.join(" ") : r.to_s }.join(" | ") unless rows.nil?
        end.reject(&:empty?)
        ([line] + sub).join("\n")
      end

      # A section in a mode, with the rows packs add to it.
      def render(s, view, mode)
        view.config = s.config || {}
        return nil unless visible?(s, view)

        rows = rows_of(s, view, mode)
        extensions(s.id).each do |x|
          next unless visible?(x, view)

          view.config = x.config || {}
          more = rows_of(x, view, mode)
          rows = Array(rows) + Array(more) unless more.nil?
        end
        return nil if rows.nil?

        # (1.0.21) a section's options may leave rows out by label
        omit = Array((s.config || {})["omit"]).map(&:to_s)
        rows = Array(rows).reject { |r| r.is_a?(Array) && omit.include?(r[0].to_s) }
        return nil if rows.empty?

        lay_out(view.f, rows, mode)
      end

      def visible?(s, view)
        return true unless s.visible

        call(s, s.visible, view) ? true : false
      end

      def rows_of(s, view, mode)
        proc = case mode
               when "compact" then s.compact || s.standard
               when "detailed" then s.detailed || s.standard
               else s.standard || s.compact
               end
        proc ? call(s, proc, view) : nil
      end

      # Engine sections are lambdas of a view; packs' hooks get the
      # character, the script API and the view.
      def call(s, proc, view)
        YamiMUD.best_effort("score section #{s.id}") do
          s.source.is_a?(Content::Definition) ? proc.call(view.char, view.api, view) : proc.call(view)
        end
      end

      # Pairs aligned (a screen reader: "label: value"), strings as they are.
      def lay_out(f, rows, mode)
        pairs = rows.select { |r| r.is_a?(Array) }
        w = pairs.map { |a, _| ANSI.visible_length(a.to_s) }.max.to_i
        w = [w, (f.width / 3)].min
        rows.filter_map do |r|
          next nil if r.nil?

          if r.is_a?(Array)
            label, value = r
            next nil if value.nil? || value.to_s.strip.empty?
            next "#{ANSI.strip(label.to_s)}: #{value}" if f.sr?

            pad = [w - ANSI.visible_length(label.to_s), 0].max
            first, *more = f.wrap(value.to_s, [f.width - w - 4, 20].max).split("\n")
            ["  #{f.c(:label, label.to_s)}#{' ' * pad}  #{first}", *more.map { |m| "#{' ' * (w + 4)}#{m}" }].join("\n")
          else
            # a line laid out already (the statistics grid) stays as it is when it fits
            ANSI.visible_length(r.to_s) <= f.width - 2 ? "  #{r}" : f.wrap(r.to_s, indent: 2)
          end
        end.join("\n")
      end
    end
  end
end
