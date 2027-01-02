# frozen_string_literal: true

require "stringio"
require "tmpdir"

module YamiMUD
  module Content
    # Checks content packs without a server (0.29.0): `bin/yamimud
    # --check-content [PACKS]`, `rake content:check`. A builder runs it
    # before handing packs to an operator, an operator before a reload or a
    # copyover.
    #
    # The packs are loaded into a throwaway engine on a temporary data
    # directory, with no listeners, sandbox or Studio, exactly as a server
    # would load them. Then everything that would go wrong later is
    # reported:
    #
    #   - errors and warnings logged while the packs load (a pack that
    #     fails, an unknown option, a missing behaviour...)
    #   - each system's own definition problems (statistics, resources,
    #     combat, equipment, economy, appearance, vehicles, companions)
    #   - every area and the geography through the Studio's validator
    #     (exits to missing rooms, resets of missing prototypes, ...)
    #   - world integrity and NPCs naming behaviours no pack defines
    #   - (1.0.11) names several packs define (Content::Names)
    #
    # It never touches the configured data directory, so it can run beside
    # a live server.
    class Checker
      Finding = Struct.new(:severity, :where, :message) do
        def to_s = format("%-7s %-24s %s", severity, where, message)
      end

      SYSTEMS = %i[rpg combat gear economy appearance vehicles companions parties notes extraction territories properties mapping environs].freeze

      attr_reader :findings, :packs, :areas

      def initialize(config, packs: nil)
        @config = config
        @packs = packs || Array(config["game.content_packs"])
        @findings = []
        @areas = 0
      end

      def errors = @findings.select { |f| f.severity == "error" }
      def warnings = @findings.select { |f| f.severity == "warning" }
      def ok?(strict: false) = errors.empty? && (!strict || warnings.empty?)

      def run
        Dir.mktmpdir("yamimud-check") do |tmp|
          log = StringIO.new
          previous = Log.logger
          Log.logger = ::Logger.new(log).tap { |l| l.formatter = Log::FORMATTER }
          engine = nil
          begin
            engine = Engine.new(throwaway_config(tmp)).boot!
            inspect_engine(engine)
          rescue StandardError, ScriptError => e
            add("error", "boot", "#{e.class}: #{e.message}")
          ensure
            begin
              engine&.shutdown!
            rescue StandardError
              nil
            end
            Log.logger = previous
          end
          read_log(log.string)
        end
        @findings.uniq!
        self
      end

      def report
        lines = ["Checked #{@packs.size} pack#{'s' unless @packs.size == 1} (#{@packs.join(', ')}), #{@areas} area#{'s' unless @areas == 1}."]
        lines.concat(@findings.sort_by { |f| [{ "error" => 0, "warning" => 1 }.fetch(f.severity, 2), f.where] }.map(&:to_s))
        notes = @findings.count { |f| f.severity == "note" }
        lines << "#{errors.size} error#{'s' unless errors.size == 1}, #{warnings.size} warning#{'s' unless warnings.size == 1}" \
                 "#{notes.positive? ? ", #{notes} note#{'s' unless notes == 1}" : ''}."
        lines.join("\n")
      end

      private

      def add(severity, where, message) = @findings << Finding.new(severity, where.to_s, message.to_s)

      # The operator's settings (content, game and system sections), on a
      # temporary data directory, with nothing listening.
      def throwaway_config(tmp)
        data = Config.deep_merge(@config.instance_variable_get(:@data), {
                                   "game" => { "content_packs" => @packs, "content_pinning" => "off",
                                               "content_dir" => @config.path_for("game.content_dir") },
                                   "network" => { "host" => "127.0.0.1", "port" => 0 },
                                   "storage" => { "data_dir" => File.join(tmp, "data"), "backup_dir" => File.join(tmp, "backups"),
                                                  "fallback_dir" => File.join(tmp, "fallback"), "fsync" => false,
                                                  "backup_on_shutdown" => false },
                                   "security" => { "landlock" => "off", "hash_workers" => 0 },
                                   "logging" => { "enabled" => false },
                                   "tls" => { "enabled" => false }, "websocket" => { "enabled" => false },
                                   "studio" => { "enabled" => false },
                                   # no release copied into the throwaway directory: it is
                                   # read-only there, and only root could remove it afterwards
                                   "deployment" => { "enabled" => false },
                                   "metrics" => { "http" => { "enabled" => false } }
                                 })
        Config.load(nil, root: tmp, overrides: data)
      end

      def inspect_engine(engine)
        SYSTEMS.each do |name|
          sys = engine.respond_to?(name) ? engine.public_send(name) : nil
          defs = sys.respond_to?(:defs) ? sys.defs : nil
          next unless defs

          list = defs.respond_to?(:problems) ? defs.problems : (defs.respond_to?(:to_h) ? defs.to_h["problems"] : nil)
          Array(list).each { |p| add("error", name, p) }
        end
        # technique shortcuts: badly formed, a command's or two actions'
        Array(YamiMUD.best_effort("aliases") { engine.shortcuts.problems }).each { |p| add("error", "aliases", p) } if engine.respond_to?(:shortcuts)
        world = engine.world
        validator = Building::Validator.new(engine)
        world.areas.each_value do |area|
          @areas += 1
          r = validator.validate(area)
          r.errors.each { |m| add("error", "area #{area.key}", m) }
          r.warnings.each { |m| add("warning", "area #{area.key}", m) }
          r.infos.each { |m| add("note", "area #{area.key}", m) }
        end
        if validator.respond_to?(:validate_geography)
          r = validator.validate_geography(world.geography)
          Array(r&.errors).each { |m| add("error", "geography", m) }
          Array(r&.warnings).each { |m| add("warning", "geography", m) }
          Array(r&.infos).each { |m| add("note", "geography", m) }
        end
        # what packs declare for maps (the areas' own records are done above)
        Mapping::Checks.new(world, engine.mapping.defs).definitions.each { |sev, m| add(sev, "maps", m) if m.start_with?("pack:") }
        Environs::Checks.new(engine).definitions.each { |sev, m| add(sev, "environs", m) }
        report = world.integrity_report
        Array(report.is_a?(Hash) ? report.values.flatten : report).each { |m| add("error", "world", m) if m.is_a?(String) }
        missing = world.npcs.flat_map(&:behaviors).uniq.reject { |b| engine.content.get(:behavior, b) }
        missing.each { |b| add("error", "behaviours", "NPCs use behaviour #{b}, which no pack defines") }
        # names several packs define: a warning where no place
        # tells them apart, a note (listed, not counted) where each pack's
        # areas do
        Names.ambiguities(engine).each { |c| add(c[:contextual] ? "note" : "warning", "names", Names.describe(c)) }
      end

      # What the packs' loading logged (warnings and errors). A message's
      # own continuation lines (a validation error lists its problems one
      # per line) are kept; backtraces are not, nor incident numbers.
      # The world loader's own warnings about what the validator also
      # finds (and says more precisely, with the area): not repeated.
      AREA_DUPLICATES = /leads to missing room|refers to missing room|references unknown behaviour/

      def read_log(text)
        current = nil
        flush = lambda do
          next unless current

          sev, msg = current
          skip = msg.match?(/No owner account exists|bootstrap/) || (sev == "warning" && msg.match?(AREA_DUPLICATES))
          add(sev, "loading", msg) unless skip # (No owner...: a fresh data directory, not the packs)
          current = nil
        end
        text.each_line do |line|
          line = line.chomp
          if (m = line.match(/\A\d{4}-\S+ (\w+)\s+(.*)\z/))
            flush.call
            next unless %w[WARN ERROR FATAL].include?(m[1])

            current = [m[1] == "WARN" ? "warning" : "error", m[2].strip.sub(/\A\[incident \h+\] /, "")]
          elsif current && !line.strip.empty? && !line.match?(/:\d+:in [`']/)
            current[1] = "#{current[1]} #{line.strip}"
          end
        end
        flush.call
      end
    end
  end
end
