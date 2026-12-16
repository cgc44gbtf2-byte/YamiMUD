# frozen_string_literal: true

module YamiMUD
  module Content
    # A content update across several packs, all or nothing (deployments).
    #
    # Content reaches the loader in one of two ways:
    #   release  game.content_dir is inside the `current` release link
    #            (e.g. current/content): the packs change when the link
    #            does; nothing is copied.
    #   copy     game.content_dir is a directory of its own: the changed
    #            packs are staged beside it as <pack>.deploy-next, then all
    #            swapped in together (and swapped back together).
    #
    # Before anything changes: every changed pack is evaluated from the new
    # files and validated against the live registries, and conflicts are
    # refused rather than resolved silently:
    #   - a configured pack the release removes (the configuration must
    #     change first; a live update never drops a pack);
    #   - content pinning: changed packs need the administrator's approval
    #     of their new digests (approve_pins), which are written to
    #     content.lock together with the swap and put back with it;
    #   - unpublished Studio drafts while the update changes packs' seed
    #     areas (publish or discard them first).
    # Seeded areas are never re-seeded: areas builders changed stay theirs,
    # and player data is not touched. Packs the release adds are reported,
    # not loaded (adding a pack is a configuration change).
    #
    # Applying reloads the changed packs in load order; if any fails, every
    # pack already reloaded is reloaded again from its previous files, the
    # files (or the link) and the pins are put back, and the error is
    # raised. When a previous version can't be restored either, the
    # transaction says so: the server then needs a copyover or a restart.
    class Transaction
      SUFFIX_NEXT = ".deploy-next"
      SUFFIX_PREV = ".deploy-prev"

      attr_reader :mode, :changed, :report

      # new_root / old_root: the release trees holding the new and the
      # previous content/ directories.
      def initialize(engine, new_root:, changes:, old_root: nil, approve_pins: false)
        @engine = engine
        @config = engine.config
        @new_root = new_root
        @old_root = old_root
        @changes = changes || {}
        @approve_pins = approve_pins
        configured = Array(@config["game.content_packs"]).map(&:to_s)
        @changed = configured & Array(@changes["changed"])
        @report = { "changed" => @changed, "added_not_loaded" => Array(@changes["added"]) - configured,
                    "removed" => Array(@changes["removed"]) }
        @mode = detect_mode
      end

      attr_reader :approve_pins

      def content_dir = File.expand_path(@config.path_for("game.content_dir"))

      def detect_mode
        cur = File.expand_path(@engine.deployment.layout.current_link)
        cd = content_dir
        cd == File.join(cur, "content") || cd.start_with?("#{cur}/") ? "release" : "copy"
      end

      # Problems that stop the update; [] when it can go ahead.
      def conflicts
        out = []
        gone = Array(@changes["configured_removed"])
        out << "the release removes configured pack(s) #{gone.join(', ')}; remove them from game.content_packs first" unless gone.empty?
        if @mode == "copy" && !@changed.empty? && !File.writable?(content_dir)
          out << "the content directory #{content_dir} is not writable (sandboxed?): set game.content_dir to current/content " \
                 "so content follows releases"
        end
        if pins_enforced? && !@changed.empty? && !@approve_pins
          out << "content pinning is enforced: approve the new digests of #{@changed.join(', ')} (--approve-content-pins)"
        end
        seeds = @changed.select { |p| File.directory?(File.join(@new_root, "content", p, "world")) }
        if !seeds.empty? && studio_drafts?
          out << "Studio has unpublished drafts and #{seeds.join(', ')} change seed areas: publish or discard the drafts first"
        end
        out
      end

      def new_dir(name) = File.join(@new_root, "content", name)

      def old_dir(name)
        if @mode == "copy"
          prev = File.join(content_dir, "#{name}#{SUFFIX_PREV}")
          File.directory?(prev) ? prev : File.join(content_dir, name)
        else
          File.join(@old_root || content_dir, @old_root ? "content" : "", name)
        end
      end

      # Evaluates and validates every changed pack from the new files,
      # without registering anything.
      def preflight!
        problems = conflicts
        raise ContentError, "content update refused: #{problems.join('; ')}" unless problems.empty?

        @changed.each do |name|
          raise ContentError, "release has no pack #{name}" unless File.file?(File.join(new_dir(name), "pack.rb"))

          @engine.loader.check_dir(name, new_dir(name))
        end
        true
      end

      # Copy mode: the new files go in place, all together (a copyover's new
      # process then loads them). Pins are written for the new digests.
      # `revert_files!` undoes both.
      def stage_files!
        @old_lock = Pinning.read_lock(@config)
        write_pins! unless @changed.empty?
        if @mode == "copy"
          @swapped = []
          @changed.each do |name|
            nxt = File.join(content_dir, "#{name}#{SUFFIX_NEXT}")
            FileUtils.rm_rf(nxt)
            FileUtils.cp_r(new_dir(name), nxt)
            Deployment::Manifest.thaw_tree!(nxt)
          end
          @changed.each do |name|
            dst = File.join(content_dir, name)
            prev = File.join(content_dir, "#{name}#{SUFFIX_PREV}")
            FileUtils.rm_rf(prev)
            File.rename(dst, prev) if File.directory?(dst)
            File.rename(File.join(content_dir, "#{name}#{SUFFIX_NEXT}"), dst)
            @swapped << name
          end
        end
        self
      rescue StandardError
        revert_files!
        raise
      end

      def revert_files!
        if @mode == "copy"
          Array(@swapped).reverse_each do |name|
            dst = File.join(content_dir, name)
            prev = File.join(content_dir, "#{name}#{SUFFIX_PREV}")
            next unless File.directory?(prev)

            FileUtils.rm_rf(dst)
            File.rename(prev, dst)
          end
          @swapped = []
          @changed.each { |n| FileUtils.rm_rf(File.join(content_dir, "#{n}#{SUFFIX_NEXT}")) }
        end
        restore_pins!
      end

      def commit_files!
        return unless @mode == "copy"

        Array(@swapped).each { |n| FileUtils.rm_rf(File.join(content_dir, "#{n}#{SUFFIX_PREV}")) }
      end

      # The whole live update: preflight, files, reloads; all or nothing.
      # Each pack is reloaded from the new files in load order; on any
      # failure the pins go back first, then every pack already reloaded is
      # reloaded from its previous files, then the files go back.
      def apply!
        preflight!
        stage_files!
        order = Array(@config["game.content_packs"]).map(&:to_s) & @changed
        olds = order.to_h { |n| [n, old_dir(n)] } # (release mode: the previous release's files)
        done = []
        begin
          order.each do |name|
            Faults.check!(:content_transaction, pack: name)
            @engine.loader.reload(name, dir: @mode == "copy" ? nil : new_dir(name))
            done << name
          end
        rescue StandardError, ScriptError => e
          revert_files! # (pins and, in copy mode, the files)
          failed_back = []
          done.reverse_each do |name|
            @engine.loader.reload(name, dir: @mode == "copy" ? nil : olds[name])
          rescue StandardError, ScriptError => e2
            failed_back << "#{name} (#{e2.message})"
          end
          unless failed_back.empty?
            raise ContentError, "content update failed (#{e.message}) and the previous version of #{failed_back.join(', ')} " \
                                "could not be restored: a copyover or restart is required"
          end
          raise ContentError, "content update rolled back (#{done.empty? ? 'nothing had changed' : "restored #{done.join(', ')}"}): #{e.message}"
        end
        commit_files!
        @report.merge("reloaded" => done, "mode" => @mode)
      end

      private

      def pins_enforced?
        mode = @config["game.content_pinning"].to_s
        mode == "required" || (mode != "off" && Pinning.read_lock(@config))
      end

      def write_pins!
        return unless pins_enforced?

        lock = Pinning.read_lock(@config) || { "version" => 1, "packs" => {} }
        @changed.each do |name|
          sha, count = Pinning.digest(File.join(@new_root, "content", name))
          lock["packs"][name] = { "sha256" => sha, "files" => count, "approved_for" => "deployment" }
        end
        lock["pinned_at"] = Time.now.utc.iso8601
        AtomicFile.write(Pinning.lock_path(@config), JSON.pretty_generate(lock), fsync: true)
        @pins_written = true
      end

      def restore_pins!
        return unless @pins_written

        if @old_lock
          AtomicFile.write(Pinning.lock_path(@config), JSON.pretty_generate(@old_lock), fsync: true)
        else
          FileUtils.rm_f(Pinning.lock_path(@config))
        end
        @pins_written = false
      end

      def studio_drafts?
        ws = @engine.respond_to?(:workspace) ? @engine.workspace : nil
        return false unless ws

        (ws.respond_to?(:busy?) && ws.busy?) || (ws.respond_to?(:draft_count) && ws.draft_count.positive?)
      rescue StandardError
        true # unknown is a conflict, never silently overwritten
      end
    end
  end
end
