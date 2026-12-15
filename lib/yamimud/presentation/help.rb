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
                         :examples, :related, :keywords, :permission, :kind, :source, keyword_init: true) do
        def command? = kind == :command
        def names = [id, title.to_s.downcase, *aliases].map { |n| n.to_s.downcase.tr(" ", "_") }.uniq
      end

      def initialize(presentation)
        @p = presentation
        @engine = presentation.engine
      end

      # -- the index ------------------------------------------------------------------------------------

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
        sig = [@engine.content.all(:help_topic).map(&:object_id), @p.records.object_id, @engine.commands.all.size]
        return @entries[1] if @entries && @entries[0] == sig

        out = {}
        @engine.commands.all.reject(&:hidden?).each { |c| out[c.name] = command_entry(c) }
        HelpTopics.all.each { |id, h| merge(out, topic_entry(id, h, "engine")) if system_on?(h[:system]) }
        @engine.content.all(:help_topic).each { |d| merge(out, topic_entry(d.id, d.attributes, "pack #{d.pack}")) }
        @p.records.all("help_topic").each { |r| merge(out, topic_entry(r.id, r.data.transform_keys(&:to_sym), "studio")) }
        @entries = [sig, out.freeze]
        out
      end

      # What a role may see.
      def visible(role) = entries.values.select { |e| Permissions.allowed?(role.to_s, e.permission.to_s.empty? ? nil : e.permission) }

      def find(word, role)
        w = word.to_s.downcase.strip.tr(" ", "_")
        return nil if w.empty?

        list = visible(role)
        list.find { |e| e.id == w } || list.find { |e| e.names.include?(w) } ||
          ((cmd = @engine.commands.lookup(w, role.to_s)) && list.find { |e| e.command? && e.id == cmd.name })
      end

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
                  summary: e.summary.to_s.downcase, body: [e.text, Array(e.syntax).join(" "), Array(e.examples).join(" ")].join(" ").downcase }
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

      def index_page(f, role)
        counts = visible(role).group_by(&:category).transform_values(&:size)
        rows = categories.filter_map do |id, c|
          n = counts[id].to_i
          [f.command(id.tr("_", " ")), c["title"], n.to_s] if n.positive?
        end
        f.lines(f.header("Help"),
                f.wrap("New here? Type #{f.command('help newplayer')}. Help on anything: #{f.command('help <topic>')}; " \
                       "find it: #{f.command('help search <words>')}; every topic: #{f.command('help topics')}."),
                "", f.subheader("Categories"), f.table(rows, headers: %w[Type Category Entries], align: %i[l l r]),
                "", @p.messages.render("help.footer", {}, format: f))
      end

      # also: a command of the category's name, pointed to.
      def category_page(f, cat, role, also: nil)
        list = in_category(cat, role)
        topics = list.reject(&:command?)
        cmds = list.select(&:command?)
        parts = [f.header(category_title(cat), "#{list.size} entries")]
        if also
          syn = Array(also.syntax).first.to_s
          parts << f.wrap("#{f.c(:label, 'Command:')} #{f.command(ANSI.escape(syn.length > 50 ? also.id : syn))} - " \
                          "#{also.summary.to_s.sub(/\.\z/, '')}. #{f.hint("'help command #{also.id}' for more.")}")
        end
        desc = categories.dig(cat.to_s, "description")
        parts << f.wrap(desc) if desc
        unless topics.empty?
          parts += ["", f.subheader("Topics"), f.table(topics.map { |e| [f.command(e.id), e.summary.to_s] })]
        end
        unless cmds.empty?
          parts += ["", f.subheader("Commands")]
          parts << (f.style.compact? ? f.wrap(cmds.map { |e| f.command(e.id) }.join(", "), indent: 2) : f.table(cmds.map { |e| [f.command(e.id), e.summary.to_s] }))
        end
        f.lines(*parts)
      end

      def topics_page(f, role)
        topics = visible(role).reject(&:command?)
        groups = topics.group_by(&:category)
        w = topics.map { |e| e.id.length }.max.to_i
        parts = [f.header("Help topics", "#{topics.size} topics")]
        categories.each do |id, c|
          list = groups[id] or next
          parts += ["", f.subheader(c["title"]), f.table(list.sort_by(&:id).map { |e| [f.command(e.id), e.summary.to_s] }, min: [w])]
        end
        parts += ["", f.hint("'help <topic>' to read one; 'help <category>' for a category's commands too.")]
        f.lines(*parts)
      end

      def search_page(f, query, role)
        hits = search(query, role)
        return f.lines(f.header("Search: #{query}"), @p.messages.render("help.not_found", { query: query }, format: f)) if hits.empty?

        # (the category column only where there is room for it)
        wide = f.width >= 100 || f.style.screen_reader
        rows = hits.first(25).map { |e| [f.command(e.id), *(wide ? [category_title(e.category)] : []), e.summary.to_s] }
        more = hits.size > 25 ? f.hint("#{hits.size - 25} more: add words to narrow the search.") : nil
        f.lines(f.header("Search: #{query}", "#{hits.size} found"), f.table(rows, headers: wide ? %w[Entry Category Summary] : %w[Entry Summary]), more)
      end

      def entry_page(f, e, role)
        parts = [f.header(e.title.to_s.upcase, category_title(e.category))]
        parts << f.wrap(e.summary.to_s) unless e.summary.to_s.empty? || e.text.to_s.strip.start_with?(e.summary.to_s.strip)
        if (syn = Array(e.syntax)).any?
          parts += ["", f.subheader("Syntax"), syntax_lines(f, syn)]
        end
        args = e.arguments.is_a?(Hash) ? e.arguments.reject { |k, v| k.to_s.include?("|") || k.to_s.delete("<>").tr("_", " ") == v.to_s } : {}
        if args.any? && !f.style.compact?
          parts += ["", f.subheader("Arguments"), f.kv(args.map { |k, v| [ANSI.escape(k.to_s), v] })]
        end
        parts += ["", f.kv([["Requires", e.requirements]], indent: 0)] if e.requirements && !e.requirements.to_s.empty?
        parts += ["", f.wrap(e.text.to_s.rstrip)] unless e.text.to_s.strip.empty?
        if (ex = Array(e.examples)).any? && !f.style.compact?
          parts += ["", f.subheader("Examples"), f.list(ex.map { |x| "#{f.c(:dim, '>')} #{f.command(ANSI.escape(x))}" }, bullet: false)]
        end
        rel = Array(e.related).select { |r| find(r, role) }
        meta = []
        meta << ["Aliases", e.aliases.join(", ")] if Array(e.aliases).any?
        meta << ["Related", rel.join(", ")] if rel.any?
        meta << ["Who", ROLE_NAME[e.permission.to_s]] if e.permission && e.permission.to_s != "play"
        parts += ["", f.kv(meta, indent: 0)] unless meta.empty?
        f.lines(*parts)
      end

      # Usage lines, wrapped: a long list of choices breaks after its bars.
      def syntax_lines(f, syn)
        syn.map do |s|
          s = s.to_s
          s = s.gsub("|", " | ") if s.length > f.width - 4
          f.wrap(f.command(ANSI.escape(s)), indent: 2)
        end.join("\n")
      end

      ROLE_NAME = { "build" => "builders and up", "admin" => "admins and the owner", "owner" => "the owner" }.freeze

      # The page for what a player typed after 'help'.
      def page(f, query, role)
        q = query.to_s.strip
        return index_page(f, role) if q.empty?
        return topics_page(f, role) if q.casecmp?("topics")
        return search_page(f, q.sub(/\Asearch\s*/i, ""), role) if q.match?(/\Asearch(\s|\z)/i)

        # 'help command <name>': the command itself, whatever else shares its name
        if (m = q.match(/\A(?:command|cmd)\s+(\S+)\z/i)) && (cmd = @engine.commands.lookup(m[1].downcase, role.to_s)) && (ce = find(cmd.name, role))
          return entry_page(f, ce, role)
        end
        # a topic first, then a category ('help combat': the subject), then a command
        e = find(q, role)
        if (e.nil? || e.command?) && (cat = category_for(q))
          return category_page(f, cat, role, also: e)
        end

        if e
          page = entry_page(f, e, role)
          # a topic whose word is also (or abbreviates) a command: that command's use too
          cmd = @engine.commands.lookup(q.downcase, role.to_s)
          if !e.command? && cmd && !cmd.hidden? && (ce = find(cmd.name, role)) && ce.command? && !Array(e.syntax).include?(Array(ce.syntax).first)
            page = f.lines(page, "", f.subheader("Command: #{cmd.name}"), f.list(Array(ce.syntax).map { |s| f.command(ANSI.escape(s)) }, bullet: false),
                           f.wrap(ce.summary.to_s, indent: 2))
          end
          return page
        end
        hits = search(q, role)
        none = @p.messages.render("help.not_found", { query: ANSI.escape(q) }, format: f).sub("No help on", "No help found on")
        return none if hits.empty?

        f.lines(none, "#{f.c(:label, 'Related:')} #{hits.first(12).map { |h| f.command(h.id) }.join(', ')}")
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
        end
        if prev
          # (1.0.0) an override never lowers who may read: the stricter of the two permissions stands,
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
                  text: [body, meta[:text]].compact.join("\n\n"), syntax: [c.usage.to_s.empty? ? c.name : c.usage.to_s], arguments: args,
                  requirements: meta[:requirements], examples: meta[:examples] || [], related: meta[:related] || [],
                  keywords: meta[:keywords] || [], permission: c.capability.to_s, kind: :command, source: "command")
      end

      def topic_entry(id, h, source)
        g = ->(k) { h[k] || h[k.to_s] }
        text = g.(:text).to_s
        summary = g.(:summary) || text.strip.split(/(?<=[.!?])\s/, 2).first.to_s.tr("\n", " ").squeeze(" ")
        Entry.new(id: id.to_s.downcase, title: g.(:title) || id.to_s.tr("_", " "), aliases: Array(g.(:aliases)).map { |a| a.to_s.downcase },
                  category: g.(:category)&.to_s, summary: summary, text: text,
                  syntax: Array(g.(:syntax)), arguments: g.(:arguments).is_a?(Hash) ? g.(:arguments).transform_keys(&:to_s) : {},
                  requirements: g.(:requirements), examples: Array(g.(:examples)), related: Array(g.(:related)).map(&:to_s),
                  keywords: Array(g.(:keywords)).map(&:to_s), permission: (g.(:permission) || "play").to_s, kind: :topic, source: source)
      end
    end
  end
end
