# frozen_string_literal: true

module YamiMUD
  module Building
    # Drafts and revision history for the geography: zones, builder-made
    # terrains and global records (everything in world/geography.json).
    #
    #   data/drafts/geography.json                  the one geography draft
    #   data/world/revisions/geography/index.json   its history
    #   data/world/revisions/geography/<n>.json
    #
    # Live geography edits (zcreate, zedit, tedit, global/zone records, ...)
    # are recorded as a revision each, so any of them can be rolled back;
    # the first one also records how the geography looked before. A draft
    # collects several edits and publishes them together after validation.
    # Included into Workspace.
    module GeographyDrafts
      GeoDraft = Struct.new(:geo, :base_version, :created_by, :created_at, :updated_at, :editors, keyword_init: true) do
        def key = World::GEO_KEY

        def to_doc
          { "format" => 1, "kind" => "geography", "base_version" => base_version, "created_by" => created_by,
            "created_at" => created_at, "updated_at" => updated_at, "editors" => editors, "geography" => geo.to_h }
        end
      end

      def geo_draft = @geo_draft

      def geo_path = "#{Workspace::DRAFT_DIR}/#{World::GEO_KEY}.json"

      def load_geo_draft(doc)
        geo = Geography.detached(doc["geography"], levels: @world.geography.levels)
        @geo_draft = GeoDraft.new(geo: geo, base_version: doc["base_version"], created_by: doc["created_by"],
                                  created_at: doc["created_at"], updated_at: doc["updated_at"],
                                  editors: Array(doc["editors"]))
      end

      def start_geo(by:)
        raise ValidationError, "a geography draft already exists (draft discard geography to drop it)" if @geo_draft

        live = @world.geography
        now = Time.now.utc.iso8601
        @geo_draft = GeoDraft.new(geo: live.copy, base_version: live.def_version, created_by: by.to_s,
                                  created_at: now, updated_at: now, editors: [by.to_s])
        save_geo(by: by)
        @geo_draft
      end

      def save_geo(by: nil)
        d = @geo_draft or return
        d.updated_at = Time.now.utc.iso8601
        d.editors |= [by.to_s] if by
        @world.queue_write(geo_path, d.to_doc)
      end

      def discard_geo
        @geo_draft or raise ValidationError, "no geography draft"
        @geo_draft = nil
        @world.queue_write(geo_path, :delete)
      end

      def validate_geo(geo = @geo_draft&.geo)
        geo or raise ValidationError, "no geography draft"
        Validator.new(@engine).validate_geography(geo)
      end

      # What a geography publish/rollback would change, for permission
      # checks: [zone keys added, removed or changed, terrains/global records changed?].
      def geo_changes(old, new)
        ozones = old.zones.transform_values(&:to_h)
        nzones = new.zones.transform_values(&:to_h)
        zones = (ozones.keys | nzones.keys).reject { |k| ozones[k] == nzones[k] }
        [zones.sort, old.terrains != new.terrains || old.records != new.records]
      end

      def publish_geo(by:, message: nil, force: false)
        d = @geo_draft or raise ValidationError, "no geography draft"
        live = @world.geography
        report = validate_geo(d.geo)
        raise ValidationError, "the geography draft has errors:\n  #{report.errors.join("\n  ")}" unless report.ok?
        if !force && d.base_version && live.def_version != d.base_version
          raise ValidationError, "the geography was changed live since this draft began; review with " \
                                 "'draft diff geography' and publish with 'draft publish geography force'"
        end
        install_geo(d.geo, by: by, kind: "publish", message: message || "published geography draft")
        @geo_draft = nil
        @world.queue_write(geo_path, :delete)
        revisions(World::GEO_KEY).last["n"]
      end

      # Records a live geography edit (called after each one).
      def record_geo_edit(by:, message:)
        baseline_geo
        record(World::GEO_KEY, geo_doc(@world.geography), by: by, kind: "edit", message: message)
        @geo_seen = JSON.generate(@world.geography.to_h)
      end

      def checkpoint_geo(by:, message: nil)
        baseline_geo
        record(World::GEO_KEY, geo_doc(@world.geography), by: by, kind: "checkpoint", message: message || "checkpoint")
      end

      def rollback_geo(n, by:, force: false)
        doc = revision_doc(World::GEO_KEY, n) or raise ValidationError, "the geography has no revision #{n}"
        geo = Geography.detached(doc, levels: @world.geography.levels)
        report = validate_geo(geo)
        unless report.ok? || force
          raise ValidationError, "revision #{n} no longer validates (rollback ... force to apply anyway):\n  " \
                                 "#{report.errors.join("\n  ")}"
        end
        install_geo(geo, by: by, kind: "rollback", message: "rollback to revision #{n}")
      end

      def geo_revision_geography(n)
        doc = revision_doc(World::GEO_KEY, n) or return nil
        Geography.detached(doc, levels: @world.geography.levels)
      end

      # Geography as it looked when the world systems started (or after the
      # last recorded edit): the "before" of the first recorded change.
      def note_geo_baseline! = (@geo_seen = JSON.generate(@world.geography.to_h))

      def self.diff(old, new)
        lines = []
        oz = old.zones.transform_values(&:to_h)
        nz = new.zones.transform_values(&:to_h)
        (nz.keys - oz.keys).sort.each { |k| lines << "+ #{nz[k]['level']} #{k} (#{nz[k]['name']})" }
        (oz.keys - nz.keys).sort.each { |k| lines << "- #{oz[k]['level']} #{k}" }
        (oz.keys & nz.keys).sort.each do |k|
          changed = (oz[k].keys | nz[k].keys).reject { |f| oz[k][f] == nz[k][f] }
          lines << "~ zone #{k}: #{changed.join(', ')}" unless changed.empty?
        end
        (new.terrains.keys - old.terrains.keys).sort.each { |id| lines << "+ terrain #{id}" }
        (old.terrains.keys - new.terrains.keys).sort.each { |id| lines << "- terrain #{id}" }
        (old.terrains.keys & new.terrains.keys).sort.each { |id| lines << "~ terrain #{id}" if old.terrains[id] != new.terrains[id] }
        (old.records.keys | new.records.keys).sort.each do |type|
          o = old.records[type] || {}
          n = new.records[type] || {}
          (n.keys - o.keys).sort.each { |id| lines << "+ global #{type} #{id}" }
          (o.keys - n.keys).sort.each { |id| lines << "- global #{type} #{id}" }
          (o.keys & n.keys).sort.each { |id| lines << "~ global #{type} #{id}" if o[id] != n[id] }
        end
        lines
      end

      private

      def geo_doc(geo) = geo.to_h

      def install_geo(geo, by:, kind:, message:)
        baseline_geo
        @world.geography.replace_with(geo)
        @world.rehome_areas!
        @world.geo_changed!
        @world.note_change!
        @engine.world_definitions_changed
        record(World::GEO_KEY, geo_doc(@world.geography), by: by, kind: kind, message: message)
        @geo_seen = JSON.generate(@world.geography.to_h)
        revisions(World::GEO_KEY).last["n"]
      end

      def baseline_geo
        return unless revisions(World::GEO_KEY).empty?

        before = @geo_seen ? JSON.parse(@geo_seen) : @world.geography.to_h
        record(World::GEO_KEY, before, by: "system", kind: "baseline", message: "state before the first recorded change")
      end
    end
  end
end
