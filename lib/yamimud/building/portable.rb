# frozen_string_literal: true

module YamiMUD
  module Building
    # World content as a file (docs/PORTABLE.md): areas, zones, prototypes,
    # quests, dialogue, triggers, timers and every other record, written as
    # JSON or YAML with what it needs to work, and read back in: looked at
    # first, then all of it or nothing.
    #
    # Never in such a file: accounts, characters, who builds or owns what,
    # what players built, things lying about, money, or a pack's Ruby.
    class Portable
      FORMAT = "yamimud-content"
      SCHEMA = 1
      MAX_BYTES = 16 * 1024 * 1024
      MAX_NESTING = 40
      # What an import does with things that are there and differ.
      MODES = {
        "new" => "refuses if anything differs from what is there",
        "skip" => "leaves what is there as it is, and adds the rest",
        "replace" => "puts the file's version in place of what differs"
      }.freeze
      AREA_FIELDS = %w[name parent description env env_map rules restrictions flags reset_interval props].freeze
      # Collections one may ask for instead of everything.
      PARTS = { "rooms" => "rooms with their exits", "npcs" => "NPC prototypes", "items" => "object and equipment prototypes",
                "vehicles" => "vehicle and mount prototypes", "resets" => "what appears where" }.freeze
      PRIVATE_KEYS = %w[builders owners account account_name created_by edited_by].freeze
      # (a shop or a mine may belong to a faction: that is content)
      PUBLIC_OWNER = /\A(?:faction|org|alliance|zone|area|territory|npc|treasury|business):/

      Change = Struct.new(:what, :id, :state, :detail, keyword_init: true) do
        def to_h = { "what" => what, "id" => id, "state" => state, "detail" => detail }.compact
      end

      # What came of looking at a file: errors stop an import, conflicts stop
      # it unless the mode says what to do with them.
      Plan = Struct.new(:doc, :mode, :changes, :errors, :warnings, :missing, :areas, :geo, keyword_init: true) do
        def conflicts = changes.select { |c| c.state == "differs" }
        def news = changes.select { |c| c.state == "new" }
        def sames = changes.select { |c| c.state == "same" }
        def ok? = errors.empty? && (mode != "new" || conflicts.empty?)
        def nothing? = ok? && news.empty? && (conflicts.empty? || mode == "skip")

        def to_h
          { "ok" => ok?, "mode" => mode, "errors" => errors, "warnings" => warnings, "missing" => missing,
            "new" => news.size, "same" => sames.size, "differs" => conflicts.size, "changes" => changes.reject { |c| c.state == "same" }.first(500).map(&:to_h) }
        end
      end

      attr_reader :engine

      def initialize(engine)
        @engine = engine
      end

      def world = @engine.world
      def dir = File.join(@engine.store.root, "exports")

      # -- writing ------------------------------------------------------------------------------------------

      # what: ["area:town", "zone:hills", "record:quest:errand", "records:faction"].
      # parts: only these (rooms, npcs, items, or record types such as quest).
      def export(what, parts: nil)
        what = Array(what).map { |w| w.to_s.downcase }.reject(&:empty?).uniq
        raise ValidationError, "export what? area:<key>, zone:<key>, records:<type> or record:<type>:<id>" if what.empty?

        content = { "areas" => [], "zones" => [], "records" => {}, "terrains" => {} }
        @left_out = 0
        what.each { |w| add(content, w, check_parts(parts)) }
        content.delete_if { |_, v| v.empty? }
        raise ValidationError, "there is nothing in it" if content.empty?

        { "format" => FORMAT, "schema" => SCHEMA,
          "made" => { "at" => Time.now.utc.iso8601, "engine" => VERSION, "of" => what, "parts" => parts, "left_out" => @left_out.positive? ? "#{@left_out} rooms built by players" : nil }.compact,
          "source" => { "packs" => @engine.loader.loaded.keys, "areas" => content["areas"].to_a.to_h { |a| [a["key"], @engine.loader.area_pack(a["key"])] }.compact }.reject { |_, v| v.empty? },
          "needs" => needs(content), "content" => content, "checksum" => Portable.checksum(content) }
      end

      def check_parts(parts)
        return nil if parts.nil? || parts.empty?

        bad = parts.reject { |p| PARTS.key?(p) || Records.type?(p) }
        raise ValidationError, "there is no part #{bad.join(', ')}: #{PARTS.keys.join(', ')}, or a record type (#{Records::BUILTIN.keys.join(', ')}, ...)" unless bad.empty?

        parts
      end

      def add(content, what, parts)
        kind, key, id = what.split(":", 3)
        case kind
        when "area"
          area = world.areas[key] or raise ValidationError, "there is no area #{key}"
          raise ValidationError, "#{key} is the inside of a vehicle" if inside_vehicle?(area)

          content["areas"] << area_doc(area, parts) unless content["areas"].any? { |a| a["key"] == key }
        when "zone"
          world.geography[key] or raise ValidationError, "there is no zone #{key}"
          zones = [world.geography[key]]
          zones.each { |z| zones.concat(world.geography.children(z.key)) }
          zones.each { |z| content["zones"] << clean(z.to_h) unless content["zones"].any? { |x| x["key"] == z.key } }
          keys = zones.map(&:key)
          world.areas.each_value { |a| add(content, "area:#{a.key}", parts) if keys.include?(a.parent) && !inside_vehicle?(a) }
        when "records"
          raise ValidationError, "there is no record type #{key}" unless Records.type?(key)

          all = world.geography.records[key] || {}
          raise ValidationError, "there are no global #{key} records (those of an area go with the area)" if all.empty?

          content["records"][key] = clean(all)
        when "record"
          rec = world.geography.records.dig(key, id) or raise ValidationError, "there is no global #{key} #{id}"
          (content["records"][key] ||= {})[id] = clean(rec)
        when "terrains" then content["terrains"] = clean(world.geography.terrains)
        else raise ValidationError, "export area:<key>, zone:<key>, records:<type>, record:<type>:<id> or terrains, not #{what}"
        end
      end

      def inside_vehicle?(area)
        vs = @engine.vehicles
        r = area.rooms.each_value.first
        vs.enabled? && r && !vs.vehicle_of_room(r).nil?
      end

      def area_doc(area, parts)
        doc = JSON.parse(area.definition_json)
        made = doc["rooms"].map { |r| r["id"] }.select { |id| built_by_players?(id) }
        @left_out += made.size
        doc["rooms"].reject! { |r| made.include?(r["id"]) }
        doc["rooms"].each { |r| r["exits"] = Array(r["exits"]).reject { |x| made.include?(x["to"]) || x["expires_at"] } if r["exits"].is_a?(Array) }
        doc = clean(doc)
        return doc unless parts

        kinds = { "npcs" => "npc", "items" => "item", "vehicles" => "vehicle" }.slice(*parts).values
        out = { "key" => doc["key"], "name" => doc["name"], "partial" => true }
        out["rooms"] = doc["rooms"] if parts.include?("rooms")
        out["resets"] = doc["resets"] if parts.include?("resets")
        out["prototypes"] = doc["prototypes"].select { |p| kinds.include?(p["kind"]) } unless kinds.empty?
        out["records"] = doc["records"].to_h.slice(*parts)
        out.reject { |_, v| v.respond_to?(:empty?) && v.empty? }
      end

      def built_by_players?(id)
        r = world.room(id)
        c = @engine.construction
        c.enabled? && r ? !c.structure_at(r).nil? : false
      end

      # Without what says who somebody is. (Deep: a record may hold lists.)
      def clean(v)
        case v
        when Hash then v.each_with_object({}) { |(k, x), h| h[k.to_s] = clean(x) unless private?(k.to_s, x) }
        when Array then v.map { |x| clean(x) }
        else v
        end
      end

      def private?(key, value)
        return false if value.is_a?(Hash)
        return !value.to_s.match?(PUBLIC_OWNER) if key == "owner"

        PRIVATE_KEYS.include?(key)
      end

      # What the file's content points to and does not hold itself: what must
      # be there where it is read in.
      def needs(content)
        mine = Hash.new { |h, k| h[k] = Set.new }
        content["areas"].to_a.each do |a|
          Array(a["rooms"]).each { |r| mine["rooms"] << r["id"] }
          Array(a["prototypes"]).each { |p| mine["prototypes"] << p["id"] }
        end
        found = Hash.new { |h, k| h[k] = Set.new }
        each_string(content) do |s|
          next unless s.include?(":") && s.length <= 1000

          s.scan(/(?<![a-z0-9_])(?=([a-z][a-z0-9_]*:[a-z0-9_]+))/) do |(ref)|
            next if mine["rooms"].include?(ref) || mine["prototypes"].include?(ref)

            found["rooms"] << ref if world.room(ref)
            found["prototypes"] << ref if world.prototype(ref)
          end
        end
        defs = definitions_used(content)
        out = { "zones" => (content["areas"].to_a + content["zones"].to_a).filter_map { |x| x["parent"] }.uniq - content["zones"].to_a.map { |z| z["key"] },
                "rooms" => found["rooms"].to_a.sort, "prototypes" => found["prototypes"].to_a.sort, "definitions" => defs,
                "packs" => defs.flat_map { |kind, ids| ids.filter_map { |id| @engine.content.get(kind, id)&.pack&.to_s } }.uniq.sort }
        out.reject { |_, v| v.empty? }
      end

      def each_string(v, &blk)
        case v
        when String then blk.call(v)
        when Hash then v.each { |k, x| blk.call(k.to_s) && nil; each_string(x, &blk) }
        when Array then v.each { |x| each_string(x, &blk) }
        end
      end

      # Definitions of content packs the content names: terrains, climates,
      # calendars, behaviours, mechanisms, hooks, named conditions.
      def definitions_used(content)
        out = Hash.new { |h, k| h[k] = Set.new }
        note = ->(kind, id) { out[kind] << id.to_s if id.is_a?(String) && @engine.content.get(kind, id) }
        envs = content["areas"].to_a.flat_map { |a| [a["env"]] + Array(a["rooms"]).map { |r| r["attrs"] } } + content["zones"].to_a.map { |z| z["env"] }
        envs.grep(Hash).each { |e| { "terrain" => "terrain", "climate" => "climate", "calendar" => "calendar" }.each { |k, kind| note.(kind, e[k]) } }
        content["areas"].to_a.flat_map { |a| Array(a["prototypes"]) }.each do |p|
          data = p["data"] || p
          Array(data["behaviors"]).each { |b| note.("behavior", b) }
          %w[mechanism resource dialogue].each { |k| note.(k, data[k]) }
        end
        each_string(content) do |s|
          s.scan(/(?<![a-z0-9_])condition:([a-z0-9_]+)/) { |(id)| note.("condition", id) || note.("exit_condition", id) }
          s.scan(/\A(?:run|start|stop) ([a-z0-9_]+)/) { |(id)| note.("world_action", id) || note.("timer", id) }
        end
        out.transform_values { |x| x.to_a.sort }
      end

      def self.checksum(content) = Digest::SHA256.hexdigest(JSON.generate(sorted(content)))

      def self.sorted(v)
        case v
        when Hash then v.sort_by { |k, _| k.to_s }.to_h { |k, x| [k.to_s, sorted(x)] }
        when Array then v.map { |x| sorted(x) }
        else v
        end
      end

      def self.write(doc, format = "json")
        case format.to_s
        when "json" then JSON.pretty_generate(doc)
        when "yaml", "yml" then YAML.dump(JSON.parse(JSON.generate(doc)))
        else raise ValidationError, "the format is json or yaml"
        end
      end

      # -- files (data/exports) --------------------------------------------------------------------------------------

      FILE = /\A[a-z0-9][a-z0-9_-]{0,63}\.(json|ya?ml)\z/

      def self.file!(name)
        n = name.to_s.downcase
        raise ValidationError, "file names are small letters, digits, - and _, ending in .json or .yml" unless FILE.match?(n)

        n
      end

      def save_file(doc, name)
        name = Portable.file!(name)
        FileUtils.mkdir_p(dir)
        AtomicFile.write(File.join(dir, name), Portable.write(doc, name[/\.(\w+)\z/, 1]), keep_previous: false)
        name
      end

      def files
        return [] unless File.directory?(dir)

        Dir.children(dir).grep(FILE).sort.map { |f| (st = File.stat(File.join(dir, f))) && { "name" => f, "bytes" => st.size, "at" => st.mtime.to_i } }
      end

      def read_file(name)
        name = Portable.file!(name)
        path = File.join(dir, name)
        raise ValidationError, "there is no file #{name} in #{dir}" unless File.file?(path) && !File.symlink?(path)
        raise ValidationError, "#{name} is larger than #{MAX_BYTES / 1024 / 1024} MB" if File.size(path) > MAX_BYTES

        Portable.read(File.read(path, encoding: "UTF-8"), name[/\.(\w+)\z/, 1])
      end

      # Text -> the document. YAML is read as plain data: no objects, no
      # aliases, nothing that could be more than it seems.
      def self.read(text, format = nil)
        raise ValidationError, "the file is too large" if text.bytesize > MAX_BYTES
        raise ValidationError, "the file is not valid UTF-8" unless text.dup.force_encoding(Encoding::UTF_8).valid_encoding?

        format ||= text.lstrip.start_with?("{") ? "json" : "yaml"
        doc = format.to_s == "json" ? JSON.parse(text, max_nesting: MAX_NESTING) : YAML.safe_load(text, permitted_classes: [], permitted_symbols: [], aliases: false)
        raise ValidationError, "the file holds no content document" unless doc.is_a?(Hash)

        Props.check!(doc)
      rescue JSON::ParserError, Psych::Exception => e
        raise ValidationError, "the file cannot be read: #{e.message.to_s.lines.first.to_s.strip[0, 200]}"
      end

      # -- looking at a file ---------------------------------------------------------------------------------------------

      # Everything an import would do, without doing it. rename: {"old" =>
      # "new"} area keys.
      def plan(doc, mode: "new", rename: {}, by: nil)
        raise ValidationError, "the mode is #{MODES.keys.join(', ')}" unless MODES.key?(mode.to_s)

        pl = Plan.new(mode: mode.to_s, changes: [], errors: [], warnings: [], missing: [], areas: {}, geo: nil)
        content = check_document(doc, pl)
        pl.doc = doc
        return pl unless pl.errors.empty?

        content = renamed(content, rename) unless rename.empty?
        plan_geography(pl, content)
        content["areas"].to_a.each { |a| plan_area(pl, a, by) }
        check_needs(pl, doc, content)
        validate(pl) if pl.errors.empty?
        pl
      rescue KeyError, NoMethodError, TypeError, ArgumentError => e
        # (a file that is not what it says: told as such, never a crash)
        pl ||= Plan.new(mode: mode.to_s, changes: [], errors: [], warnings: [], missing: [], areas: {})
        pl.errors << "the file is not put together as an export is (#{e.class}: #{e.message.to_s.lines.first.to_s.strip[0, 160]})"
        pl
      end

      def check_document(doc, pl)
        pl.errors << "it is not a #{FORMAT} file" unless doc["format"] == FORMAT
        v = doc["schema"]
        pl.errors << "its schema is #{v.inspect}; this server reads #{SCHEMA}" unless v.is_a?(Integer) && v.between?(1, SCHEMA)
        content = doc["content"]
        unless content.is_a?(Hash)
          pl.errors << "it has no content"
          return {}
        end
        bad = content.keys - %w[areas zones records terrains]
        pl.errors << "it holds #{bad.join(', ')}, which this server does not know" unless bad.empty?
        pl.errors << "its areas and zones must be lists" unless content["areas"].to_a.all?(Hash) && content["zones"].to_a.all?(Hash)
        pl.warnings << "it was changed after it was exported (its checksum does not fit)" if doc["checksum"] && doc["checksum"] != Portable.checksum(content)
        names = content["areas"].to_a.map { |a| a["key"] }
        pl.errors << "an area is in it twice: #{names.tally.select { |_, n| n > 1 }.keys.join(', ')}" if names.uniq.size != names.size
        content
      end

      def renamed(content, names)
        names = names.to_h { |k, v| [k.to_s.downcase, v.to_s.downcase] }
        names.each do |from, to|
          raise ValidationError, "'#{to}' is no area key (small letters, digits, _)" unless ID.key?(to)
          raise ValidationError, "there is no area #{from} in the file" unless content["areas"].to_a.any? { |a| a["key"] == from }
        end
        text = ->(s) { names.reduce(s) { |t, (from, to)| t.gsub(/(?<![a-z0-9_])#{Regexp.escape(from)}:(?=[a-z0-9_])/, "#{to}:").gsub(/(?<![a-z0-9_])area:#{Regexp.escape(from)}(?![a-z0-9_])/, "area:#{to}") } }
        walk = lambda do |v|
          case v
          when String then text.(v)
          when Hash then v.to_h { |k, x| [text.(k.to_s), walk.(x)] }
          when Array then v.map { |x| walk.(x) }
          else v
          end
        end
        out = walk.(content)
        out["areas"].each { |a| a["key"] = names[a["key"]] if names.key?(a["key"]) }
        out
      end

      def note(pl, what, id, old, new, detail = nil)
        state = if old.nil? then "new"
                elsif clean(old) == clean(new) then "same"
                else "differs"
                end
        pl.changes << Change.new(what: what, id: id, state: state, detail: state == "differs" ? detail : nil)
        # which of the two is to be there afterwards
        return old if state == "same" || (state == "differs" && pl.mode != "replace")

        # (whose it is stays as it was: the file does not say)
        old.is_a?(Hash) && new.is_a?(Hash) ? old.select { |k, v| private?(k, v) }.merge(new) : new
      end

      def fields_changed(old, new) = Attributes.changed_fields(clean(old), clean(new)).first(8).join(", ")

      def plan_geography(pl, content)
        return if content["zones"].to_a.empty? && content["records"].to_h.empty? && content["terrains"].to_h.empty?

        doc = world.geography.to_h
        content["zones"].to_a.each do |z|
          old = doc["zones"].find { |x| x["key"] == z["key"] }
          keep = note(pl, "zone", z["key"], old, z, old && fields_changed(old, z))
          next if keep.equal?(old)

          doc["zones"].delete(old)
          doc["zones"] << z.merge("owners" => old ? old["owners"] : [])
        end
        content["records"].to_h.each do |type, recs|
          next pl.errors << "there is no record type #{type} here" unless Records.type?(type)

          recs.each do |id, rec|
            old = doc.dig("records", type, id)
            keep = note(pl, type, id, old, rec, old && fields_changed(old, rec))
            ((doc["records"] ||= {})[type] ||= {})[id] = keep.equal?(old) ? old : Records.check(type, keep)
          rescue ValidationError => e
            pl.errors << "#{type} #{id}: #{e.message}"
          end
        end
        content["terrains"].to_h.each do |id, t|
          old = doc.dig("terrains", id)
          keep = note(pl, "terrain", id, old, t, old && fields_changed(old, t))
          (doc["terrains"] ||= {})[id] = keep
        end
        pl.geo = Geography.detached(doc, levels: world.geography.levels) if pl.errors.empty?
      rescue ValidationError => e
        pl.errors << "the geography: #{e.message}"
      end

      def plan_area(pl, a, by)
        key = a["key"].to_s
        return pl.errors << "an area has no proper key (#{key.inspect[0, 40]})" unless ID.key?(key) && key != World::GEO_KEY

        live = world.areas[key]
        return pl.errors << "#{key} is the inside of a vehicle here" if live && inside_vehicle?(live)

        doc = live ? JSON.parse(live.definition_json) : { "format" => Area::FORMAT, "key" => key, "name" => a["name"] || key, "builders" => [by].compact, "rooms" => [], "prototypes" => [], "resets" => [], "records" => {} }
        if live.nil? then pl.changes << Change.new(what: "area", id: key, state: "new")
        elsif !a["partial"]
          AREA_FIELDS.each do |f|
            next if clean(doc[f]) == clean(a[f]) || (blank?(doc[f]) && blank?(a[f]))

            pl.changes << Change.new(what: "area", id: key, state: "differs", detail: f)
            doc[f] = a[f] if pl.mode == "replace"
          end
        end
        AREA_FIELDS.each { |f| doc[f] = a[f] if a.key?(f) && !a["partial"] } if live.nil?
        { "rooms" => "room", "prototypes" => "prototype" }.each do |list, what|
          have = doc[list].to_h { |h| [h["id"], h] }
          Array(a[list]).each do |h|
            old = have[h["id"]]
            keep = note(pl, what, h["id"], old, h, old && fields_changed(old, h))
            have[h["id"]] = keep
          end
          doc[list] = have.values
        end
        resets(pl, doc, a)
        a["records"].to_h.each do |type, recs|
          next pl.warnings << "#{key}: there is no record type #{type} here; left out" unless Records.type?(type)

          recs.each do |id, rec|
            old = doc.dig("records", type, id)
            keep = note(pl, type, "#{key}:#{id}", old, rec, old && fields_changed(old, rec))
            ((doc["records"] ||= {})[type] ||= {})[id] = keep.equal?(old) ? old : Records.check(type, keep)
          rescue ValidationError => e
            pl.errors << "#{key}: #{type} #{id}: #{e.message}"
          end
        end
        doc["next_id"] = [doc["next_id"].to_i, a["next_id"].to_i].max if doc["next_id"] || a["next_id"]
        pl.areas[key] = World::Publishing.detached_area(doc)
      rescue ValidationError => e
        pl.errors << "#{key}: #{e.message}"
      end

      def blank?(v) = v.nil? || (v.respond_to?(:empty?) && v.empty?)

      # Resets have numbers of their own in each world: told apart by what
      # appears where.
      def resets(pl, doc, a)
        sig = ->(r) { [r["type"], r["proto"], r["room"]] }
        have = Array(doc["resets"]).map(&sig)
        ids = Array(doc["resets"]).map { |r| r["id"] }
        Array(a["resets"]).grep(Hash).each do |r|
          next if have.include?(sig.(r))

          id = r["id"].nil? || ids.include?(r["id"]) ? SecureRandom.hex(4) : r["id"]
          ids << id
          (doc["resets"] ||= []) << r.merge("id" => id)
          pl.changes << Change.new(what: "reset", id: "#{a['key']}: #{r['proto']} in #{r['room']}", state: "new")
        end
      end

      # What the file says it needs, and is neither here nor in the file.
      def check_needs(pl, doc, _content)
        n = doc["needs"].is_a?(Hash) ? doc["needs"] : {}
        zones = pl.geo ? pl.geo.zones.keys : world.geography.zones.keys
        rooms = pl.areas.each_value.flat_map { |a| a.rooms.keys }
        protos = pl.areas.each_value.flat_map { |a| a.prototypes.keys }
        pl.missing.concat((Array(n["zones"]) - zones).map { |z| "zone #{z}" })
        pl.missing.concat(Array(n["rooms"]).reject { |r| rooms.include?(r) || world.room(r) }.map { |r| "room #{r}" })
        pl.missing.concat(Array(n["prototypes"]).reject { |r| protos.include?(r) || world.prototype(r) }.map { |r| "prototype #{r}" })
        n["definitions"].to_h.each { |kind, ids| Array(ids).each { |id| pl.missing << "#{kind} #{id}" unless @engine.content.kind?(kind) && @engine.content.get(kind, id) } }
        pl.missing.concat((Array(n["packs"]) - @engine.loader.loaded.keys).map { |x| "content pack #{x}" })
        pl.warnings << "#{pl.missing.size} thing#{'s' if pl.missing.size > 1} it needs #{pl.missing.size > 1 ? 'are' : 'is'} not here: #{pl.missing.first(12).join(', ')}#{', ...' if pl.missing.size > 12}" unless pl.missing.empty?
      end

      # As publishing a draft would check it, the file's areas knowing each
      # other. Trouble that is in the game already does not count against it.
      def validate(pl)
        pl.areas.each do |key, area|
          before = world.areas[key] ? Validator.new(@engine).validate(world.areas[key]).errors : []
          r = Validator.new(@engine, also: pl.areas.values).validate(area)
          pl.errors.concat((r.errors - before).map { |e| "#{key}: #{e}" })
          pl.warnings.concat(r.warnings.first(20).map { |w| "#{key}: #{w}" }) if world.areas[key].nil?
        end
        return unless pl.geo

        before = @engine.workspace.validate_geo(world.geography).errors
        pl.errors.concat(@engine.workspace.validate_geo(pl.geo).errors - before)
      end

      # -- bringing it in -------------------------------------------------------------------------------------------------

      # All of it or nothing. What was there is kept as a revision of each
      # area ('revision list'), so an import can also be taken back later.
      def apply!(plan, by:, source: "a file")
        raise ValidationError, "the file cannot be brought in:\n  #{plan.errors.first(20).join("\n  ")}" unless plan.errors.empty?
        unless plan.ok?
          raise ValidationError, "#{plan.conflicts.size} thing#{'s' if plan.conflicts.size != 1} in the file differ#{'s' if plan.conflicts.size == 1} from what is here " \
                                 "(#{plan.conflicts.first(6).map { |c| "#{c.what} #{c.id}" }.join(', ')}#{', ...' if plan.conflicts.size > 6}): say replace or skip"
        end
        busy = plan.areas.keys.select { |k| world.applying?(k) || @engine.workspace.draft(k)&.publishing }
        raise ValidationError, "#{busy.join(', ')} #{busy.size == 1 ? 'is' : 'are'} being published; wait a moment" unless busy.empty?

        ws = @engine.workspace
        was = plan.areas.keys.to_h { |k| [k, world.areas[k] && JSON.parse(world.areas[k].definition_json)] }
        geo_was = world.geography.to_h
        done = []
        begin
          bring_in_geography(plan, done)
          plan.areas.each do |key, area|
            done << key
            world.apply_area(area)
          end
          yield if block_given? # (tests: what goes wrong at the very end)
          @engine.world_definitions_changed
        rescue StandardError, ScriptError => e
          take_back(done, was, geo_was)
          raise e.is_a?(ValidationError) ? e : ValidationError.new("the import went wrong and everything was put back (#{e.class}: #{e.message})")
        end
        revisions = {}
        plan.areas.each_key do |key|
          ws.record(key, was[key], by: "system", kind: "baseline", message: "state before the import") if was[key] && ws.revisions(key).empty?
          revisions[key] = ws.record(key, world.areas[key], by: by, kind: "import", message: "imported from #{source}")
        end
        ws.record_geo_edit(by: by, message: "imported from #{source}") if plan.geo
        world.note_change!
        { "areas" => revisions, "new" => plan.news.size, "replaced" => plan.mode == "replace" ? plan.conflicts.size : 0, "left" => plan.mode == "skip" ? plan.conflicts.size : 0 }
      end

      def bring_in_geography(plan, done)
        return unless plan.geo

        done << :geography
        world.geography.replace_with(plan.geo)
        world.rehome_areas!
        world.geo_changed!
      end

      def take_back(done, was, geo_was)
        done.reverse_each do |key|
          if key == :geography
            world.geography.replace_with(Geography.detached(geo_was, levels: world.geography.levels))
            world.rehome_areas!
          elsif was[key] then world.apply_area(World::Publishing.detached_area(was[key]))
          else world.delete_area(key)
          end
        end
        world.geo_changed!
        @engine.world_definitions_changed
      end
    end
  end
end
