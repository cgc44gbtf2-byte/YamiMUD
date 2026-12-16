# frozen_string_literal: true

module YamiMUD
  module Deployment
    # The privileged half of a deployment: promoting a validated tree into
    # releases/, moving the `current` link, and moving it back. Run by the
    # deployment supervisor (bin/yamimud-supervisor), which is not
    # sandboxed, on requests the game server writes into
    # deployment/engine/requests/; or by the server itself when it runs
    # without a supervisor and without the Landlock sandbox ("in-process").
    #
    # Every activation is recorded in deployment/supervisor/pointer.json
    # before and after the link moves, with the release it replaces, so an
    # interruption at any point is undone by `recover!`. Moving the link is
    # never success: a release is healthy only once the running server has
    # passed its health checks for the whole verification window
    # (Supervisor / Health record that).
    class Activator
      KINDS = %w[activate rollback restore maintenance].freeze
      ID_PATTERN = /\A[A-Za-z0-9._:-]{1,96}\z/

      attr_reader :layout, :config

      def initialize(config, layout = Layout.new(config))
        @config = config
        @layout = layout
      end

      # -- what a release is ------------------------------------------------

      # Static facts read from a release tree (no code from it is run).
      def self.release_facts(dir)
        read = lambda do |rel, re|
          path = File.join(dir, rel)
          File.file?(path) ? File.read(path, encoding: "utf-8")[re, 1] : nil
        rescue StandardError
          nil
        end
        { "version" => read.("lib/yamimud/version.rb", /VERSION\s*=\s*"([^"]+)"/),
          "schema" => read.("lib/yamimud/storage/migrator.rb", /CURRENT\s*=\s*(\d+)/)&.to_i,
          "copyover_format" => read.("lib/yamimud/engine/copyover.rb", /FORMAT\s*=\s*(\d+)/)&.to_i }
      end

      # The schema of the production data, or nil when it can't be read
      # (unknown is never treated as compatible).
      def data_schema
        dir = @config.path_for("storage.data_dir")
        meta = File.join(dir, Migrator::META)
        return nil unless File.file?(meta)

        doc = JSON.parse(File.read(meta))
        doc.is_a?(Hash) && doc["schema"].is_a?(Integer) ? doc["schema"] : nil
      rescue JSON::ParserError, SystemCallError
        nil
      end

      # Can release `id` run on the production data as it is now, without
      # migrating it either way? Returns [ok, reason].
      def compatible?(id)
        dir = @layout.release_path(id)
        return [false, "release #{id} does not exist"] unless File.directory?(dir)

        schema = self.class.release_facts(dir)["schema"]
        data = data_schema
        return [false, "the release's data schema can't be read"] unless schema
        return [false, "the production data schema can't be read (#{Migrator::META} missing or invalid)"] unless data
        return [false, "release #{id} uses data schema #{schema}; the production data is schema #{data}"] unless schema == data

        [true, "schema #{data}"]
      end

      # -- records ------------------------------------------------------------

      def pointer
        read_json(@layout.pointer_path) || {}
      end

      def write_pointer!(doc)
        AtomicFile.write(@layout.pointer_path, JSON.pretty_generate(doc), fsync: true)
        doc
      end

      def registry(id)
        return nil unless @layout.valid_release_id?(id)

        read_json(File.join(@layout.registry_dir, "#{id}.json"))
      end

      def register!(id, doc)
        AtomicFile.write(@layout.safe_join!(@layout.registry_dir, "#{id}.json"), JSON.pretty_generate(doc), fsync: true)
        doc
      end

      def last_known_good = read_json(@layout.last_known_good_path)

      # Records what is actually running as last known good (never what a
      # request said it would be).
      def record_last_known_good!(release_id:, version:, commit:, schema:, deployment: nil)
        path = release_id ? @layout.release_path(release_id) : YamiMUD::ROOT
        doc = { "release_id" => release_id, "version" => version, "commit" => commit, "schema" => schema,
                "path" => path, "deployment" => deployment, "verified_at" => Time.now.utc.iso8601 }.compact
        AtomicFile.write(@layout.last_known_good_path, JSON.pretty_generate(doc), fsync: true)
        if release_id && (reg = registry(release_id))
          register!(release_id, reg.merge("verified" => true, "verified_at" => doc["verified_at"]))
        end
        doc
      end

      # -- requests (written by the server, carried out here) -----------------

      def self.write_request!(layout, kind:, deployment:, release_id: nil, digest: nil, reason: nil)
        raise ValidationError, "unknown activation request #{kind}" unless KINDS.include?(kind)

        id = "req-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(4)}"
        doc = { "id" => id, "kind" => kind, "deployment" => deployment, "release_id" => release_id, "digest" => digest,
                "reason" => reason, "pid" => Process.pid, "at" => Time.now.utc.iso8601 }.compact
        layout.ensure_engine_directories!
        AtomicFile.write(File.join(layout.requests_dir, "#{id}.json"), JSON.generate(doc), fsync: true)
        id
      end

      def self.read_response(layout, id)
        return nil unless ID_PATTERN.match?(id.to_s)

        path = File.join(layout.responses_dir, "#{id}.json")
        File.file?(path) ? JSON.parse(File.read(path)) : nil
      rescue JSON::ParserError
        nil
      end

      # Carries out every pending request (the supervisor's tick). Each gets
      # a response; a request is never carried out twice.
      def process_requests!(expect_pid: nil)
        return [] unless File.directory?(@layout.requests_dir)

        Dir.children(@layout.requests_dir).sort.filter_map do |name|
          next unless name.end_with?(".json")

          path = File.join(@layout.requests_dir, name)
          req = begin
            JSON.parse(File.read(path))
          rescue JSON::ParserError, SystemCallError
            nil
          end
          File.delete(path) rescue nil # rubocop:disable Style/RescueModifier
          next unless req.is_a?(Hash) && ID_PATTERN.match?(req["id"].to_s)
          next if File.exist?(File.join(@layout.responses_dir, "#{req['id']}.json"))

          res = if expect_pid && req["pid"].to_i != expect_pid
                  { "ok" => false, "error" => "request from pid #{req['pid']}, not the supervised server (#{expect_pid})" }
                else
                  handle(req)
                end
          respond!(req["id"], res)
          [req, res]
        end
      end

      def respond!(id, res)
        AtomicFile.write(File.join(@layout.responses_dir, "#{id}.json"),
                         JSON.generate(res.merge("id" => id, "at" => Time.now.utc.iso8601)), fsync: true)
      end

      def handle(req)
        case req["kind"]
        when "activate" then activate!(req["release_id"], digest: req["digest"], deployment: req["deployment"])
        when "rollback" then rollback!(req["release_id"], deployment: req["deployment"], reason: req["reason"])
        when "restore" then restore!(deployment: req["deployment"], reason: req["reason"])
        when "maintenance" then { "ok" => true, "maintenance" => true, "release_id" => req["release_id"] }
        else { "ok" => false, "error" => "unknown request #{req['kind']}" }
        end
      rescue Error, SystemCallError => e
        { "ok" => false, "error" => e.message }
      end

      # -- the steps ------------------------------------------------------------

      # Promotes (if staged) and activates release `id` for a deployment.
      # The tree must match the validated digest, and the release must run
      # on the production data without migrating it (a migration goes
      # through maintenance instead).
      def activate!(id, digest:, deployment:, allow_schema_change: false)
        raise ValidationError, "invalid release id #{id.inspect}" unless @layout.valid_release_id?(id)
        raise ValidationError, "activation needs the validated digest" if digest.to_s.empty?

        @layout.ensure_directories!
        previous = @layout.current_release_id
        dir = @layout.promote_staged!(id, digest: digest)
        actual = Manifest.digest(dir)
        raise ValidationError, "release #{id} is not the validated tree (#{actual[0, 12]} != #{digest[0, 12]})" unless actual == digest

        unless allow_schema_change
          ok, why = compatible?(id)
          raise ValidationError, "release #{id} can't be hot-activated: #{why}" unless ok
        end
        facts = self.class.release_facts(dir)
        register!(id, (registry(id) || {}).merge("release_id" => id, "digest" => digest, "promoted_at" => Time.now.utc.iso8601)
                                          .merge(facts).merge("verified" => registry(id)&.dig("verified") == true))
        write_pointer!({ "state" => "activating", "deployment" => deployment, "candidate" => id, "previous" => previous,
                         "at" => Time.now.utc.iso8601 })
        @layout.activate!(id)
        doc = write_pointer!({ "state" => "activated", "deployment" => deployment, "candidate" => id, "previous" => previous,
                               "activated_at" => Time.now.utc.iso8601, "activated_mono" => nil })
        { "ok" => true, "release_id" => id, "previous" => previous, "pointer" => doc }
      end

      # Moves `current` back to a release that runs on the data as it is
      # now. Target defaults to last known good, then the pointer's
      # previous release. Refused when the schema doesn't match or can't
      # be read: restoring an older backup is an administrator's decision.
      def rollback!(target = nil, deployment: nil, reason: nil)
        @layout.ensure_directories!
        cur = @layout.current_release_id
        target ||= last_known_good&.dig("release_id")
        target = pointer["previous"] if target.nil? || target == cur
        raise ValidationError, "no release to roll back to" unless target
        raise ValidationError, "release #{target} is already current" if target == cur

        ok, why = compatible?(target)
        unless ok
          raise ValidationError, "rollback to #{target} refused: #{why}. Restoring an older backup is an administrator's " \
                                 "decision (stop the server; bin/yamimud --restore NAME)"
        end
        write_pointer!(pointer.merge("state" => "rolling_back", "rollback_to" => target, "at" => Time.now.utc.iso8601))
        @layout.activate!(target)
        doc = write_pointer!({ "state" => "rolled_back", "deployment" => deployment, "candidate" => cur, "previous" => target,
                               "current" => target, "reason" => reason, "at" => Time.now.utc.iso8601 })
        { "ok" => true, "release_id" => target, "from" => cur, "pointer" => doc }
      end

      # Puts back the release an activation replaced (activation or
      # copyover failed before the new release ran). Only when `current`
      # still names the candidate of that activation.
      def restore!(deployment: nil, reason: nil)
        p = pointer
        return { "ok" => true, "restored" => false, "detail" => "nothing to restore" } unless %w[activating activated].include?(p["state"])
        return { "ok" => false, "error" => "pointer belongs to deployment #{p['deployment']}" } if deployment && p["deployment"] && p["deployment"] != deployment

        cur = @layout.current_release_id
        prev = p["previous"]
        if prev && cur != prev && File.directory?(@layout.release_path(prev))
          @layout.activate!(prev)
        elsif prev.nil? && cur == p["candidate"]
          # first managed release: there was no link before
          FileUtils.rm_f(@layout.current_link) if File.symlink?(@layout.current_link)
        end
        write_pointer!(p.merge("state" => "restored", "current" => prev, "reason" => reason, "at" => Time.now.utc.iso8601))
        { "ok" => true, "restored" => true, "release_id" => prev }
      end

      # After an interruption (a supervisor or server killed mid-step):
      # an activation that never reached "activated" is undone.
      def recover!
        p = pointer
        case p["state"]
        when "activating" then restore!(deployment: p["deployment"], reason: "interrupted activation")
        when "rolling_back"
          @layout.activate!(p["rollback_to"]) if p["rollback_to"] && @layout.current_release_id != p["rollback_to"]
          write_pointer!(p.merge("state" => "rolled_back", "current" => p["rollback_to"]))
          { "ok" => true, "restored" => true }
        end
      end

      # The baseline: the release a first deployment can fall back to. When
      # the server runs from an unmanaged tree (no `current` yet), its engine
      # files are copied into releases/<id> and `current` set to it, so the
      # first update always has a verified release to return to.
      def register_baseline!(root: YamiMUD::ROOT)
        @layout.ensure_directories!
        return @layout.current_release_id if @layout.current_release_id

        facts = self.class.release_facts(root)
        id = @layout.sanitize_release_id("baseline-#{facts['version'] || 'unknown'}")
        dst = @layout.release_path(id)
        unless File.directory?(dst)
          tmp = "#{dst}.copy-#{Process.pid}"
          FileUtils.rm_rf(tmp)
          FileUtils.mkdir_p(tmp)
          %w[bin lib content public config docs Rakefile Gemfile Gemfile.lock VERSION].each do |e|
            src = File.join(root, e)
            FileUtils.cp_r(src, tmp, preserve: true) if File.exist?(src)
          end
          File.rename(tmp, dst)
          Manifest.freeze_tree!(dst)
        end
        digest = Manifest.digest(dst)
        register!(id, facts.merge("release_id" => id, "digest" => digest, "baseline" => true, "promoted_at" => Time.now.utc.iso8601))
        @layout.activate!(id)
        write_pointer!({ "state" => "baseline", "candidate" => id, "previous" => nil, "at" => Time.now.utc.iso8601 })
        id
      end

      private

      def read_json(path)
        return nil unless File.file?(path)

        doc = JSON.parse(File.read(path))
        doc.is_a?(Hash) ? doc : nil
      rescue JSON::ParserError, SystemCallError
        nil
      end
    end
  end
end
