# frozen_string_literal: true

require "digest"

module YamiMUD
  # Online creation beyond single live edits: drafts, validation,
  # publishing, revision history and rollback.
  module Building
    # Where an edit goes: the live area or a builder draft. Editors call the
    # same methods either way. A draft is a detached copy of the area (real
    # Area/Room/Exit/Prototype objects that are not registered in the
    # world), so drafts and live editing share all editing logic.
    class Scope
      attr_reader :area, :world

      def initialize(world, area)
        @world = world
        @area = area
      end

      def draft? = false
      def label = area.key

      def self.mark(area, what)
        case what
        when nil then area.dirty = true
        when :meta then area.meta_changed!
        else area.room_changed(what)
        end
      end

      # A room in this scope, or (read-only) anywhere in the live world.
      def find_room(ref) = area.rooms[ref.to_s] || world.room(ref.to_s)

      def find_proto(ref) = area.prototypes[ref.to_s] || world.prototype(ref.to_s)

      def key_for(key, prefix)
        key = key.to_s.downcase
        key = area.allocate_key(prefix, area.rooms.keys + area.prototypes.keys) if key.empty?
        raise ValidationError, "invalid key '#{key}' (lowercase letters, digits, _)" unless ID.ref?(area.room_ref(key))

        key
      end
    end

    class LiveScope < Scope
      def create_room(key, name, description: "")
        room = world.create_room(area, key_for(key, "r"), name, description: description)
        changed!(room)
        room
      end

      def delete_room(ref, fallback)
        room = area.rooms[ref] or raise ValidationError, "no room #{ref} in #{area.key}"
        raise ValidationError, "move out of the room first" if room.contents.any? { |e| e.is_a?(Character) } && fallback.nil?

        world.remove_room(area, room, fallback)
        changed!
      end

      def link(from, dir, to_ref, **opts)
        ex = world.link(from, dir, to_ref, **opts)
        changed!(from)
        ex
      end

      def create_prototype(key, kind, data = {})
        proto = world.create_prototype(area, key_for(key, kind == "npc" ? "m" : "o"), kind, data)
        changed!(:meta)
        proto
      end

      def delete_prototype(ref)
        area.prototypes.delete(ref) or raise ValidationError, "no prototype #{ref}"
        world.instance_variable_get(:@prototypes).delete(ref)
        changed!(:meta)
      end

      # Live edits are saved by the next snapshot; counting them as changes
      # makes the builder's confirmation wait until they are on disk.
      # `what`: the Room that changed, :meta (area fields, prototypes,
      # resets, records) or nil (unknown: everything is re-serialised).
      def changed!(what = nil)
        Scope.mark(area, what)
        world.note_change!
        world.geo_changed!
      end
    end

    class DraftScope < Scope
      attr_reader :draft

      def initialize(world, workspace, draft)
        super(world, draft.area)
        @workspace = workspace
        @draft = draft
      end

      def draft? = true
      def label = "#{area.key} (draft)"

      def create_room(key, name, description: "")
        ref = area.room_ref(key_for(key, "r"))
        raise ValidationError, "room #{ref} already exists" if area.rooms.key?(ref)

        limit = @workspace.max_rooms
        raise ValidationError, "drafts are limited to #{limit} rooms" if area.rooms.size >= limit

        room = Room.new(id: ref, name: name, description: description, area: area)
        area.rooms[ref] = room
        changed!(room)
        room
      end

      def delete_room(ref, _fallback)
        area.rooms.delete(ref) or raise ValidationError, "no room #{ref} in the draft"
        area.room_changed(Struct.new(:id).new(ref))
        area.rooms.each_value { |r| area.room_changed(r) if r.exits.reject! { |_, ex| ex.to == ref } }
        changed!(:meta)
      end

      def link(from, dir, to_ref, **opts)
        raise ValidationError, "invalid exit name '#{dir}'" unless Directions.valid_name?(dir)

        ex = Exit.new(direction: dir, to: to_ref.is_a?(Room) ? to_ref.id : to_ref.to_s, **opts)
        from.add_exit(ex)
        changed!(from)
        ex
      end

      def create_prototype(key, kind, data = {})
        ref = area.room_ref(key_for(key, kind == "npc" ? "m" : "o"))
        raise ValidationError, "prototype #{ref} already exists" if area.prototypes.key?(ref)

        proto = Prototype.new(id: ref, kind: kind, data: { "name" => ref.split(":").last.tr("_", " ") }.merge(data))
        area.prototypes[ref] = proto
        changed!(:meta)
        proto
      end

      def delete_prototype(ref)
        area.prototypes.delete(ref) or raise ValidationError, "no prototype #{ref}"
        changed!(:meta)
      end

      def changed!(what = nil)
        raise ValidationError, "this draft is being published; wait for it to finish" if @draft.publishing
        raise ValidationError, "this draft was published or discarded" unless @workspace.draft(@draft.key).equal?(@draft)

        Scope.mark(area, what)
        @workspace.save(@draft)
      end
    end

    # Drafts and revision history.
    #
    #   data/drafts/<area>.json                 one shared draft per area
    #   data/world/revisions/<area>/index.json  [{n, at, by, kind, message, rooms}]
    #   data/world/revisions/<area>/<n>.json    the area document at revision n
    #
    # All writes are queued into the world snapshot transaction (journalled,
    # fallback-journalled, durably acknowledged) together with the area file.
    class Workspace
      include GeographyDrafts

      DRAFT_DIR = "drafts"
      GEO_KEY = World::GEO_KEY
      REV_DIR = "world/revisions"

      # base_version: the live area's definition version when the draft
      # began (drafts from 0.7 carry a base_digest instead).
      Draft = Struct.new(:area, :base_version, :base_digest, :created_by, :created_at, :updated_at, :origin, :editors,
                         :publishing, keyword_init: true) do
        def key = area.key

        def to_doc = JSON.parse(to_json)

        # The draft document as JSON; the area part comes from the area's
        # cached JSON, so saving after a one-room edit costs one room.
        def to_json(*)
          head = { "format" => 2, "base_version" => base_version, "base_digest" => base_digest,
                   "created_by" => created_by, "created_at" => created_at, "updated_at" => updated_at,
                   "origin" => origin, "editors" => editors, "area" => Area::ROOMS_MARK }.compact
          JSON.generate(head).sub(JSON.generate(Area::ROOMS_MARK)) { area.definition_json }
        end
      end

      attr_reader :drafts

      def initialize(engine)
        @engine = engine
        @world = engine.world
        @drafts = {}
        @starting = {}
        @rev_index = {}
      end

      def store = @engine.store

      # (deployments) A publish is running, or drafts are open.
      def busy? = @drafts.each_value.any?(&:publishing) || !@starting.empty?
      def draft_count = @drafts.size + (respond_to?(:geo_draft) && geo_draft ? 1 : 0)
      def max_rooms = (@engine.config["world.max_draft_rooms"] || 5000).to_i

      def load!
        store.list(DRAFT_DIR).each do |rel|
          doc = store.read_json(rel)
          next load_geo_draft(doc) if doc["kind"] == "geography"

          area = World::Publishing.detached_area(doc["area"])
          @drafts[area.key] = Draft.new(area: area, base_version: doc["base_version"], base_digest: doc["base_digest"],
                                        created_by: doc["created_by"],
                                        created_at: doc["created_at"], updated_at: doc["updated_at"],
                                        origin: doc["origin"] || "edit", editors: Array(doc["editors"]))
        rescue StandardError => e
          Log.error("draft #{rel} unreadable (#{e.message}); left on disk, not loaded")
        end
        self
      end

      def draft(key) = @drafts[key.to_s]

      def scope_for(area_key, use_draft:)
        if use_draft
          d = draft(area_key) or raise ValidationError, "no draft of #{area_key}; 'draft start #{area_key}' first"
          raise ValidationError, "the draft of #{area_key} is being published; wait a moment" if d.publishing
          DraftScope.new(@world, self, d)
        else
          area = @world.areas[area_key.to_s] or raise ValidationError, "no area '#{area_key}'"
          raise ValidationError, "#{area_key} is being published; wait a moment" if @world.applying?(area_key)

          LiveScope.new(@world, area)
        end
      end

      def self.digest(area) = Digest::SHA256.hexdigest(JSON.generate(area.to_h))

      # A detached copy of a live area, built room by room (sliced inside a
      # job). Returns [copy, live definition version it was taken from]; if
      # the version moved meanwhile the copy may mix states and is retaken.
      # Room JSON fragments are shared with the copy (equal definitions give
      # equal JSON), so neither the copy nor its first save re-serialises.
      def self.detached_copy(live)
        version = live.def_version
        head = JSON.parse(JSON.generate(live.meta_h))
        head.delete("rooms")
        copy = World::Publishing.detached_area(head)
        live.rooms.values.each_with_index do |room, i|
          Jobs.checkpoint if (i & 63).zero?
          json = live.cached_room_json(room.id) || JSON.generate(room.to_h)
          copy.rooms[room.id] = Room.from_h(JSON.parse(json), area: copy)
          copy.seed_room_json(room.id => json)
        end
        [copy, version]
      end

      # Whether the live area changed since the draft began.
      def self.stale?(draft, live)
        return false unless live
        return live.def_version != draft.base_version if draft.base_version

        draft.base_digest ? digest(live) != draft.base_digest : false
      end

      # Starts a draft from the live area, or a new area if none exists.
      def start(key, by:, name: nil, parent: nil)
        key = key.to_s.downcase
        raise ValidationError, "a draft of #{key} already exists (draft discard #{key} to drop it)" if draft(key)

        live = @world.areas[key]
        if live
          area, version = Workspace.detached_copy(live)
          return adopt(area, by: by, origin: "edit", base_version: version)
        end
        raise ValidationError, "invalid area key '#{key}'" unless ID.key?(key)

        area = Area.new(key: key, name: name || key.capitalize, builders: [by.to_s.downcase])
        area.parent = parent
        adopt(area, by: by, origin: "new")
      end

      # Starts a draft of a live area as a sliced job; `done.call(draft, error)`.
      def start_async(key, by:, jobs:, attempt: 1, &done)
        key = key.to_s.downcase
        raise ValidationError, "a draft of #{key} already exists (draft discard #{key} to drop it)" if draft(key)
        raise ValidationError, "a draft of #{key} is already being prepared" if @starting[key] && attempt == 1

        live = @world.areas[key] or raise ValidationError, "no area '#{key}'"
        @starting[key] = true
        jobs.start("draft #{key}", work: -> { Workspace.detached_copy(live) }, done: lambda do |res, err|
          @starting.delete(key)
          next done.call(nil, err) if err
          next done.call(nil, ValidationError.new("area #{key} was removed")) unless @world.areas[key].equal?(live)

          area, version = res
          if live.def_version != version # edited while copying: take it again
            next start_async(key, by: by, jobs: jobs, attempt: attempt + 1, &done) if attempt < 3

            area, version = Workspace.detached_copy(live)
          end
          done.call(adopt(area, by: by, origin: "edit", base_version: version), nil)
        rescue StandardError => e
          done.call(nil, e)
        end)
      end

      def preparing?(key) = @starting.key?(key.to_s)

      # Turns a detached area (generated, cloned) into a draft.
      def adopt(area, by:, origin:, replace: false, base_version: :live)
        raise ValidationError, "a draft of #{area.key} already exists" if draft(area.key) && !replace
        raise ValidationError, "a draft of #{area.key} is being published" if draft(area.key)&.publishing
        raise ValidationError, "'#{GEO_KEY}' is reserved" if area.key == GEO_KEY

        base_version = @world.areas[area.key]&.def_version if base_version == :live
        now = Time.now.utc.iso8601
        d = Draft.new(area: area, base_version: base_version, created_by: by.to_s, created_at: now,
                      updated_at: now, origin: origin, editors: [by.to_s])
        @drafts[area.key] = d
        save(d)
        d
      end

      def save(draft, by: nil)
        draft.updated_at = Time.now.utc.iso8601
        draft.editors |= [by.to_s] if by
        @world.queue_write("#{DRAFT_DIR}/#{draft.key}.json", draft.to_json)
      end

      def discard(key)
        raise ValidationError, "the draft of #{key} is being published" if draft(key)&.publishing

        drop(key)
      end

      def drop(key)
        @drafts.delete(key.to_s) or raise ValidationError, "no draft of #{key}"
        @world.queue_write("#{DRAFT_DIR}/#{key}.json", :delete)
      end

      def validate(key)
        d = draft(key) or raise ValidationError, "no draft of #{key}"
        Validator.new(@engine).validate(d.area)
      end

      # Publishes a draft: validation errors block it, and so does a live
      # area that changed since the draft began (unless force). Returns the
      # new revision number.
      def publish(key, by:, message: nil, force: false, fallback: nil)
        d = draft(key) or raise ValidationError, "no draft of #{key}"
        raise ValidationError, "the draft of #{key} is already being published" if d.publishing

        finish_publish(d, prepare_publish(d), by: by, message: message, force: force, fallback: fallback)
      end

      # Publishes as a sliced job: validation, serialisation and the room
      # updates run a few milliseconds per game-loop iteration (see
      # World::Publishing#apply_area). `done.call(revision, error)` runs on
      # the loop.
      def publish_async(key, by:, jobs:, message: nil, force: false, fallback: nil, &done)
        d = draft(key) or raise ValidationError, "no draft of #{key}"
        raise ValidationError, "the draft of #{key} is already being published" if d.publishing

        d.publishing = true
        work = lambda do
          report = prepare_publish(d)
          raise ValidationError, "the draft of #{key} was replaced" unless draft(key).equal?(d)

          finish_publish(d, report, by: by, message: message, force: force, fallback: fallback)
        ensure
          d.publishing = false
        end
        jobs.start("publish #{key}", work: work, done: done)
        d
      end

      # The slow, read-only part of publishing (sliceable): validation and
      # JSON for every room of the draft and of the live area.
      def prepare_publish(d)
        report = Validator.new(@engine).validate(d.area)
        d.area.warm_json!
        @world.areas[d.key]&.warm_json!
        report
      end

      def finish_publish(d, report, by:, message:, force:, fallback:)
        raise ValidationError, "the draft has errors:\n  #{report.errors.join("\n  ")}" unless report.errors.empty?

        live = @world.areas[d.key]
        if !force && Workspace.stale?(d, live)
          raise ValidationError, "#{d.key} was changed live since this draft began; review with 'draft diff' " \
                                 "and publish with 'draft publish force' to overwrite those changes"
        end
        checkpoint_baseline(live) if live
        @world.apply_area(d.area, fallback: fallback)
        n = record(d.key, @world.areas[d.key], by: by, kind: d.origin == "new" ? "create" : "publish",
                                               message: message || "published draft (#{d.origin})")
        drop(d.key)
        @engine.world_definitions_changed
        n
      end

      # Saves the live state as a revision without changing anything.
      def checkpoint(key, by:, message: nil)
        live = @world.areas[key.to_s] or raise ValidationError, "no area '#{key}'"
        record(live.key, live, by: by, kind: "checkpoint", message: message || "checkpoint")
      end

      # Makes revision n live again (as a new revision).
      def rollback(key, n, by:, force: false, fallback: nil)
        doc = revision_doc(key, n) or raise ValidationError, "#{key} has no revision #{n}"
        area = World::Publishing.detached_area(doc)
        report = Validator.new(@engine).validate(area)
        unless report.errors.empty? || force
          raise ValidationError, "revision #{n} no longer validates (rollback ... force to apply anyway):\n  " \
                                 "#{report.errors.join("\n  ")}"
        end
        live = @world.areas[key.to_s]
        checkpoint_baseline(live) if live
        @world.apply_area(area, fallback: fallback)
        result = record(key, @world.areas[key.to_s], by: by, kind: "rollback", message: "rollback to revision #{n}")
        @engine.world_definitions_changed
        result
      end

      # Rollback as a background job (large areas): reading the revision,
      # building and validating it and applying it are all sliced. `done`
      # gets (revision, error).
      def rollback_async(key, n, by:, jobs:, force: false, fallback: nil, &done)
        key = key.to_s
        raise ValidationError, "#{key} is being published; wait a moment" if @world.applying?(key) || draft(key)&.publishing
        raise ValidationError, "a rollback of #{key} is already running" if rolling_back?(key)

        @rolling[key] = n
        work = lambda do
          rollback(key, n, by: by, force: force, fallback: fallback)
        ensure
          @rolling.delete(key)
        end
        jobs.start("rollback #{key}", work: work, done: done)
      end

      def rolling_back?(key) = (@rolling ||= {}).key?(key.to_s)

      # -- revisions -------------------------------------------------------------

      def revisions(key)
        @rev_index[key.to_s] ||= begin
          doc = read("#{REV_DIR}/#{key}/index.json")
          Array(doc && doc["revisions"])
        end
      end

      def revision_doc(key, n) = read("#{REV_DIR}/#{key}/#{format('%06d', n.to_i)}.json")&.dig("area")

      # `source`: an Area (its cached JSON is used) or a document Hash.
      def record(key, source, by:, kind:, message:)
        list = revisions(key)
        n = (list.last&.dig("n") || 0) + 1
        rooms = source.is_a?(Area) ? source.rooms.size : Array(source["rooms"]).size
        meta = { "n" => n, "at" => Time.now.utc.iso8601, "by" => by.to_s, "kind" => kind, "message" => message.to_s[0, 200],
                 "rooms" => rooms }
        meta["zones"] = Array(source["zones"]).size if source.is_a?(Hash) && source.key?("zones")
        body = source.is_a?(Area) ? source.definition_json : JSON.generate(source)
        doc = JSON.generate(meta.merge("area" => Area::ROOMS_MARK)).sub(JSON.generate(Area::ROOMS_MARK)) { body }
        @world.queue_write("#{REV_DIR}/#{key}/#{format('%06d', n)}.json", doc)
        list << meta
        keep = (@engine.config["world.revisions_kept"] || 50).to_i.clamp(2, 10_000)
        while list.size > keep
          old = list.shift
          @world.queue_write("#{REV_DIR}/#{key}/#{format('%06d', old['n'])}.json", :delete)
        end
        @world.queue_write("#{REV_DIR}/#{key}/index.json", { "area" => key.to_s, "revisions" => list })
        n
      end

      # Differences between two area documents, as readable lines.
      def self.diff(old_doc, new_doc)
        lines = []
        ob = (old_doc || {})
        nb = (new_doc || {})
        %w[name parent description env env_map rules restrictions builders reset_interval].each do |f|
          lines << "~ area #{f}: #{ob[f].inspect} -> #{nb[f].inspect}" if ob[f] != nb[f]
        end
        lines << "~ area environment" if Attributes.changed_fields(ob.slice("props"), nb.slice("props")).include?("environment")
        { "rooms" => "room", "prototypes" => "prototype" }.each do |coll, label|
          o = Array(ob[coll]).to_h { |h| [h["id"], h] }
          n = Array(nb[coll]).to_h { |h| [h["id"], h] }
          (n.keys - o.keys).sort.each { |id| lines << "+ #{label} #{id} (#{n[id]['name'] || n[id].dig('data', 'name')})" }
          (o.keys - n.keys).sort.each { |id| lines << "- #{label} #{id}" }
          (o.keys & n.keys).sort.each_with_index do |id, i|
            Jobs.checkpoint if (i & 255).zero?
            changed = Attributes.changed_fields(o[id], n[id])
            lines << "~ #{label} #{id}: #{changed.join(', ')}" unless changed.empty?
          end
        end
        lines << "~ resets (#{Array(ob['resets']).size} -> #{Array(nb['resets']).size})" if ob["resets"] != nb["resets"]
        (ob["records"].to_h.keys | nb["records"].to_h.keys).each do |type|
          o = ob.dig("records", type) || {}
          n = nb.dig("records", type) || {}
          (n.keys - o.keys).each { |id| lines << "+ #{type} #{id}" }
          (o.keys - n.keys).each { |id| lines << "- #{type} #{id}" }
          (o.keys & n.keys).each { |id| lines << "~ #{type} #{id}" if o[id] != n[id] }
        end
        lines
      end

      private

      def read(path)
        pending = @world.pending_document(path)
        return nil if pending == :deleted
        return pending if pending

        store.read_json(path)
      end

      # The first publish of an area records how it looked before, so the
      # very first change can be rolled back too.
      def checkpoint_baseline(live)
        return unless revisions(live.key).empty?

        record(live.key, live, by: "system", kind: "baseline", message: "state before first publish")
      end
    end
  end
end
