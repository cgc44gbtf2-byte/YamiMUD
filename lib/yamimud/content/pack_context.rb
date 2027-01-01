# frozen_string_literal: true

module YamiMUD
  module Content
    # The `self` of a content pack's Ruby files. Everything a pack declares is
    # staged here first and only registered with the engine once the whole
    # pack evaluated successfully, so a broken pack (or a broken reload)
    # never leaves the engine half-configured.
    #
    # Content packs are trusted code written by the game's developers and
    # loaded from disk by the operator. Nothing in-game can create or edit them.
    #
    # The methods here are the core of the pack DSL; each game system adds its
    # own (the included modules, one per document in docs/). All are public
    # API (docs/STABILITY.md).
    #
    #   # content/greeter/pack.rb
    #   command "wave", help: "Wave to the room." do |ctx|
    #     ctx.room.broadcast("#{ctx.actor.pn} waves.")
    #   end
    #   on(:character_login) { |e| e[:character].send_text("Good to see you.") }
    #   every(600) { |api| api.announce("The bell tolls.") }
    #
    # Errors:: ContentError, naming the pack, for a declaration that is wrong;
    #          the pack is not loaded, or the version before it stays.
    # Thread-safety:: packs load on the game loop.
    # Persistence:: none: a declaration lasts until the pack is unloaded.
    class PackContext
      include RPG::PackDSL
      include Gear::PackDSL
      include Combat::PackDSL
      include Vehicles::PackDSL
      include Economy::PackDSL
      include Appearance::PackDSL
      include Companions::PackDSL
      include Parties::PackDSL
      include Notes::PackDSL
      include Extraction::PackDSL
      include Territory::PackDSL
      include Warfare::PackDSL
      include Construction::PackDSL
      include Achievements::PackDSL
      include Property::PackDSL
      include Mapping::PackDSL
      include Environs::PackDSL

      # What the pack has declared so far (the loader reads these).
      attr_reader :pack_name, :root, :definitions, :commands, :hooks, :channels, :kinds, :timers, :msdp_variables, :gmcp_packages

      def initialize(pack_name, root, earlier_packs = [])
        @pack_name = pack_name
        @earlier_packs = earlier_packs.map(&:to_s) - [pack_name.to_s]
        @root = File.realpath(root)
        @definitions = []
        @commands = []
        @hooks = []
        @channels = []
        @kinds = []
        @timers = []
        @msdp_variables = []
        @gmcp_packages = []
        @included = Set.new
        (Registry::BUILTIN_KINDS - %i[help_topic help_details help_category presentation_theme message_template combat_narration web_theme web_client
                                  map_space map_layer map_marker_type map_marker map_overlay map_sketch transport_service world_level] -
           (Environs::Schema::KINDS + Environs::Schema::PACK_KINDS).map(&:to_sym)).each { |k| add_kind_method(k) }
      end

      # -- definitions -------------------------------------------------------

      # Declares one definition of a kind; +item_template :sword do ... end+ and
      # the like are this with the kind filled in. The block's setters become
      # attributes, its procs hooks. Returns the Definition.
      def define(kind, id, **attrs, &block)
        defn = Definition.new(kind: kind, id: id, pack: pack_name)
        attrs.each { |k, v| defn.attributes[k.to_sym] = v }
        builder = defn.kind == :behavior ? BehaviorBuilder.new(defn) : DefinitionBuilder.new(defn)
        builder.instance_eval(&block) if block
        @definitions << defn
        defn
      end

      # Declares a new content kind and a DSL method of the same name, e.g.
      #   define_kind :spell
      #   spell :fireball do ... end
      def define_kind(kind)
        kind = kind.to_sym
        @kinds << kind
        add_kind_method(kind)
        kind
      end

      # help_topic :rules, "Be kind."  or  help_topic :rules, summary: "...", text: "...",
      # title:, aliases: [...], category: :roleplay, syntax: [...],
      # arguments: { "<name>" => "..." }, requirements: "...", examples: [...],
      # related: [...], keywords: [...], permission: :build (docs/HELP.md)
      def help_topic(id, text = nil, **attrs, &block)
        text = attrs.delete(:text) || text
        define(:help_topic, id, text: text, **attrs, &block)
      end

      # Takes a score section away (one of this pack's, or the engine's).
      def remove_score_section(id) = define(:score_section, id, remove: true)

      # A help category (1.0.0): help_category :crafting, title: "Crafting", order: 70
      def help_category(id, title: nil, order: nil, description: nil)
        define(:help_category, id, title: title, order: order, description: description)
      end

      # A colour theme (1.0.0): presentation_theme :ember, base: :default,
      # roles: { heading: "{bold}{bred}", border: "{red}" } (docs/PRESENTATION.md)
      # style: { header: :box, bars: :shades, ... } (Presentation::Theme::STYLE)
      # default: true makes it what the theme "default" is in this
      # game: what players who chose none see ("classic" stays the engine's).
      # palette: { cyan: "#c9a0a8" } what the plain colours look like in it,
      # for clients with more than sixteen (everything written with {cyan}
      # follows, not only roles).
      def presentation_theme(id, roles: {}, base: :default, description: nil, style: nil, palette: nil, default: false)
        define(:presentation_theme, id, roles: Presentation::Theme.check!(roles, "theme #{id}"), base: base.to_s, description: description,
                                        style: Presentation::Theme.check_style!(style, "theme #{id}"),
                                        palette: palette && ANSI.check_palette!(palette, "theme #{id}"), default: default == true)
      end

      # A look for the web client (1.1.3): web_theme :nebula, name: "Nebula",
      # base: :science_fiction, colors: { background: "#05070d", accent: "#66ccff" },
      # combat: { you_hit: "#7fd88f" }, rarity: ["#aaaaaa", ...],
      # resources: { mana: "#4a7dff" }, font: :sans (docs/WEB_CLIENT.md).
      # Colours are "#rrggbb" and fonts are named: a theme is data, never
      # style sheets or scripts. default: true: what players who chose no
      # theme see.
      def web_theme(id, **attrs)
        define(:web_theme, id, **WebUI::Theme.check_theme!(id, attrs))
      end

      # How the web client presents this game (1.1.3): web_client
      # title: "...", tagline: "...", emblem: "YM", welcome: "...",
      # terms: { inventory: "Pack", party: "Fellowship" },
      # channels: { market: :trade } (docs/WEB_CLIENT.md)
      def web_client(**attrs)
        define(:web_client, pack_name.to_s.tr("-", "_"), **WebUI::Theme.check_client!(attrs))
      end

      # A message template overriding the engine's (1.0.0):
      # message_template "combat.defeat.you", "{bad}You fall.{x}" (docs/PRESENTATION.md)
      # (1.1.2) The rest of a description, shown under the line a page begins
      # with: help_details :skill, parrying: "...", riding: "..."
      # Kinds: command, topic, statistic, resource, skill, technique, state,
      # or a pack's own kind of reference page. A later pack's text for the
      # same page comes before an earlier one's (1.2.0).
      def help_details(kind, texts)
        raise ContentError, "help_details needs a kind and { id => text }" unless texts.is_a?(Hash)

        texts.each { |id, text| define(:help_details, "#{pack_name}:#{kind}:#{id}", subject: "#{kind}:#{id}", text: text.to_s.strip) }
      end

      def message_template(id, text)
        define(:message_template, id.to_s, text: Presentation::Messages.check!(text.to_s))
      end

      # Combat narration templates (Presentation::Narration):
      # combat_narration :grimjaw_bite, when: { creature: "zone:grimjaw", contact: :hit },
      #                  text: ["%{attacker} clamp%{s} down on %{location}!"]
      def combat_narration(id, when: {}, text: [])
        spec = Presentation::Narration.check!({ "when" => binding.local_variable_get(:when), "text" => text }, "combat_narration #{id}")
        define(:combat_narration, id, when: spec["when"], text: spec["text"])
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{e.message}"
      end

      # -- engine extension points ------------------------------------------

      # A command players can type. The block receives a Commands::Context and runs
      # on the game loop.
      #
      # opts:: help:, usage:, aliases:, category:, capability: (who may use it;
      #        "play", everyone, unless given; docs/COMMANDS.md lists them), hidden:
      #
      # Raises ContentError without a block.
      def command(name, **opts, &block)
        raise ContentError, "command #{name} needs a block" unless block

        @commands << [name.to_s, opts, block]
      end

      # Runs the block when the engine publishes an event: docs/reference/
      # API_REFERENCE.md lists them, examples/dsl_reference.rb shows what each
      # carries. The block receives the event (event[:character], ...). For a
      # before_ event, event.cancel!("why") refuses what was about to happen.
      #
      # priority:: higher runs earlier.
      def on(event, priority: 0, &block)
        raise ContentError, "on(:#{event}) needs a block" unless block

        @hooks << [event.to_sym, priority, block]
      end

      # A chat channel, with its command.
      def channel(name, **opts)
        @channels << [name.to_s, opts]
      end

      # An MSDP variable clients can REPORT/SEND. The block receives the
      # session and returns a string, number, array or hash:
      #   msdp_variable "HEALTH" do |session| session.character&.[](:hp) end
      def msdp_variable(name, &block)
        raise ContentError, "msdp_variable #{name} needs a block" unless block

        @msdp_variables << [name.to_s.upcase, block]
      end

      # A GMCP package this pack sends (api.gmcp) or takes
      # (on :gmcp), so that the server lists it among those it supports.
      # requires: configuration keys that must be set; enabled: false
      # registers it without listing it; a block is asked for each client
      # (it receives its Protocols::Client, or nil):
      #   gmcp_package "Desert.Weather", version: 2, requires: "world.weather"
      def gmcp_package(name, version: 1, enabled: true, requires: [], &available)
        begin
          Protocols::GmcpPackages.check!(name, version)
        rescue ContentError => e
          raise ContentError, "#{pack_name}: #{e.message}"
        end
        @gmcp_packages << [name.to_s, { version: version, enabled: enabled, requires: requires }, available]
      end

      # Runs the block every so many seconds (at least 0.1) while the pack is
      # loaded; it receives the ScriptAPI.
      def every(interval, name: nil, &block)
        raise ContentError, "every needs a block" unless block
        raise ContentError, "every interval must be >= 0.1 seconds" unless interval.to_f >= 0.1

        @timers << [interval.to_f, name, block]
      end

      # (1.1.2) Is that pack on, and before this one in game.content_packs?
      # For what a pack adds only beside another: pack?(:combat).
      def pack?(name) = @earlier_packs.include?(name.to_s)

      # Names the packs this one builds on. Each has to be in
      # game.content_packs before it; otherwise loading stops here and says
      # what is missing, not later with a definition nobody finds.
      def depends_on(*packs)
        missing = packs.flatten.map(&:to_s) - @earlier_packs
        (@dependencies ||= []).concat(packs.flatten.map(&:to_s))
        return if missing.empty?

        raise ContentError, "#{pack_name} needs #{missing.join(', ')}: put #{missing.size == 1 ? 'it' : 'them'} before #{pack_name} in game.content_packs"
      end

      def dependencies = @dependencies || []

      # Evaluates another Ruby file from inside this pack's directory.
      def include_file(relative)
        path = File.expand_path(relative, @root)
        real = File.realpath(path)
        raise ContentError, "#{relative} is outside the pack directory" unless real.start_with?("#{@root}/")
        return if @included.include?(real)

        @included << real
        instance_eval(File.read(real, encoding: "UTF-8"), real, 1)
      rescue Errno::ENOENT
        raise ContentError, "#{pack_name}: include_file #{relative} not found"
      end

      # Writes a line to the server log under the pack's name.
      def log(message) = Log.info("[#{pack_name}] #{message}")

      def inspect = "#<PackContext #{pack_name}>"

      private

      def add_kind_method(kind)
        define_singleton_method(kind) { |id, **attrs, &block| define(kind, id, **attrs, &block) }
      end
    end
  end
end
