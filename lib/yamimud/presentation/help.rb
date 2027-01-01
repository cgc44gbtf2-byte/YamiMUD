# frozen_string_literal: true

module YamiMUD
  module Presentation
    # The help system (1.0.0): one searchable, categorized index of topics
    # and commands (docs/HELP.md).
    #
    # Entries come from three places, merged by id (later wins):
    #   - every command, generated from its metadata (usage, help text,
    #     aliases, capability, category) and, where given, its examples,
    #     related commands, arguments and requirements;
    #   - topics: the engine's (HelpTopics) and packs' (help_topic);
    #   - the Studio's help_topic records (builders edit and override).
    # Each is shown only to those its permission allows.
    class Help
      CATEGORIES = [
        ["getting_started", "Getting Started"], ["character_creation", "Character Creation"],
        ["statistics", "Statistics and Resources"], ["abilities", "Skills and Abilities"], ["combat", "Combat"],
        ["equipment", "Equipment"], ["crafting", "Crafting"], ["economy", "Economy"],
        ["companions", "Companions and Summons"], ["vehicles", "Mounts and Vehicles"], ["appearance", "Appearance"],
        ["exploration", "World Exploration"], ["communication", "Communication"], ["roleplay", "Roleplay"],
        ["building", "Building"], ["administration", "Administration"]
      ].freeze

      # A command's own category -> a help category.
      COMMAND_CATEGORY = {
        "general" => "getting_started", "information" => "exploration", "movement" => "exploration",
        "interaction" => "exploration", "objects" => "equipment", "character" => "statistics",
        "statistics" => "statistics", "resources" => "statistics", "communication" => "communication",
        "gameplay" => "economy", "economy" => "economy", "equipment" => "equipment", "advancement" => "equipment",
        "combat" => "combat", "vehicles" => "vehicles", "companions" => "companions", "appearance" => "appearance",
        "effects" => "appearance", "building" => "building", "world" => "building", "admin" => "administration",
        "extraction" => "crafting", "territory" => "exploration", "property" => "economy"
      }.freeze
      # Names that belong elsewhere than their command category says.
      NAME_CATEGORY = {
        /\A(craft|recipes?|salvage|gather|harvest|forage|enhance|reforge|disassemble|repair|refine)\z/ => "crafting",
        /\A(emote|pose|ooc|introduce|describe|appearance|disguise|mood|me)\z/ => "roleplay",
        /\A(abilit|skill|spell|cast|technique)/ => "abilities"
      }.freeze

      Entry = Struct.new(:id, :title, :aliases, :category, :summary, :text, :syntax, :arguments, :requirements,
                         :examples, :related, :keywords, :permission, :kind, :source, :commands, :details, keyword_init: true) do
        def command? = kind == :command
        def names = [id, title.to_s.downcase, *aliases].map { |n| n.to_s.downcase.tr(" ", "_") }.uniq
      end

      def initialize(presentation)
        @p = presentation
        @engine = presentation.engine
      end

      # -- the index ------------------------------------------------------------------------------------

      # Statistics, resources, skills, techniques, states.
      def reference = (@reference ||= Reference.new(@p))

      def categories
        list = CATEGORIES.each_with_index.map { |(id, title), i| [id, { "title" => title, "order" => (i + 1) * 10 }] }.to_h
        @engine.content.all(:help_category).each do |d|
          list[d.id.to_s] = { "title" => d[:title] || d.id.to_s.tr("_", " ").capitalize, "order" => (d[:order] || 500).to_i,
                              "description" => d[:description] }
        end
        @p.records.all("help_category").each do |r|
          list[r.id] = { "title" => r["title"] || r.id.tr("_", " ").capitalize, "order" => (r["order"] || list.dig(r.id, "order") || 500).to_i,
                         "description" => r["description"] }
        end
        list.sort_by { |id, c| [c["order"], id] }.to_h
      end

      def category_title(id) = categories.dig(id.to_s, "title") || id.to_s.tr("_", " ").capitalize

      def entries
        sig = [@engine.content.all(:help_topic).map(&:object_id), @engine.content.all(:help_details).map(&:object_id), @p.records.object_id, @engine.commands.version]
        return @entries[1] if @entries && @entries[0] == sig

        out = {}
        @engine.commands.all.reject(&:hidden?).each { |c| out[c.name] = command_entry(c) }
        HelpTopics.all.each { |id, h| merge(out, topic_entry(id, h, "engine")) if system_on?(h[:system]) }
        @engine.content.all(:help_topic).each { |d| d.attributes[:reference] || merge(out, topic_entry(d.id, d.attributes, "pack #{d.pack}")) }
        @p.records.all("help_topic").each { |r| merge(out, topic_entry(r.id, r.data.transform_keys(&:to_sym), "studio")) }
        @entries = [sig, out.freeze]
        out
      end

      # (1.1.2) What a pack says beyond the first line (PackContext#help_details).
      # Where several packs speak of one thing, the last of them in the
      # configuration's order is heard: a game's words for an engine pack's
      # skill (1.2.0).
      def details(kind, id)
        list = @engine.content.all(:help_details)
        sig = [list.size, list.first&.object_id, list.last&.object_id]
        unless @details && @details[0] == sig
          order = Array(@engine.config["game.content_packs"])
          @details = [sig, list.sort_by.with_index { |d, i| [order.index(d.pack.to_s) || order.size, i] }.to_h { |d| [d[:subject], d[:text].to_s] }]
        end
        t = @details[1]["#{kind}:#{id}"].to_s
        t.empty? ? nil : t
      end

      # What a role may see.
      # what a player could ask 'help' for: topics' titles and
      # aliases (commands are named by themselves), for suggestions
      def topic_names(role)
        visible(role).reject(&:command?).flat_map { |e| [e.title.to_s.downcase, *Array(e.aliases).map { |a| a.to_s.downcase.tr("_", " ") }] }.uniq
      end

      def visible(role) = entries.values.select { |e| Permissions.allowed?(role.to_s, e.permission.to_s.empty? ? nil : e.permission) }

      def find(word, role)
        w = word.to_s.downcase.strip.tr(" ", "_")
        return nil if w.empty?

        list = visible(role)
        # a topic before a command of the same word ('help
        # autotech': the guide, with the command's use under it), by its
        # own name or a declared alias; by its title only after commands
        topics = list.reject(&:command?)
        topics.find { |e| e.id == w } || topics.find { |e| Array(e.aliases).any? { |a| a.to_s.downcase.tr(" ", "_") == w } } ||
          list.find { |e| e.id == w } || list.find { |e| e.names.include?(w) } ||
          ((cmd = @engine.commands.lookup(w, role.to_s)) && list.find { |e| e.command? && e.id == cmd.name })
      end

      # A command's own entry, whatever topic shares its word.
      def command_named(name, role) = visible(role).find { |e| e.command? && e.id == name.to_s }

      def in_category(cat, role) = visible(role).select { |e| e.category == cat.to_s }.sort_by { |e| [e.command? ? 1 : 0, e.id] }

      def category_for(word)
        w = word.to_s.downcase.strip.tr(" ", "_")
        categories.each { |id, c| return id if [id, c["title"].downcase.tr(" ", "_")].include?(w) || c["title"].downcase.start_with?(w.tr("_", " ")) && w.size >= 4 }
        nil
      end

      # Ranked matches for every word of a query.
      def search(query, role)
        words = query.to_s.downcase.scan(/[a-z0-9_]+/)
        return [] if words.empty?

        visible(role).filter_map do |e|
          hay = { names: e.names.join(" "), title: e.title.to_s.downcase, keywords: Array(e.keywords).join(" ").downcase,
                  summary: e.summary.to_s.downcase, body: [e.text, e.details, Array(e.syntax).join(" "), Array(e.examples).flatten.join(" "), Array(e.commands).flatten.join(" ")].join(" ").downcase }
          score = 0
          ok = words.all? do |w|
            s = 0
            s += 100 if e.names.include?(w)
            s += 30 if hay[:names].include?(w) || hay[:title].include?(w)
            s += 20 if hay[:keywords].include?(w)
            s += 10 if hay[:summary].include?(w)
            s += 3 if hay[:body].include?(w)
            score += s
            s.positive?
          end
          [e, score + (e.command? ? 0 : 5)] if ok
        end.sort_by { |e, s| [-s, e.id] }.map(&:first)
      end

      # -- pages ------------------------------------------------------------------------------------

      # Pages laid out like the handbook: a short contents page,
      # a page per category, and every category, topic and command a link
      # ({send:...}: clickable where the client shows links, the same words
      # to type elsewhere).
      def link(cmd, label) = "{send:#{cmd.to_s.delete("{}\n")[0, 200]}}#{ANSI.escape(label)}{/send}"
      def topic_link(f, e, role) = f.command(link("help #{e.id}", label_of(e, role)))

      # A topic's title as a reader sees it ("money" -> "Money"); typed
      # after 'help', it finds the topic.
      # Where two topics share a title, or a title finds something else,
      # the topic's own name instead, so the words always find it.
      def label_of(e, role)
        t = e.title.to_s.strip
        t = e.id.to_s.tr("_", " ") if t.empty? || !find(t, role).equal?(e)
        t[0].upcase + t[1..]
      end

      # A link that says what to type: the same words, clickable or not.
      def cmd_link(f, cmd) = f.command(link(cmd, cmd))
      def command_link(f, e) = f.command(link("help command #{e.id}", e.id))
      def category_link(f, id, label = category_title(id)) = f.command(link("help category #{id.tr('_', ' ')}", label))

      # Items in columns, read down each column (as 'ls' does); a screen
      # reader hears them as one list.
      def grid(f, items, indent: 2)
        return "" if items.empty?
        return items.map { |i| ANSI.strip(i) }.join(", ") if f.sr?

        w = items.map { |i| ANSI.visible_length(i) }.max + 3
        cols = [[(f.width - indent) / w, 1].max, items.size].min
        rows = (items.size + cols - 1) / cols
        (0...rows).map do |r|
          cells = (0...cols).filter_map { |c| items[(c * rows) + r] }
          (" " * indent) + cells.each_with_index.map { |x, i| i == cells.size - 1 ? x : x + (" " * (w - ANSI.visible_length(x))) }.join
        end.join("\n")
      end

      # A name and its summary: the summary wrapped under itself.
      def rows(f, pairs, indent: 2)
        return pairs.map { |a, b| "#{ANSI.strip(a)}: #{b}" }.join("\n") if f.sr?

        # the column fits the names that fit 2/5 of the line; a longer one
        # puts its text on the next line instead of pushing every row over
        cap = [(f.width * 2 / 5), 12].max
        lens = pairs.map { |a, _| ANSI.visible_length(a) }
        w = lens.select { |n| n <= cap }.max || cap
        room = f.width - indent - w - 2
        pairs.map do |a, b|
          pad = " " * [w - ANSI.visible_length(a), 0].max
          if room < 16 || ANSI.visible_length(a) > w
            name = ANSI.visible_length(a) + indent > f.width ? f.wrap(a, indent: indent) : "#{' ' * indent}#{a}"
            next b.to_s.empty? ? name : "#{name}\n#{f.wrap(f.c(:dim, b.to_s), indent: indent + 4)}"
          end

          first, *more = f.wrap(f.c(:dim, b.to_s), room).split("\n")
          ["#{' ' * indent}#{a}#{pad}  #{first}", *more.map { |m| "#{' ' * (indent + w + 2)}#{m}" }].join("\n")
        end.join("\n")
      end

      # Ways on, wrapped where the screen is narrow (a link is never cut).
      def nav(f, *items) = f.wrap(f.c(:dim, items.compact.join(f.sr? ? ", " : "  ·  ")))

      def index_page(f, role)
        counts = visible(role).group_by(&:category).transform_values(&:size)
        cats = categories.filter_map do |id, c|
          n = counts[id].to_i
          category_link(f, id, c["title"]) if n.positive?
        end
        f.lines(f.header("Help"),
                f.wrap("New here? Type #{cmd_link(f, 'help newplayer')}. Choose a category, or #{cmd_link(f, 'help topics')}."),
                "", f.subheader("Categories"), grid(f, cats),
                "", @p.messages.render("help.footer", {}, format: f))
      end

      # also: a command of the category's name, pointed to.
      def category_page(f, cat, role, also: nil)
        list = in_category(cat, role)
        topics = list.reject(&:command?)
        cmds = list.select(&:command?)
        parts = [f.header(category_title(cat), "#{list.size} #{list.size == 1 ? 'entry' : 'entries'}")]
        if also
          parts << f.wrap("#{f.c(:label, 'Command:')} #{command_link(f, also)} - " \
                          "#{also.summary.to_s.sub(/\.\z/, '')}. #{f.hint("'help command #{also.id}' for more.")}")
        end
        desc = categories.dig(cat.to_s, "description")
        parts << f.wrap(desc) if desc
        parts += ["", f.subheader("Topics"), rows(f, topics.map { |e| [topic_link(f, e, role), e.summary.to_s] })] unless topics.empty?
        unless cmds.empty?
          parts += ["", f.subheader("Commands"), grid(f, cmds.map { |e| command_link(f, e) }),
                    f.hint("'help <command>' for how to use one.")]
        end
        parts += ["", nav(f, "Back: #{cmd_link(f, 'help')}", cmd_link(f, 'help topics'))]
        f.lines(*parts)
      end

      # 'help topics': the categories that have topics; 'help topics
      # <category>' one of them; 'help topics all' every topic, by name.
      def topics_page(f, role, want = nil)
        topics = visible(role).reject(&:command?)
        groups = topics.group_by(&:category)
        want = want.to_s.strip
        if want.casecmp?("all")
          parts = [f.header("Help topics", "#{topics.size} topics")]
          categories.each do |id, c|
            list = groups[id] or next
            parts += ["", f.subheader(c["title"]), grid(f, list.sort_by { |e| e.title.to_s.downcase }.map { |e| topic_link(f, e, role) })]
          end
          parts += ["", nav(f, "Back: #{cmd_link(f, 'help topics')}", cmd_link(f, 'help'))]
          return f.lines(*parts)
        end
        unless want.empty?
          cat = category_for(want)
          return f.lines(f.header("Help topics"), "No category '#{ANSI.escape(want)}'.", "",
                         nav(f, cmd_link(f, "help topics"))) unless cat

          list = Array(groups[cat]).sort_by { |e| e.title.to_s.downcase }
          return f.lines(f.header("#{category_title(cat)} topics", "#{list.size} topics"),
                         list.empty? ? "None." : rows(f, list.map { |e| [topic_link(f, e, role), e.summary.to_s] }),
                         "", nav(f, "Back: #{cmd_link(f, 'help topics')}", in_category(cat, role).any?(&:command?) ? "Commands: #{cmd_link(f, "help category #{cat.tr('_', ' ')}")}" : nil,
                                 cmd_link(f, "help")))
        end
        cats = categories.filter_map do |id, c|
          n = Array(groups[id]).size
          "#{f.command(link("help topics #{id.tr('_', ' ')}", c['title']))} #{f.c(:dim, "(#{n})")}" if n.positive?
        end
        f.lines(f.header("Help topics", "#{topics.size} topics"),
                f.wrap("Choose a category (#{f.command('help topics <category>')}), or #{cmd_link(f, 'help topics all')} for every topic."),
                "", grid(f, cats), "", nav(f, "Back: #{cmd_link(f, 'help')}", "#{f.command('help search')} <words>"))
      end

      def search_page(f, query, role)
        hits = search(query, role)
        refs = reference.search(query)
        return f.lines(f.header("Search: #{query}"), @p.messages.render("help.not_found", { query: query }, format: f)) if hits.empty? && refs.empty?

        # (the category column only where there is room for it)
        wide = f.width >= 100 || f.style.screen_reader
        rows = hits.first(25).map { |e| [e.command? ? command_link(f, e) : topic_link(f, e, role), *(wide ? [category_title(e.category)] : []), e.summary.to_s] }
        more = hits.size > 25 ? f.hint("#{hits.size - 25} more: add words to narrow the search.") : nil
        named = refs.first(12).map { |h| f.command(link("help #{h.kind} #{h.name.downcase}", h.name)) + f.c(:dim, " (#{h.kind})") }
        f.lines(f.header("Search: #{query}", "#{hits.size + refs.size} found"),
                (f.table(rows, headers: wide ? %w[Entry Category Summary] : %w[Entry Summary]) unless rows.empty?), more,
                *(named.empty? ? [] : ["", f.subheader("Statistics, skills and techniques"), f.wrap(named.join(", "), indent: 2),
                                       (f.hint("#{refs.size - 12} more: add words to narrow the search.") if refs.size > 12)].compact))
      end

      # A page reads top to bottom: title, what it is in a line,
      # how to type it, a few short paragraphs, the commands that go with
      # it in a table, examples that say what they do, where to go next.
      def entry_page(f, e, role, nav: true)
        title = e.command? ? e.id.to_s : label_of(e, role)
        parts = [f.header(title)]
        lead = e.summary.to_s.empty? || e.text.to_s.strip.start_with?(e.summary.to_s.strip) ? "" : e.summary.to_s
        lead = [lead, e.details].compact.reject(&:empty?).join(" ")
        parts << f.wrap(f.c(:dim, lead)) unless lead.empty?
        if (syn = Array(e.syntax)).any?
          parts += ["", f.subheader("Usage"), syntax_lines(f, syn, e.command? ? e.id : nil)]
        end
        args = e.arguments.is_a?(Hash) ? e.arguments.reject { |k, v| k.to_s.include?("|") || k.to_s.delete("<>").tr("_", " ") == v.to_s } : {}
        if args.any? && !f.style.compact?
          parts += ["", f.subheader("Arguments"), f.kv(args.map { |k, v| [ANSI.escape(k.to_s), v] })]
        end
        parts += ["", f.kv([["Requires", e.requirements]], indent: 0)] if e.requirements && !e.requirements.to_s.empty?
        parts += ["", body(f, e.text.to_s)] unless e.text.to_s.strip.empty?
        if (cmds = command_rows(e)).any?
          parts += ["", f.subheader("Commands"), rows(f, cmds.map { |c, d| [f.command(ANSI.escape(c)), d] })]
        end
        if (ex = example_rows(e)).any? && !f.style.compact?
          parts += ["", f.subheader("Examples"), examples(f, ex)]
        end
        rel = Array(e.related).filter_map { |r| (x = find(r, role)) && [r, x] }
        meta = []
        meta << ["Aliases", e.aliases.join(", ")] if e.command? && Array(e.aliases).any?
        meta << ["Related", rel.map { |r, x| link("help #{x.command? ? "command #{x.id}" : x.id}", x.command? ? x.id : label_of(x, role)) }.join(", ")] if rel.any?
        meta << ["Who", ROLE_NAME[e.permission.to_s]] if e.permission && e.permission.to_s != "play"
        parts += ["", f.kv(meta, indent: 0)] unless meta.empty?
        parts += ["", entry_nav(f, e, role)] if nav
        f.lines(*parts)
      end

      # A topic's text: paragraphs wrapped; a block of indented "name  what
      # it is" lines (two spaces or more between) an aligned table.
      TABLE_LINE = /\A {2,}(\S(?:.*?\S)?) {2,}(\S.*)\z/
      def body(f, text)
        text.rstrip.split(/\n\s*\n/).map do |para|
          lines = para.split("\n")
          if lines.size > 1 && lines.all? { |x| x.match?(TABLE_LINE) }
            rows(f, lines.map { |x| m = x.match(TABLE_LINE); [f.c(:label, ANSI.escape(m[1])), m[2]] })
          else
            f.wrap(reflow(lines))
          end
        end.join("\n\n")
      end

      # Text broken in its source because the line was full is one paragraph
      # again, to be broken where the reader's screen is; a line that ended
      # early, an indented line and a list's next item keep their own.
      FULL_LINE = 64
      OWN_LINE = /\A(?:\s|[-*>•·]\s|\d+[.)]\s)/
      def reflow(lines)
        lines.each_with_object([]) do |line, out|
          last = out.last
          if last && !line.match?(OWN_LINE) && !last[0].match?(/\A\s/) &&
             ANSI.visible_length(last[1]) + 1 + ANSI.visible_length(line[/\A\S+/].to_s) > FULL_LINE
            last[0] = "#{last[0].rstrip} #{line}"
            last[1] = line
          else
            out << [line, line]
          end
        end.map(&:first).join("\n")
      end

      # [what to type, what it does]: from a list of pairs, a hash, or
      # "command - what it does" strings.
      def command_rows(e) = pairs(e.commands)

      # Examples: plain commands, or with a note on what each does.
      def example_rows(e) = pairs(e.examples, plain: true)

      def pairs(list, plain: false)
        list = list.to_a if list.is_a?(Hash)
        Array(list).filter_map do |x|
          case x
          when Array then [x[0].to_s, x[1].to_s]
          when Hash then x.first.then { |k, v| [k.to_s, v.to_s] }
          else
            str = x.to_s
            next nil if str.strip.empty?

            a, b = str.split(/\s+(?:#|--|—)\s+/, 2)
            plain && b.nil? ? [str, ""] : [a.to_s, b.to_s]
          end
        end
      end

      # "> command" with its note beside it (under it when narrow).
      def examples(f, ex)
        return ex.map { |c, n| n.empty? ? c : "#{c}: #{n}" }.join("\n") if f.sr?

        cap = [(f.width * 2 / 5), 12].max
        w = (ex.map { |c, _| c.length }.select { |n| n <= cap }.max || cap) + 2
        ex.map do |c, n|
          cmd = c.length + 4 > f.width ? f.wrap("#{f.c(:dim, '>')} #{f.command(ANSI.escape(c))}", indent: 2) : "  #{f.c(:dim, '>')} #{f.command(ANSI.escape(c))}"
          next cmd if n.empty?

          room = f.width - w - 6
          if c.length + 2 > w || room < 16
            "#{cmd}\n#{f.wrap(f.c(:dim, n), indent: 6)}"
          else
            first, *more = f.wrap(f.c(:dim, n), room).split("\n")
            ["#{cmd}#{' ' * (w - c.length)}#{first}", *more.map { |m| "#{' ' * (w + 4)}#{m}" }].join("\n")
          end
        end.join("\n")
      end

      # Below an entry: its category, the index. The label is what to type:
      # 'help <category>' unless a topic has that name.
      def entry_nav(f, e, role)
        return nil unless categories.key?(e.category.to_s)

        title = category_title(e.category).downcase
        typed = (x = find(title, role)) && !x.command? ? "help category #{title}" : "help #{title}"
        nav(f, "More: #{f.command(link("help category #{e.category.tr('_', ' ')}", typed))}", cmd_link(f, "help"))
      end

      # Usage, one form a line: "attack <who> | attack <who> <dir>" is two
      # (split only where every form starts with the command, so "remove |
      # disable <technique>" stays whole); a line too long still wraps.
      def syntax_lines(f, syn, cmd = nil)
        syn.flat_map { |s| s.to_s.split("\n") }.flat_map { |s| forms(s, cmd) }.map do |s|
          f.wrap(f.command(ANSI.escape(s)), indent: 2)
        end.join("\n")
      end

      def forms(s, cmd)
        parts = []
        depth = 0
        cur = +""
        s.each_char do |ch|
          depth += 1 if "[<(".include?(ch)
          depth -= 1 if "]>)".include?(ch)
          if ch == "|" && depth.zero?
            parts << cur.strip
            cur = +""
          else
            cur << ch
          end
        end
        parts << cur.strip
        parts.reject!(&:empty?)
        word = cmd || parts.first.to_s.split.first
        return [s.strip] if parts.size < 2 || word.nil? || !parts.all? { |p| p.split.first == word }

        parts
      end

      ROLE_NAME = { "build" => "builders and up", "admin" => "admins and the owner", "owner" => "the owner" }.freeze

      # The page for what a player typed after 'help'.
      def page(f, query, role, actor = nil)
        q = query.to_s.strip
        return index_page(f, role) if q.empty?
        return topics_page(f, role) if q.casecmp?("topics")
        return topics_page(f, role, q.sub(/\Atopics\s+/i, "")) if q.match?(/\Atopics\s+\S/i)
        # 'help category <name>': the category, whatever topic shares its name
        if (m = q.match(/\Acategory\s+(.+)\z/i)) && (cat = category_for(m[1]))
          return category_page(f, cat, role, also: find(m[1], role)&.then { |x| x.command? ? x : nil })
        end
        return search_page(f, q.sub(/\Asearch\s*/i, ""), role) if q.match?(/\Asearch(\s|\z)/i)

        # 'help command <name>': the command itself, whatever else shares its name
        if (m = q.match(/\A(?:command|cmd)\s+(\S+)\z/i)) && (cmd = @engine.commands.lookup(m[1].downcase, role.to_s)) && (ce = command_named(cmd.name, role))
          return entry_page(f, ce, role)
        end
        # a topic first, then a category ('help combat': the subject), then a command
        e = find(q, role)
        # statistics, resources, skills, techniques, states: by name,
        # before a command it only abbreviates; beside a topic or command of
        # the same name, a line says how to ask for them
        refs = reference.find(q, actor)
        if refs.any? && (e.nil? || reference.split_kind(reference.clean(q))[0] || (e.command? && !e.names.include?(q.downcase.tr(" ", "_"))))
          page = reference.page(f, refs.first, actor, others: refs.drop(1))
          return page unless refs.first.kind == "resource"

          # (what one does about it: 'refuel' beside Fuel)
          about = search(refs.first.name, role).first(6)
          return about.empty? ? page : f.lines(page, "", f.wrap("#{f.c(:label, 'Related:')} #{about.map { |h| h.command? ? f.command(link("help #{h.id}", h.id)) : topic_link(f, h, role) }.join(', ')}"))
        end
        if (e.nil? || e.command?) && (cat = category_for(q))
          return category_page(f, cat, role, also: e)
        end

        if e
          page = entry_page(f, e, role, nav: false)
          # a topic whose word is also (or abbreviates) a command: that command's use too
          cmd = @engine.commands.lookup(q.downcase, role.to_s)
          if !e.command? && cmd && !cmd.hidden? && (ce = command_named(cmd.name, role)) && Array(e.syntax).empty? && command_rows(e).none? { |c, _| c.split.first == cmd.name }
            page = f.lines(page, "", f.subheader("Usage: #{cmd.name}"), syntax_lines(f, Array(ce.syntax), ce.id),
                           f.wrap(f.c(:dim, "More: #{cmd_link(f, "help command #{cmd.name}")}"), indent: 2))
          end
          also = refs.empty? ? nil : f.wrap(f.c(:dim, "Also: #{refs.map { |h| cmd_link(f, "help #{h.kind} #{h.name.downcase}") }.join(', ')}"))
          return f.lines(page, *([("" if also), also].compact), "", entry_nav(f, e, role))
        end
        hits = search(q, role)
        none = @p.messages.render("help.not_found", { query: ANSI.escape(q) }, format: f).sub("No help on", "No help found on")
        return none if hits.empty?

        f.lines(none, f.wrap("#{f.c(:label, 'Related:')} #{hits.first(12).map { |h| h.command? ? f.command(link("help #{h.id}", h.id)) : topic_link(f, h, role) }.join(', ')}"))
      end

      # The least role a capability needs (nil or "": anyone): to compare
      # two entries' permissions.
      def self.need(cap)
        return 0 if cap.nil? || cap.to_s.empty?

        Permissions::ROLES.index { |r| Permissions.allowed?(r, cap.to_s) } || Permissions::ROLES.size
      end

      def self.stricter(a, b) = need(a) >= need(b) ? a : b

      # Whether a role may read (and so list or edit) a record (1.0.0): the
      # one rule for the Studio's record routes and the in-game record
      # commands. A help file needs the strictest of its own permission, the
      # entry in force under that id and the command of that name; any other
      # record, nothing more than reaching it.
      #
      # A private notes board (a note_board record with a private scope or
      # members) is for the notes staff role only, so its name, members and
      # settings never show to builders (docs/NOTES.md#security).
      def self.record_readable?(engine, can, type, id, rec)
        return can.call(Notes.staff_role(engine)) if type.to_s == "note_board" && Notes.private_board_record?(rec)
        return true unless type.to_s == "help_topic"

        id = id.to_s.downcase
        perms = [rec.is_a?(Hash) ? rec["permission"] : nil, engine.presentation.help.entries[id]&.permission,
                 engine.commands.find(id)&.capability]
        need = perms.compact.map(&:to_s).reject(&:empty?).max_by { |c| need(c) }
        need.nil? || can.call(need)
      end

      # The help category a command is listed under.
      def category_of_command(c)
        meta = HelpTopics.command_meta(c.name)
        return meta[:category] if meta[:category]

        cat = NAME_CATEGORY.find { |re, _| re.match?(c.name) }&.last
        cat ||= "building" if c.capability.to_s == "build"
        cat ||= "administration" if %w[admin owner].include?(c.capability.to_s)
        cat || COMMAND_CATEGORY[c.category.to_s] || "getting_started"
      end

      private

      def system_on?(name)
        return true unless name

        sys = @engine.respond_to?(name) ? @engine.public_send(name) : nil
        sys.nil? || !sys.respond_to?(:enabled?) || sys.enabled?
      end

      def merge(out, e)
        prev = out[e.id]
        if prev&.command? && !e.command?
          # a topic and a command of one name: one page, the command's syntax with the topic's text
          e = e.dup
          e.syntax = Array(e.syntax).empty? ? prev.syntax : e.syntax
          e.aliases = (Array(e.aliases) + prev.aliases).uniq
          e.category ||= prev.category
          e.related = (Array(e.related) + Array(prev.related)).uniq
          e.details ||= prev.details
        end
        if prev
          # an override never lowers who may read: the stricter of the two permissions stands,
          # so a topic, a pack's or a Studio record can't open a staff command's page to players
          strict = Help.stricter(prev.permission, e.permission)
          unless strict == e.permission
            e = e.dup
            e.permission = strict
          end
        end
        if e.category.nil?
          # no category given: an earlier entry's (a topic replacing one), the category of its name, or Getting Started
          e = e.dup
          e.category = prev&.category || category_for(e.id) || "getting_started"
        end
        out[e.id] = e
      end

      def command_entry(c)
        meta = HelpTopics.command_meta(c.name)
        cat = category_of_command(c)
        args = c.usage.to_s.scan(/<([^<>]+)>/).flatten.uniq.to_h { |a| ["<#{a}>", (meta[:arguments] || {})["<#{a}>"] || a.tr("_", " ")] }
        args.merge!(meta[:arguments] || {})
        # the help text's first sentence (of its first line) is the summary;
        # a longer help text is the entry's body
        full = c.help.to_s.strip
        first = full.lines.first.to_s.strip
        summary = first.split(/(?<=[.!?])\s+(?=[A-Z'"(])/, 2).first.to_s
        body = summary == full ? nil : full
        Entry.new(id: c.name, title: c.name, aliases: c.aliases, category: meta[:category] || cat, summary: summary,
                  text: [body, meta[:text]].compact.join("\n\n"), syntax: meta[:syntax] || [c.usage.to_s.empty? ? c.name : c.usage.to_s], arguments: args,
                  requirements: meta[:requirements], examples: meta[:examples] || [], related: meta[:related] || [],
                  keywords: meta[:keywords] || [], permission: c.capability.to_s, kind: :command, source: "command", commands: meta[:commands] || [],
                  details: details(:command, c.name) || HelpDetails.command(c.name))
      end

      def topic_entry(id, h, source)
        g = ->(k) { h[k] || h[k.to_s] }
        text = g.(:text).to_s
        summary = g.(:summary) || text.strip.split(/(?<=[.!?])\s/, 2).first.to_s.tr("\n", " ").squeeze(" ")
        Entry.new(id: id.to_s.downcase, title: g.(:title) || id.to_s.tr("_", " "), aliases: Array(g.(:aliases)).map { |a| a.to_s.downcase },
                  category: g.(:category)&.to_s, summary: summary, text: text,
                  syntax: Array(g.(:syntax)), arguments: g.(:arguments).is_a?(Hash) ? g.(:arguments).transform_keys(&:to_s) : {},
                  requirements: g.(:requirements), examples: Array(g.(:examples)), related: Array(g.(:related)).map(&:to_s),
                  keywords: Array(g.(:keywords)).map(&:to_s), permission: (g.(:permission) || "play").to_s, kind: :topic, source: source,
                  commands: g.(:commands).is_a?(Hash) ? g.(:commands).to_a : Array(g.(:commands)),
                  details: g.(:details) || details(:topic, id.to_s.downcase) || (HelpDetails.topic(id) if source == "engine"))
      end

    end
  end
end
