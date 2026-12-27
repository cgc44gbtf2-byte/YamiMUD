# frozen_string_literal: true

module YamiMUD
  module Content
    # A content update across several packs, all or nothing (deployments).
    # Its durable state (what to put back, and how) is Deployment::
    # ContentState: written before anything changes and kept until the
    # deployment has passed its whole health verification window, so a
    # crash, a supervisor restart, an interrupted copyover or a failed
    # verification all put the previous content back.
    #
    # Content reaches the loader in one of two ways:
    #   release  game.content_dir is inside the `current` release link
    #            (e.g. current/content): the packs change when the link
    #            does; nothing is copied.
    #   copy     game.content_dir is a directory of its own (external): the
    #            changed packs are staged beside it as <pack>.deploy-next
    #            (prepared in the background), then all swapped in together;
    #            the previous files stay as <pack>.deploy-prev until the
    #            deployment is verified.
    #
    # Pins (content.lock) move with the content in every mode (live
    # reloads, copyovers, cold restarts, migrations): the new digests of the
    # changed packs are written when the content changes, each bound to the
    # validated release they came from (approved_for: "<release>@<digest>"),
    # and the previous content.lock is kept aside and put back on any
    # failure. Pinning is never switched off to get a deployment through:
    # changed packs need the administrator's approval of exactly that
    # release (approve_pins with the validated digest).
    #
    # Before anything changes: every changed pack is evaluated from the new
    # files and validated against the live registries, and conflicts are
    # refused rather than resolved silently:
    #   - a configured pack the release removes;
    #   - pins needing approval that wasn't given;
    #   - unpublished Studio drafts while the update changes seed areas.
    # Seeded areas are never re-seeded, custom packs and player data are not
    # touched. Packs the release adds are reported, not loaded.
    #
    # A live update reloads the changed packs in load order; if any fails,
    # every pack already reloaded is reloaded again from its previous files
    # and the files and pins go back. If a previous version can't be loaded
    # either, RestartRequired is raised: the registries can't be trusted, so
    # the server must restart (its pre-boot recovery restores the files and
    # pins before any pack loads).
    class Transaction
      SUFFIX_NEXT = Deployment::ContentState::SUFFIX_NEXT
      SUFFIX_PREV = Deployment::ContentState::SUFFIX_PREV

      class RestartRequired < ContentError; end

      attr_reader :mode, :changed, :report, :approve_pins, :pins

      # new_root / old_root: the release trees holding the new and the
      # previous content/ directories. pins: precomputed {pack => [sha,
      # files]} of the new packs (a background preparation); computed here
      # when missing.
      def initialize(engine, new_root:, changes:, old_root: nil, approve_pins: false, deployment: nil, release_id: nil,
                     digest: nil, pins: nil, prepared: nil, previous_release: nil)
        @prepared = prepared
        @previous_release = previous_release
        @engine = engine
        @config = engine.config
        @new_root = new_root
        @old_root = old_root
        @changes = changes || {}
        @approve_pins = approve_pins
        @deployment = deployment
        @release_id = release_id
        @digest = digest
        @pins = pins
        configured = Array(@config["game.content_packs"]).map(&:to_s)
        @changed = configured & Array(@changes["changed"])
        @report = { "changed" => @changed, "added_not_loaded" => Array(@changes["added"]) - configured,
                    "removed" => Array(@changes["removed"]) }
        @mode = detect_mode
      end

      def layout = @engine.deployment.layout
      def content_dir = File.expand_path(@config.path_for("game.content_dir"))

      def detect_mode
        cur = File.expand_path(layout.current_link)
        cd = content_dir
        cd == File.join(cur, "content") || cd.start_with?("#{cur}/") ? "release" : "copy"
      end

      # Problems that stop the update; [] when it can go ahead.
      def conflicts
        out = []
        open_tx = Deployment::ContentState.read(layout)
        if open_tx && Deployment::ContentState::OPEN.include?(open_tx["state"]) && open_tx["id"] != @deployment
          out << "content transaction #{open_tx['id']} is still #{open_tx['state']}#{open_tx['held'] ? ' (held for an administrator)' : ''}: " \
                 "roll it back or let it finish first"
        end
        gone = Array(@changes["configured_removed"])
        out << "the release removes configured pack(s) #{gone.join(', ')}; remove them from game.content_packs first" unless gone.empty?
        if @mode == "copy" && !@changed.empty? && !writable_dir?(content_dir)
          out << "the server can't write to the content directory #{content_dir} (its sandbox keeps it read-only): set " \
                 "game.content_dir to \"current/content\" in the configuration, so content follows releases, restart under " \
                 "bin/yamimud-supervisor, then validate the release again"
        end
        if pins_enforced? && !@changed.empty? && !@approve_pins
          out << "content pinning is enforced: approve the new digests of #{@changed.join(', ')} for this release " \
                 "(--approve-content-pins with --approve <digest>)"
        end
        seeds = @changed.select { |p| File.directory?(File.join(@new_root, "content", p, "world")) }
        if !seeds.empty? && studio_drafts?
          out << "Studio has unpublished drafts and #{seeds.join(', ')} change seed areas: publish or discard the drafts first"
        end
        out
      end

      # Really writable (1.0.27). File.writable? asks about permissions only:
      # for root it says yes to a directory the Landlock sandbox keeps
      # read-only, and the refusal came later, half-way into maintenance.
      def writable_dir?(dir)
        probe = File.join(dir, ".yamimud-write-check-#{Process.pid}")
        Dir.mkdir(probe, 0o700)
        Dir.rmdir(probe)
        true
      rescue SystemCallError
        false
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

      # Records the transaction, then writes the new pins and (copy mode)
      # swaps the packs in. Nothing is loaded here: a copyover's or a
      # restart's new process loads them; a live update reloads (apply!).
      # On any failure everything goes back before the error is raised.
      def stage_files!
        dep = @deployment || "content-#{SecureRandom.hex(4)}"
        begun = false
        Deployment::ContentState.begin!(layout, id: dep, mode: @mode, content_dir: content_dir,
                                                lock_path: Pinning.lock_path(@config), packs: @changed,
                                                release_id: @release_id, digest: @digest, pins: pin_entries,
                                                previous_release: @previous_release)
        begun = true # (only a transaction this call opened is ever reverted here)
        write_pins! unless @changed.empty?
        Faults.crash_point!("content:pins")
        swapped = []
        if @mode == "copy"
          @changed.each do |name|
            nxt = File.join(content_dir, "#{name}#{SUFFIX_NEXT}")
            unless prepared?(name, nxt)
              Deployment::Manifest.remove_tree!(nxt) if File.exist?(nxt)
              FileUtils.cp_r(new_dir(name), nxt)
              Deployment::Manifest.thaw_tree!(nxt)
            end
          end
          @changed.each do |name|
            Faults.check!(:content_swap, pack: name)
            dst = File.join(content_dir, name)
            prev = File.join(content_dir, "#{name}#{SUFFIX_PREV}")
            Deployment::Manifest.remove_tree!(prev) if File.exist?(prev)
            File.rename(dst, prev) if File.directory?(dst)
            File.rename(File.join(content_dir, "#{name}#{SUFFIX_NEXT}"), dst)
            swapped << name
            Deployment::ContentState.note!(layout, "swapped" => swapped.dup)
            Faults.crash_point!("content:swapped:#{name}")
          end
        end
        Deployment::ContentState.note!(layout, "state" => "applied", "applied_at" => Time.now.utc.iso8601)
        self
      rescue StandardError
        revert_files!(reason: "staging failed") if begun
        raise
      end

      def revert_files!(reason: nil) = Deployment::ContentState.revert!(layout, reason: reason)

      # The deployment was verified: drop the rollback material.
      def self.commit!(layout) = Deployment::ContentState.commit!(layout)

      # The whole live update: preflight, files, reloads; all or nothing.
      def apply!
        preflight!
        stage_files!
        order = Array(@config["game.content_packs"]).map(&:to_s) & @changed
        olds = order.to_h { |n| [n, old_dir(n)] } # (copy: the .deploy-prev files; release: the previous release's)
        done = []
        begin
          order.each do |name|
            Faults.check!(:content_transaction, pack: name)
            @engine.loader.reload(name, dir: @mode == "copy" ? nil : new_dir(name))
            done << name
            Faults.crash_point!("content:reloaded:#{name}")
          end
        rescue StandardError, ScriptError => e
          failed_back = restore_registries!(done, olds)
          ok, detail = revert_files!(reason: "live reload failed: #{e.message}")
          unless failed_back.empty? && ok
            raise RestartRequired, "content update failed (#{e.message}) and the previous content could not be fully restored " \
                                   "(#{[*failed_back, (ok ? nil : detail)].compact.join('; ')}): a restart is required"
          end
          raise ContentError, "content update rolled back (#{done.empty? ? 'nothing had changed' : "restored #{done.join(', ')}"}): #{e.message}"
        end
        @report.merge("reloaded" => done, "mode" => @mode, "old_dirs" => olds)
      end

      # A live update that failed its verification later: the packs it
      # reloaded go back to their previous files (in reverse order), then
      # the files and pins. Raises RestartRequired when that can't be done.
      def self.revert_live!(engine, reloaded:, old_dirs:, mode:, reason:)
        lay = engine.deployment.layout
        failed = []
        if mode == "copy"
          ok, detail = Deployment::ContentState.revert!(lay, reason: reason)
          Array(reloaded).reverse_each do |name|
            engine.loader.reload(name)
          rescue StandardError, ScriptError => e
            failed << "#{name} (#{e.message})"
          end
        else
          Array(reloaded).reverse_each do |name|
            engine.loader.reload(name, dir: old_dirs[name])
          rescue StandardError, ScriptError => e
            failed << "#{name} (#{e.message})"
          end
          ok, detail = Deployment::ContentState.revert!(lay, reason: reason)
        end
        return true if failed.empty? && ok

        raise RestartRequired, "the previous content could not be restored in this process (#{[*failed, (ok ? nil : detail)].compact.join('; ')})"
      end

      def pins_enforced?
        mode = @config["game.content_pinning"].to_s
        mode == "required" || (mode != "off" && Pinning.read_lock(@config) ? true : false)
      end

      private

      def restore_registries!(done, olds)
        failed = []
        # copy mode: the files must be back before reloading from them
        Deployment::ContentState.revert!(layout, reason: "live reload failed") if @mode == "copy"
        done.reverse_each do |name|
          @engine.loader.reload(name, dir: @mode == "copy" ? nil : olds[name])
        rescue StandardError, ScriptError => e
          failed << "#{name} (#{e.message})"
        end
        failed
      end

      # Staged by this deployment's preparation worker (which hashed it):
      # no hashing again on the loop.
      def prepared?(name, nxt) = File.directory?(nxt) && Array(@prepared).include?(name)

      def pin_entries
        @changed.to_h do |name|
          sha, count = @pins&.dig(name) || Pinning.digest(new_dir(name))
          [name, { "sha256" => sha, "files" => count }]
        end
      end

      def write_pins!
        return unless pins_enforced?

        lock = Pinning.read_lock(@config) || { "version" => 1, "packs" => {} }
        tag = @release_id ? "#{@release_id}@#{@digest.to_s[0, 12]}" : "deployment"
        pin_entries.each { |name, e| lock["packs"][name] = e.merge("approved_for" => tag) }
        lock["pinned_at"] = Time.now.utc.iso8601
        Faults.check!(:content_pins, release_id: @release_id)
        AtomicFile.write(Pinning.lock_path(@config), JSON.pretty_generate(lock), fsync: true)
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
