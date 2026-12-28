# frozen_string_literal: true

module YamiMUD
  module Deployment
    # (1.0.29) bin/yamimud started by hand in a folder whose game is
    # installed as releases. The folder's own copy is the version it was
    # first unpacked with: started directly it ran old code against the
    # current release's content, without the packs that need newer code. Or a
    # release's own copy, started without saying which data: a new, empty
    # world inside the release. Both are refused, with the right command.
    #
    # Not asked of a server the supervisor starts, a copyover, or any
    # offline command.
    module LaunchGuard
      module_function

      # nil, or why this copy must not be started.
      # explicit: --config or --root was given.
      def refusal(config, explicit:, code_root: YamiMUD::ROOT, version: YamiMUD::VERSION)
        return if ENV["YAMIMUD_SUPERVISOR_PID"].to_i.positive?
        return unless config["deployment.enabled"]

        code = real(code_root) or return
        return inside_a_release(code) if !explicit && real(config.root) == code && inside_a_release(code)

        layout = Layout.new(config)
        id = layout.current_release_id or return
        rel = real(layout.release_path(id)) or return
        return if rel == code

        installed = number(File.read(File.join(rel, "VERSION"))) or return
        return if (number(version) || installed) > installed # (a newer copy unpacked by hand: their choice)

        "this copy is YamiMUD #{version}, and #{id} is installed here (#{layout.current_link}). Starting this one would run old code " \
          "against the new release's content.\n#{instead(config, layout.current_link)}"
      rescue SystemCallError
        nil
      end

      def instead(config, current)
        "Start the installed release instead: with its service (systemctl start ...), or\n  " \
          "ruby #{File.join(current, 'bin', 'yamimud-supervisor')} --config #{config.path || File.join(config.root, 'config', 'yamimud.yml')} --root #{config.root}"
      end

      # <home>/releases/<id>, with <home>/current: a managed release.
      def inside_a_release(code)
        releases = File.dirname(code)
        home = File.dirname(releases)
        current = File.join(home, "current")
        return unless File.basename(releases) == "releases" && File.symlink?(current)

        "this copy is a release installed in #{home}, and was started without --config and --root: it would open a new, empty world " \
          "inside the release.\nStart it with its service (systemctl start ...), or\n  " \
          "ruby #{File.join(current, 'bin', 'yamimud-supervisor')} --config #{File.join(home, 'config', 'yamimud.yml')} --root #{home}"
      end

      def real(path) = (File.realpath(path) if path && File.exist?(path))

      def number(text)
        t = text.to_s.strip
        Gem::Version.new(t) if !t.empty? && Gem::Version.correct?(t)
      end
    end
  end
end
