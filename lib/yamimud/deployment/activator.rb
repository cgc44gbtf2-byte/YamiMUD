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

        unknown = expansions_unknown_to(dir)
        unless unknown.empty?
          return [false, "the world was expanded by #{unknown.join(', ')}, which release #{id}'s content packs don't have " \
                         "(the world can't go back to before an expansion except by restoring its pre-expansion backup)"]
        end

        [true, "schema #{data}"]
      end

      # Expansions applied to the world that a release's packs
      # don't know (packs the release doesn't ship are left out: rollback
      # doesn't change them). `packs` ({name => pack dir}) replaces the
      # release's own pack directories: in copy mode a rollback puts back
      # the packs kept in the undo records, and those are what will run.
      # Manifests that can't be read count as unknown (never compatible).
      def expansions_unknown_to(release_dir, packs: {})
        data_dir = @config.path_for("storage.data_dir") or return []
        ledger = begin
          JSON.parse(File.read(File.join(data_dir, World::SeedExpansion::APPLIED_FILE)))
        rescue Errno::ENOENT
          {}
        rescue JSON::ParserError
          return ["(the expansion ledger can't be read)"]
        end
        return [] unless ledger.is_a?(Hash)

        Array(@config["game.content_packs"]).map(&:to_s).flat_map do |n|
          pack = packs[n] || File.join(release_dir, "content", n)
          next [] unless File.directory?(pack)

          applied = ledger.keys.select { |k| k.start_with?("#{n}:") && ledger[k].is_a?(Hash) && ledger[k]["state"].to_s != "pending" }
          known = begin
            World::SeedExpansion.manifests(pack).map { |m| "#{n}:#{m['name']}" }
          rescue ContentError, JSON::ParserError
            []
          end
          applied - known
        end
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

      # A deployment is complete once it is recorded as last known
      # good: that write is the commit point of its verification. Every
      # later step (journal, content commit, supervisor state, migration
      # record) only finishes it, and recovery finishes it too; nothing
      # rolls back a deployment this names.
      def self.confirmed?(layout, dep_id)
        return false if dep_id.to_s.empty?

        doc = JSON.parse(File.read(layout.last_known_good_path))
        doc.is_a?(Hash) && doc["deployment"] == dep_id
      rescue Errno::ENOENT, JSON::ParserError
        false
      end

      def confirmed?(dep_id) = self.class.confirmed?(@layout, dep_id)

      # Everything after the commit point is done too (the content
      # commit, the migration record, the supervisor's state): written by
      # the supervisor as its last step, so the server never finalizes a
      # deployment the supervisor is still finishing.
      def mark_completed!(dep_id)
        doc = last_known_good
        return false unless doc && doc["deployment"] == dep_id
        return true if doc["completed_at"]

        AtomicFile.write(@layout.last_known_good_path, JSON.pretty_generate(doc.merge("completed_at" => Time.now.utc.iso8601)), fsync: true)
        true
      end

      def completed?(dep_id)
        doc = last_known_good
        doc && doc["deployment"] == dep_id && doc["completed_at"] ? true : false
      end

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

      # A request is bound to its deployment and lives for `ttl` seconds:
      # the supervisor refuses it once expired or cancelled (the server
      # cancels it when it stops waiting), and each request is handled
      # under its own lock, so a cancellation and an activation can never
      # cross: either the supervisor answered first, or it will refuse.
      def self.write_request!(layout, kind:, deployment:, release_id: nil, digest: nil, reason: nil, ttl: 30, extra: {})
        raise ValidationError, "unknown activation request #{kind}" unless KINDS.include?(kind)

        id = "req-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(4)}"
        doc = extra.transform_keys(&:to_s).merge(
          "id" => id, "kind" => kind, "deployment" => deployment, "release_id" => release_id, "digest" => digest,
          "reason" => reason, "pid" => Process.pid, "at" => Time.now.utc.iso8601(3), "expires_at" => (Time.now.utc + ttl).iso8601(3)
        ).compact
        layout.ensure_engine_directories!
        AtomicFile.write(File.join(layout.requests_dir, "#{id}.json"), JSON.generate(doc), fsync: true)
        id
      end

      def self.read_response(layout, id)
        return nil unless ID_PATTERN.match?(id.to_s)

        path = File.join(layout.responses_dir, "#{id}.json")
        doc = File.file?(path) ? JSON.parse(File.read(path)) : nil
        doc && doc["id"] == id ? doc : nil
      rescue JSON::ParserError
        nil
      end

      def self.request_lock(layout, id) = File.join(layout.requests_dir, "#{id}.lock")
      def self.tombstone(layout, id) = File.join(layout.requests_dir, "#{id}.cancel")

      # The server gives up on a request. Returns :cancelled (the supervisor
      # will refuse it), :answered (it answered first: read the response),
      # or :busy (being handled right now: ask again shortly).
      def self.cancel_request!(layout, id)
        return :answered if read_response(layout, id)

        File.open(request_lock(layout, id), File::RDWR | File::CREAT, 0o600) do |f|
          return :busy unless f.flock(File::LOCK_EX | File::LOCK_NB)

          return :answered if read_response(layout, id)

          AtomicFile.write(tombstone(layout, id), Time.now.utc.iso8601, fsync: true)
          FileUtils.rm_f(File.join(layout.requests_dir, "#{id}.json"))
        end
        :cancelled
      end

      # Carries out every pending request (the supervisor's tick). Each gets
      # a response; a request is never carried out twice, never after it
      # expired or was cancelled, and an activation only for the deployment
      # the server's journal says is activating.
      def process_requests!(expect_pid: nil)
        return [] unless File.directory?(@layout.requests_dir)

        Dir.children(@layout.requests_dir).sort.filter_map do |name|
          next unless name.end_with?(".json")

          rid = name.delete_suffix(".json")
          next unless ID_PATTERN.match?(rid)

          File.open(self.class.request_lock(@layout, rid), File::RDWR | File::CREAT, 0o600) do |lk|
            next unless lk.flock(File::LOCK_EX | File::LOCK_NB)

            path = File.join(@layout.requests_dir, name)
            req = begin
              JSON.parse(File.read(path))
            rescue JSON::ParserError, SystemCallError
              nil
            end
            next unless req.is_a?(Hash) && req["id"] == rid
            next if File.exist?(File.join(@layout.responses_dir, "#{rid}.json"))

            res = (refusal(req, expect_pid) || handle(req)).merge("deployment" => req["deployment"], "kind" => req["kind"])
            respond!(rid, res)
            File.delete(path) rescue nil # rubocop:disable Style/RescueModifier
            [req, res]
          end
        end
      end

      def refusal(req, expect_pid)
        if File.exist?(self.class.tombstone(@layout, req["id"]))
          return { "ok" => false, "error" => "request #{req['id']} was cancelled by the server" }
        end
        exp = begin
          Time.parse(req["expires_at"].to_s)
        rescue ArgumentError
          nil
        end
        return { "ok" => false, "error" => "request #{req['id']} expired at #{req['expires_at']} (stale)" } if exp.nil? || Time.now.utc > exp
        if expect_pid && req["pid"].to_i != expect_pid
          return { "ok" => false, "error" => "request from pid #{req['pid']}, not the supervised server (#{expect_pid})" }
        end
        j = Journal.new(@layout).current
        if req["kind"] == "activate" && !(j && j["id"] == req["deployment"] && j["state"] == "activating")
          return { "ok" => false, "error" => "deployment #{req['deployment']} is not the one activating (journal: #{j&.dig('id') || 'none'} #{j&.dig('state')})" }
        end
        if %w[rollback restore].include?(req["kind"]) && req["deployment"] && j && j["id"] != req["deployment"]
          return { "ok" => false, "error" => "deployment #{req['deployment']} is not the server's current one (#{j['id']})" }
        end
        nil
      end

      def respond!(id, res)
        AtomicFile.write(File.join(@layout.responses_dir, "#{id}.json"),
                         JSON.generate(res.merge("id" => id, "at" => Time.now.utc.iso8601)), fsync: true)
      end

      def handle(req)
        case req["kind"]
        when "activate" then activate!(req["release_id"], digest: req["digest"], deployment: req["deployment"])
        when "rollback"
          res = rollback!(req["release_id"], deployment: req["deployment"], reason: req["reason"])
          # (1.1.0: by whoever moved the link; a sandboxed server can't)
          res.merge("recorded" => ContentUndo.record_target!(self, @layout, res["release_id"]))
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
      # now. Target defaults to the release the deployment replaced (the
      # pointer's previous release, when the pointer is that deployment's:
      # its content was just put back, so code and content match), then
      # last known good. Refused when the schema doesn't match or can't be
      # read: restoring an older backup is an administrator's decision.
      def rollback!(target = nil, deployment: nil, reason: nil)
        @layout.ensure_directories!
        cur = @layout.current_release_id
        p = pointer
        if target.nil? && deployment && p["deployment"] == deployment && %w[activating activated].include?(p["state"]) &&
           p["previous"] && p["previous"] != cur &&
           File.directory?(@layout.release_path(p["previous"]))
          target = p["previous"]
        end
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
          # (1.0.30: like the releases to come, without what they leave out)
          (%w[bin lib content public config docs Rakefile Gemfile Gemfile.lock VERSION] - Classifier.left_out(root)).each do |e|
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
