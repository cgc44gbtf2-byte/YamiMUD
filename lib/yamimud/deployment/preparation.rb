# frozen_string_literal: true

module YamiMUD
  module Deployment
    # The expensive part of applying a release, done by a background worker
    # (Operations kind "prepare") while the game keeps running; the loop
    # only does the final, quick activation afterwards:
    #
    #   - the staged tree is hashed again: it must still be exactly the
    #     validated tree (digest);
    #   - the pre-deployment backup: the consistent snapshot the writer took
    #     is copied into the backup directory (every file hashed and checked
    #     against the snapshot), checked with fsck, and only then named as a
    #     backup; the snapshot is removed;
    #   - the content: the new digests of the changed packs (for the pins)
    #     and, when game.content_dir is a directory of its own, the new pack
    #     files staged beside it (<pack>.deploy-next).
    #
    # Kind "cleanup" prunes old releases (retention) the same way, off the
    # loop.
    class Preparation
      def initialize(config, layout:, progress: nil, cancel: nil)
        @config = config
        @layout = layout
        @progress = progress
        @cancel = cancel
      end

      def progress(msg) = @progress&.call(msg)
      def check_cancel! = (raise Error, "cancelled" if @cancel&.call)

      def run(p)
        out = {}
        if p["release_id"]
          progress("verifying the staged tree")
          dir = File.directory?(@layout.staged_path(p["release_id"])) ? @layout.staged_path(p["release_id"]) : @layout.release_path(p["release_id"])
          raise ValidationError, "release #{p['release_id']} is neither staged nor promoted" unless File.directory?(dir)

          now = Manifest.digest(dir)
          unless now == p["digest"]
            raise ValidationError, "release #{p['release_id']} changed after it was validated (#{now[0, 12]} != #{p['digest'].to_s[0, 12]}); " \
                                   "fetch and validate it again"
          end
          out["digest"] = now
          check_cancel!
          out["pins"] = pack_digests(dir, Array(p.dig("content", "packs")))
          if p.dig("content", "mode") == "copy" && !Array(p.dig("content", "packs")).empty?
            out["prepared_packs"] = stage_copy(dir, p["content"])
          end
        end
        out["backup"] = materialize_backup(p["snapshot"], p["backup_label"]) if p["snapshot"]
        out
      ensure
        Snapshot.remove!(p["snapshot"]) if p["snapshot"] && p["snapshot"].to_s.start_with?("#{@layout.snapshots_dir}/")
      end

      def cleanup(p)
        removed = @layout.prune_releases!(retention: p["retention"] || 5, keep: Array(p["keep"]))
        { "removed" => removed }
      end

      private

      def pack_digests(root, packs)
        packs.to_h do |name|
          raise ValidationError, "invalid pack name #{name}" unless Content::Loader::NAME_PATTERN.match?(name.to_s)

          dir = File.join(root, "content", name)
          raise ValidationError, "the release has no pack #{name}" unless File.file?(File.join(dir, "pack.rb"))

          [name, Content::Pinning.digest(dir)]
        end
      end

      def stage_copy(root, content)
        cd = content["content_dir"].to_s
        raise ValidationError, "content directory #{cd} is not writable" unless File.writable?(cd)

        Array(content["packs"]).map do |name|
          check_cancel!
          nxt = File.join(cd, "#{name}#{ContentState::SUFFIX_NEXT}")
          Manifest.remove_tree!(nxt) if File.exist?(nxt)
          FileUtils.cp_r(File.join(root, "content", name), nxt)
          Manifest.thaw_tree!(nxt)
          progress("staged #{name} for the swap")
          name
        end
      end

      # Copies the snapshot into backup_dir/<name>, verifies the copy and
      # checks it (fsck), then names it. Raises if anything is wrong: a
      # backup that isn't verified is never reported as one.
      def materialize_backup(snapshot, label)
        rec = Snapshot.read_record(snapshot) or raise StorageError, "the pre-deployment snapshot is missing"
        bdir = @config.path_for("storage.backup_dir")
        FileUtils.mkdir_p(bdir, mode: 0o700)
        safe = label.to_s.downcase.gsub(/[^a-z0-9_-]/, "")[0, 32]
        name = "#{Time.now.utc.strftime('%Y%m%d-%H%M%S-%L')}-#{safe}"
        tmp = File.join(bdir, ".#{name}.partial")
        progress("copying the snapshot into backup #{name} (#{rec['files']} files)")
        integrity = Snapshot.materialize!(snapshot, tmp, cancel: @cancel)
        raise StorageError, "backup copy does not match the snapshot: #{integrity['problems'].join('; ')}" unless integrity["ok"]

        progress("checking backup #{name}")
        fsck = Dir.mktmpdir(".check-", bdir) do |t|
          copy = File.join(t, "data")
          FileUtils.cp_r(tmp, copy)
          Fsck.new(Store.new(copy, fsync: false)).run
        end
        raise StorageError, "backup #{name} failed its integrity check: #{fsck.report.lines.first(3).join(' ').strip[0, 300]}" unless fsck.ok?

        File.rename(tmp, File.join(bdir, name))
        integrity.merge("name" => name, "verified" => true, "fsck_errors" => fsck.errors, "snapshot_taken_at" => rec["taken_at"],
                        "capture_ms" => rec["capture_ms"], "linked" => rec["linked"])
      ensure
        FileUtils.rm_rf(tmp) if tmp && File.directory?(tmp)
      end
    end
  end
end
