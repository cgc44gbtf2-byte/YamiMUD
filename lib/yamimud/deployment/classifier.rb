# frozen_string_literal: true

module YamiMUD
  module Deployment
    # Classifies a set of changed files (and optional schema/version metadata)
    # into one of three categories:
    #
    #   - "content"   : content packs, config, presentation/docs only. Eligible
    #                   for live reload when only loaded packs changed.
    #   - "engine"    : Ruby engine code, commands, networking, protocols, bin.
    #                   Requires controlled copyover (or restart).
    #   - "migration" : persistence format / schema changes, incompatible
    #                   content definitions, or major breaking changes.
    #                   Requires explicitly approved maintenance deployment.
    module Classifier
      # The files that read and write saved data. A change of the data format
      # itself is known by the schema number, whatever files changed.
      # (1.0.27) lib/yamimud/*/schema.rb is not among them: those describe
      # definitions in packs (a weapon's fields), not saved data, and a new
      # field there made an ordinary update ask for a data migration. The
      # candidate still boots on a copy of the production data first.
      MIGRATION_PATTERNS = [
        %r{\Alib/yamimud/storage/migrator\.rb\z},
        %r{\Alib/yamimud/storage/store\.rb\z},
        %r{\Alib/yamimud/storage/journal\.rb\z},
        %r{\Alib/yamimud/world/persistence\.rb\z},
        %r{\Alib/yamimud/accounts/player_store\.rb\z}
      ].freeze

      ENGINE_PATTERNS = [
        %r{\Alib/},
        %r{\Abin/},
        %r{\ARakefile\z},
        %r{\AGemfile}
      ].freeze

      CONTENT_PATTERNS = [
        %r{\Acontent/},
        %r{\Aconfig/},
        %r{\Apublic/},
        %r{\Adocs/},
        %r{\Aexamples/},
        %r{\Atest/},
        %r{\ACHANGELOG\.md\z},
        %r{\AREADME\.md\z}
      ].freeze

      module_function

      def classify(files:, current_version: YamiMUD::VERSION, target_version: nil,
                   current_schema: YamiMUD::Migrator::CURRENT, target_schema: nil,
                   tls_front_active: true, tls_enabled: false)
        list = Array(files).map(&:to_s).uniq.sort
        reasons = []
        affected_systems = detect_systems(list)
        affected_packs = detect_packs(list)

        schema_changed = !target_schema.nil? && target_schema.to_i != current_schema.to_i
        schema_downgrade = !target_schema.nil? && target_schema.to_i < current_schema.to_i
        major_bump = major_version_changed?(current_version, target_version)

        migration_files = list.select { |f| MIGRATION_PATTERNS.any? { |re| re.match?(f) } }
        engine_files = list.select { |f| ENGINE_PATTERNS.any? { |re| re.match?(f) } }
        content_files = list.select { |f| CONTENT_PATTERNS.any? { |re| re.match?(f) } }

        category = if schema_changed || major_bump || !migration_files.empty?
                     reasons << "schema changes from #{current_schema} to #{target_schema}" if schema_changed
                     reasons << "major engine version change (#{current_version} -> #{target_version})" if major_bump
                     reasons << "persistence/schema files modified (#{migration_files.size}): #{migration_files.join(', ')}" unless migration_files.empty?
                     "migration"
                   elsif !engine_files.empty?
                     reasons << "engine code modified (#{engine_files.size} file(s))"
                     "engine"
                   elsif !content_files.empty? || list.empty?
                     reasons << (list.empty? ? "no file changes detected" : "content/configuration files only (#{content_files.size} file(s))")
                     "content"
                   else
                     reasons << "unclassified top-level files modified"
                     "engine"
                   end

        tls_reconnect = tls_enabled && !tls_front_active && category != "content"

        {
          "category" => category,
          "reasons" => reasons,
          "affected_systems" => affected_systems,
          "affected_packs" => affected_packs,
          "file_count" => list.size,
          "files" => list,
          "schema_changed" => schema_changed,
          "schema_downgrade" => schema_downgrade,
          "current_schema" => current_schema,
          "target_schema" => target_schema || current_schema,
          "requires_copyover" => category == "engine",
          "requires_maintenance" => category == "migration",
          "requires_approval" => category == "migration",
          "live_reload_eligible" => category == "content" && !affected_packs.empty? && engine_files.empty?,
          "copyover_safe" => category != "migration",
          "tls_reconnect_required" => tls_reconnect
        }
      end

      def detect_systems(files)
        systems = Set.new
        files.each do |f|
          if (m = f.match(%r{\Alib/yamimud/([^/]+)/}))
            systems << m[1]
          elsif f.start_with?("lib/yamimud/")
            systems << "core"
          elsif f.start_with?("bin/")
            systems << "launcher"
          elsif f.start_with?("public/studio/")
            systems << "studio_ui"
          elsif f.start_with?("content/")
            systems << "content"
          elsif f.start_with?("config/")
            systems << "config"
          elsif f.start_with?("docs/")
            systems << "docs"
          elsif f.start_with?("test/")
            systems << "tests"
          end
        end
        systems.to_a.sort
      end

      # Packs added, removed and changed between two trees, and which of the
      # configured packs a release would remove (a live reload can't).
      # old_content: the directory the server loads packs from now;
      # new_root: the release tree (its content/).
      def pack_changes(old_content, new_root, configured = [])
        packs = ->(d) { File.directory?(d.to_s) ? Dir.children(d).select { |n| !n.include?(".deploy-") && File.file?(File.join(d, n, "pack.rb")) } : [] }
        new_content = File.join(new_root, "content")
        old = packs.(old_content)
        new = packs.(new_content)
        changed = (old & new).reject do |n|
          a = File.join(old_content, n)
          b = File.join(new_content, n)
          Content::Pinning.digest(a).first == Content::Pinning.digest(b).first
        end
        { "added" => (new - old).sort, "removed" => (old - new).sort, "changed" => changed.sort,
          "configured_removed" => ((old - new) & Array(configured).map(&:to_s)).sort }
      end

      def detect_packs(files)
        files.filter_map { |f| (m = f.match(%r{\Acontent/([^/]+)/})) && m[1] }.uniq.sort
      end

      def major_version_changed?(cur, tgt)
        return false if cur.nil? || tgt.nil?

        c = cur.to_s.sub(/\Av/, "").split(".").first.to_i
        t = tgt.to_s.sub(/\Av/, "").split(".").first.to_i
        c != t
      end

      # Computes file-level diff between two release directories without shelling
      # out to git.
      def diff_directories(old_dir, new_dir)
        old_map = file_digests(old_dir)
        new_map = file_digests(new_dir)
        added = (new_map.keys - old_map.keys).sort
        removed = (old_map.keys - new_map.keys - left_out(old_dir)).sort
        modified = (old_map.keys & new_map.keys).select { |k| old_map[k] != new_map[k] }.sort
        {
          "added" => added,
          "modified" => modified,
          "removed" => removed,
          "all" => (added + modified + removed).uniq.sort
        }
      end

      # (1.0.30) The top-level files a source tree has and no release does:
      # GitHub leaves them out of its archives (.gitattributes, export-ignore).
      # A server running from a source tree has them; that a release lacks
      # them is no change of its own.
      def left_out(dir)
        file = File.join(dir.to_s, ".gitattributes")
        File.file?(file) ? File.read(file).scan(%r{^/([^/\s]+)[ \t]+export-ignore[ \t]*$}).flatten : []
      end

      def file_digests(dir)
        return {} unless dir && File.directory?(dir)

        root = File.expand_path(dir)
        out = {}
        Dir.glob(File.join(root, "**", "*"), File::FNM_DOTMATCH).each do |full|
          next unless File.file?(full)

          rel = full.delete_prefix("#{root}/")
          next if rel.start_with?(".git/", "data/", "backups/", "log/", "tmp/", "deployment/", "releases/", "shared/")

          out[rel] = Digest::SHA256.file(full).hexdigest
        end
        out
      end
    end
  end
end
