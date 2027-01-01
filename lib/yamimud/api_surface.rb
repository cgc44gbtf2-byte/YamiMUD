# frozen_string_literal: true

require "json"
require "tmpdir"
require "fileutils"

module YamiMUD
  # The public surface of the engine (1.0.0): everything a content pack, a
  # client, an operator or a player relies on, read from the code. 1.x
  # releases may add to it, never remove or rename (docs/STABILITY.md).
  # `bin/gen-api-manifest` records it in test/fixtures/api.json;
  # test/unit/test_public_api.rb compares the two.
  #
  # Not required by `require "yamimud"`: a tool.
  module APISurface
    module_function

    PACKS = %w[example worldkit rpg resources equipment advancement combat appearance effects vehicles economy companions parties notes extraction territory property warfare construction achievements ascension skills skill_combat].freeze
    SYSTEM_FACADES = %w[rpg combat gear appearance vehicles parties notes extraction territories properties map].freeze

    def lib(*parts) = File.join(ROOT, "lib", "yamimud", *parts)
    def sources = Dir[File.join(ROOT, "lib", "yamimud", "**", "*.rb")].map { |f| File.read(f, encoding: "utf-8") }

    def extract
      {
        "version" => VERSION,
        "schema" => Migrator::CURRENT,
        "pack_dsl" => pack_dsl,
        "script_api" => script_api,
        "script_api_systems" => script_api_systems,
        "events" => events,
        "gmcp" => gmcp,
        "config" => config_keys,
        "launcher" => launcher_options,
        "commands" => commands
      }
    end

    # Public methods a class and the modules it mixes in define themselves,
    # less overrides of Object's own (inspect, to_s, ...). What else is
    # loaded must not change the answer: the content guard once made
    # Kernel#spawn public on every object, and ScriptAPI#spawn vanished
    # from an "everything but Object's" list once the guard was installed.
    def own_public_methods(klass)
      base = BasicObject.public_instance_methods + Kernel.public_instance_methods
      own = klass.ancestors.take_while { |a| a != Object }.flat_map { |m| m.public_instance_methods(false) }
      (own.uniq - base).map(&:to_s).sort
    end

    # What pack.rb can call (PackContext and each system's DSL module).
    def pack_dsl = own_public_methods(Content::PackContext)

    # What a hook's `api` offers (Content::ScriptAPI).
    def script_api = own_public_methods(Content::ScriptAPI)

    # The methods of api.rpg, api.combat, ... that the documentation, the
    # DSL examples and the bundled packs tell packs to use. (The objects
    # themselves are the systems; their other methods are not promised.)
    def script_api_systems
      text = (Dir[File.join(ROOT, "docs", "**", "*.md")] + Dir[File.join(ROOT, "examples", "**", "*.rb")] +
              Dir[File.join(ROOT, "content", "**", "*.rb")]).map { |f| File.read(f, encoding: "utf-8") }.join("\n")
      found = text.scan(/api\.(#{SYSTEM_FACADES.join('|')})\.([a-z_]+[?!]?)/).uniq
      found.group_by(&:first).transform_values { |l| l.map(&:last).sort }.sort.to_h
    end

    # Event names the engine and its systems publish (the extension hooks
    # packs subscribe to with `on`).
    def events
      sources.flat_map { |s| s.scan(/(?:publish|emit)\(\s*:([a-z_]+)/).flatten }.uniq.sort
    end

    GMCP_NAMESPACES = %w[Char Room Comm Core Client External Yami Companion Party Notes Extraction Territory Property War].freeze

    # GMCP packages: those the code sends by name, and those the
    # documentation promises clients (some names are built at run time,
    # like Companion.*, and are known from their documentation).
    def gmcp
      code = sources.flat_map { |s| s.scan(/(?:gmcp(?:_send)?|send_pkg)\([^)\n]*?"([A-Z][A-Za-z]*(?:\.[A-Z][A-Za-z]*)+)"/).flatten }
      docs = Dir[File.join(ROOT, "docs", "*.md")].flat_map do |f|
        File.read(f, encoding: "utf-8").scan(/`((?:#{GMCP_NAMESPACES.join('|')})(?:\.[A-Z][A-Za-z]*)+)`/).flatten
      end
      (code + docs).uniq.sort
    end

    def config_keys
      walk = ->(h, path = []) { h.flat_map { |k, v| v.is_a?(Hash) && !v.empty? ? walk.(v, path + [k]) : [(path + [k]).join(".")] } }
      walk.(Config::DEFAULTS).sort
    end

    def launcher_options
      File.read(File.join(ROOT, "bin", "yamimud")).scan(/o\.on\([^"]*"(--[a-z-]+)/).flatten.uniq.sort
    end

    # Every command (with every bundled pack) and its aliases.
    def commands
      Dir.mktmpdir("yamimud-api") do |root|
        FileUtils.cp_r(File.join(ROOT, "content"), root)
        cfg = Config.load(nil, root: root, overrides: {
                            "game" => { "content_packs" => PACKS, "start_room" => "sanctum:hall" },
                            "network" => { "host" => "127.0.0.1", "port" => 0 }, "logging" => { "enabled" => false },
                            "security" => { "landlock" => "off", "hash_workers" => 0 },
                            "tls" => { "enabled" => false }, "websocket" => { "enabled" => false }
                          })
        previous = Log.logger
        Log.null!
        engine = Engine.new(cfg).boot!
        begin
          engine.commands.all.to_h { |c| [c.name, c.aliases.sort] }
        ensure
          engine.shutdown!
          Log.logger = previous
        end
      end
    end

    # What `now` lacks of `was` (removed: a breaking change) and what it
    # has beyond it (added), per section.
    def compare(was, now)
      out = {}
      was.each do |section, old|
        cur = now[section]
        case old
        when Array
          out[section] = { "removed" => old - Array(cur), "added" => Array(cur) - old }
        when Hash
          rem = []
          add = []
          old.each do |k, v|
            if !cur.is_a?(Hash) || !cur.key?(k)
              rem << k
            elsif v.is_a?(Array)
              rem.concat((v - Array(cur[k])).map { |x| "#{k} #{x}" })
              add.concat((Array(cur[k]) - v).map { |x| "#{k} #{x}" })
            end
          end
          add.concat((cur.keys - old.keys).map(&:to_s)) if cur.is_a?(Hash)
          out[section] = { "removed" => rem, "added" => add }
        end
      end
      out
    end
  end
end
