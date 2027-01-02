# frozen_string_literal: true

module YamiMUD
  module Studio
    class NotFound < Error; end
    class Conflict < Error
      attr_reader :current

      def initialize(message, current = nil)
        super(message)
        @current = current
      end
    end

    class BadRequest < Error; end

    # Raised when the request was accepted but its result comes later
    # (a large area being copied into a draft in the background).
    class Accepted < Error
      attr_reader :payload

      def initialize(payload)
        super("accepted")
        @payload = payload
      end
    end

    # An endpoint result that arrives later (an offline character's save
    # file being written): `start` gets the responder.
    Deferred = Struct.new(:start)

    # What the shared building helpers (Commands::Builtin::WorldBuilding)
    # expect from a command context, for a studio request: the account, its
    # role and permission checks, and a session holding the draft state.
    class Ctx
      attr_reader :engine, :session, :account

      def initialize(engine, session, account)
        @engine = engine
        @session = session
        @account = account
      end

      def world = engine.world
      def role = account&.role || "player"
      def can?(cap) = Permissions.allowed?(role, cap)
      def builder? = can?("build")
      def actor = nil
      def room = nil
      def verb = "studio"
      def args = ""
      def argv = []
      def reply(_message) = nil
      def fail!(message) = raise(CommandError, message)
      def usage! = raise(BadRequest, "bad request")

      def require!(cap)
        raise PermissionDenied, cap unless can?(cap)
      end
    end

    # The JSON API (docs/STUDIO.md lists every route). Each route is a
    # method taking (ctx, params) and returning a payload, or [status,
    # payload]. Edits go through the same scopes, field validators,
    # workspace, publishing and permission checks as the building commands.
    class API
      include Endpoints::World
      include Endpoints::Mapping
      include Endpoints::Content
      include Endpoints::Live
      include Endpoints::Drafts
      include Endpoints::Stats
      include Endpoints::Resources
      include Endpoints::Gear
      include Endpoints::Combat
      include Endpoints::Vehicles
      include Endpoints::Environs
      include Endpoints::Economy
      include Endpoints::Appearance
      include Endpoints::Companions
      include Endpoints::Parties
      include Endpoints::Notes
      include Endpoints::Extraction
      include Endpoints::Territory
      include Endpoints::Property
      include Endpoints::Warfare
      include Endpoints::Construction
      include Endpoints::Achievements
      include Endpoints::Presentation
      include Endpoints::Deployment
      include Endpoints::Triggers
      include Endpoints::Diagnostics

      WB = Commands::Builtin::WorldBuilding
      ROUTES = {}

      def self.route(verb, path, method, write: false)
        ROUTES["#{verb} #{path}"] = [method, write]
      end

      [Endpoints::World, Endpoints::Mapping, Endpoints::Content, Endpoints::Live, Endpoints::Drafts, Endpoints::Stats, Endpoints::Resources, Endpoints::Gear,
       Endpoints::Combat, Endpoints::Vehicles, Endpoints::Environs, Endpoints::Economy, Endpoints::Appearance,
       Endpoints::Companions, Endpoints::Parties, Endpoints::Notes, Endpoints::Extraction, Endpoints::Territory, Endpoints::Property, Endpoints::Warfare, Endpoints::Construction, Endpoints::Achievements, Endpoints::Presentation, Endpoints::Deployment, Endpoints::Triggers, Endpoints::Diagnostics].each do |m|
        m::ROUTES.each { |verb, path, method, write| route(verb, path, method, write: write ? true : false) }
      end

      attr_reader :engine

      def initialize(engine, sessions)
        @engine = engine
        @sessions = sessions
        @activity = []
        subscribe_activity
      end

      def shutdown = combat_shutdown

      def world = @engine.world
      def ws = @engine.workspace
      def cfg(key, default) = @engine.config["studio.#{key}"].nil? ? default : @engine.config["studio.#{key}"]

      # -- request handling -------------------------------------------------------------

      def handle(req, conn, respond)
        if req.method == "POST" && req.path == "/api/login"
          return login(req, conn, respond)
        end

        entry = ROUTES["#{req.method} #{req.path}"]
        return respond.(404, { "error" => "no such endpoint" }) unless entry

        session = @sessions.find(req.cookies[Sessions::COOKIE])
        return respond.(401, { "error" => "not logged in" }) unless session

        account = @engine.accounts.find(session.account_name)
        unless account&.allowed?("build")
          @sessions.delete(session.token)
          return respond.(403, { "error" => "builders only" })
        end
        method, write = entry
        if req.method == "POST"
          problem = post_problem(req, session)
          return respond.(403, { "error" => problem }) if problem
        end
        params = params_for(req)
        ctx = Ctx.new(@engine, session, account)
        session.draft_area = nil
        session.draft_geo = nil
        result = send(method, ctx, params)
        Log.audit("STUDIO #{account.name} #{req.path} #{audit_summary(params)}") if write
        return result.start.call(respond) if result.is_a?(Deferred)

        status, payload = result.is_a?(Array) ? result : [200, result]
        respond.(status, payload)
      rescue Accepted => e
        respond.(202, e.payload)
      rescue PermissionDenied => e
        respond.(403, { "error" => "not permitted#{e.message.empty? ? '' : " (#{e.message})"}" })
      rescue NotFound => e
        respond.(404, { "error" => e.message })
      rescue Conflict => e
        respond.(409, { "error" => e.message, "current" => e.current }.compact)
      rescue BadRequest, JSON::ParserError, KeyError, ArgumentError, TypeError => e
        respond.(400, { "error" => e.message[0, 300] })
      rescue CommandError, ValidationError => e
        respond.(422, { "error" => e.message[0, 2000] })
      end

      # Same-origin JSON with the session's CSRF token, or nothing.
      def post_problem(req, session)
        return "JSON body required" unless req.header("content-type").to_s.start_with?("application/json")
        return "missing or wrong CSRF token" unless @sessions.csrf_ok?(session, req.header("x-csrf-token"))

        origin_problem(req)
      end

      def origin_problem(req)
        origin = req.header("origin") or return nil
        host = req.header("host").to_s
        allowed = Array(cfg("allowed_origins", [])) + ["http://#{host}", "https://#{host}"]
        allowed.include?(origin) ? nil : "cross-origin request refused"
      end

      def params_for(req)
        params = req.query.dup
        if req.method == "POST" && !req.body.to_s.empty?
          body = JSON.parse(req.body, max_nesting: 32)
          raise BadRequest, "body must be a JSON object" unless body.is_a?(Hash)

          params.merge!(body)
        end
        params
      end

      def audit_summary(params)
        params.except("password", "token", "secret", "value", "data", "nodes").map { |k, v| "#{k}=#{v.to_s[0, 60]}" }.join(" ")[0, 300]
      end

      # -- login --------------------------------------------------------------------------

      FakeConn = Struct.new(:host, :busy, :conn) do
        def closed? = conn.closed?
      end

      def login(req, conn, respond)
        return respond.(403, { "error" => "JSON body required" }) unless req.header("content-type").to_s.start_with?("application/json")
        if (problem = origin_problem(req))
          return respond.(403, { "error" => problem })
        end

        body = JSON.parse(req.body.to_s, max_nesting: 4)
        name = body["account"].to_s[0, 32]
        password = body["password"].to_s[0, 256]
        return respond.(400, { "error" => "account and password required" }) if name.empty? || password.empty?

        @engine.authenticate(FakeConn.new(req.host, false, conn), name, password) do |account, why|
          if account.nil?
            respond.(why == :blocked ? 429 : 401, { "error" => why == :blocked ? "too many attempts; wait" : "wrong account or password" })
          elsif !account.allowed?("build")
            respond.(403, { "error" => "the studio is for builders" })
          else
            s = @sessions.create(account, req.host)
            Log.audit("STUDIO LOGIN #{account.name} from #{req.host}")
            secure = cfg("secure_cookie", false) ? "; Secure" : ""
            respond.(200, session_payload(account, s),
                     "Set-Cookie: #{Sessions::COOKIE}=#{s.token}; Path=/; HttpOnly; SameSite=Strict#{secure}\r\n")
          end
        end
      rescue JSON::ParserError
        respond.(400, { "error" => "bad JSON" })
      end

      def session_payload(account, s)
        { "account" => account.name, "role" => account.role, "csrf" => s.csrf, "version" => VERSION,
          "admin" => account.allowed?("admin"), "currency" => @engine.gameplay&.default_currency }
      end

      route "GET", "/api/session", :get_session
      def get_session(ctx, _p) = session_payload(ctx.account, ctx.session)

      route "POST", "/api/logout", :logout
      def logout(ctx, _p)
        @sessions.delete(ctx.session.token)
        { "ok" => true }
      end

      # -- helpers ---------------------------------------------------------------------------

      def str(p, key, required: true)
        v = p[key]
        raise BadRequest, "#{key} is required" if required && (v.nil? || v.to_s.empty?)

        v&.to_s
      end

      # A number from a request: a JSON number or a numeric string, else
      # nothing given (the default); anything else (an array, an object, a
      # word) is a bad request, never a crash.
      def num(p, key, default = nil)
        v = p[key]
        return default if v.nil? || v == ""

        case v
        when Numeric then v.to_f.finite? ? v : raise(BadRequest, "#{key} must be a number")
        when String
          f = Float(v.strip, exception: false)
          f && f.finite? ? f : raise(BadRequest, "#{key} must be a number")
        else raise BadRequest, "#{key} must be a number"
        end
      end

      def int(p, key, default = nil)
        v = num(p, key, default)
        v.nil? ? nil : v.to_f.clamp(-(2**53), 2**53).to_i
      end

      def key!(p, name = "area")
        k = str(p, name).downcase
        raise BadRequest, "#{name}: not a valid key" unless ID.key?(k) || k == YamiMUD::World::GEO_KEY

        k
      end

      def ref!(p, name = "id")
        r = str(p, name).downcase
        raise BadRequest, "#{name}: not a valid id (area:key)" unless ID.ref?(r)

        r
      end

      def page(p, list, default: 100, max: 500)
        offset = int(p, "offset", 0).clamp(0, 10_000_000)
        limit = int(p, "limit", default).clamp(1, max)
        { "total" => list.size, "offset" => offset, "limit" => limit, "items" => list[offset, limit] || [] }
      end

      def etag(json) = Digest::SHA256.hexdigest(json.to_s)[0, 16]

      def fields(target)
        target.fields.map do |f|
          raw = f.get.(target.object)
          out = { "name" => f.name, "help" => f.help, "value" => plain(raw) }.merge(field_ui(target, f, raw))
          out["json"] = json_value(raw) if STRUCTURED_KINDS.include?(out["kind"]) || structured?(raw)
          out
        end
      end

      # Structured values travel as JSON beside the text "value"
      # (kept as it was for older clients), so an editor never has to
      # reparse display text: nested lists and objects (modifiers,
      # requirements, conditions, effects) and lists of phrases round-trip.
      STRUCTURED_KINDS = %w[hash json list_text].freeze

      def structured?(raw) = raw.is_a?(Hash) || (raw.is_a?(Array) && raw.any? { |x| x.is_a?(Hash) || x.is_a?(Array) })

      def json_value(raw)
        raw = raw.to_a if raw.is_a?(Set)
        raw.nil? ? nil : JSON.parse(JSON.generate(raw))
      rescue StandardError
        nil
      end

      # How an editor may show a field: "kind" (string, text, int,
      # num, bool, enum, id, ref, list, refs, flags, coords, hash, json),
      # "options" where the choices are known, "range" for bounded numbers,
      # "group" for the inspector's sections. Taken from the engine's own
      # schemas (record field types, Attributes::SCHEMA, exit and room
      # flags, terrains); the server still validates every value as before.
      def field_ui(target, f, raw)
        name = f.name.to_s
        spec = f.respond_to?(:kind) && f.kind ? nil : WorldAttrs::SCHEMA[name]
        kind = (f.kind if f.respond_to?(:kind)) || ATTR_KINDS[spec&.dig(:type)] || NAMED_KINDS[name] || value_kind(raw)
        kind = kind.to_s
        kind = "list_text" if kind == "actions" # (one action to a line)
        ui = { "kind" => kind, "group" => FIELD_GROUPS[name] || (spec ? "Environment" : "Details") }
        ui["range"] = [spec[:range].min, spec[:range].max] if spec && spec[:range]
        options = field_options(target, name, spec)
        ui["options"] = options if options
        ui["kind"] = "flags" if name == "flags" && options
        ui
      rescue StandardError
        { "kind" => "string", "group" => "Details" }
      end

      WorldAttrs = YamiMUD::Attributes
      ATTR_KINDS = { id: "id", int: "int", num: "num", bool: "bool", enum: "enum", list: "list", string: "string", counts: "hash" }.freeze
      NAMED_KINDS = { "description" => "text", "coords" => "coords", "props" => "hash", "flags" => "list", "keywords" => "list", "to" => "ref" }.freeze
      FIELD_GROUPS = { "name" => "Basics", "description" => "Basics", "keywords" => "Basics", "short" => "Basics", "long" => "Basics",
                       "flags" => "Behaviour", "coords" => "Placement", "to" => "Basics", "props" => "Advanced", "data" => "Advanced" }.freeze

      def value_kind(raw)
        case raw
        when true, false then "bool"
        when Integer then "int"
        when Float then "num"
        when Hash then "hash"
        when Array, Set then raw.to_a.all? { |x| x.is_a?(String) || x.is_a?(Symbol) } ? "list" : "json"
        when String then raw.length > 80 || raw.include?("\n") ? "text" : "string"
        else "string"
        end
      end

      def field_options(target, name, spec)
        obj = target.object
        type = target.fields.find { |f| f.name.to_s == name }&.help.to_s[/\A(trigger|timer) /, 1]
        return RECORD_CHOICES.dig(type, name) if type && RECORD_CHOICES.dig(type, name)

        if name == "flags"
          return YamiMUD::Exit::FLAGS if obj.is_a?(YamiMUD::Exit)
          return Building::Validator.room_flags(@engine.content, @engine) if obj.is_a?(YamiMUD::Room)
        end
        return Array(spec[:values]).map(&:to_s) if spec && spec[:values]
        return (@engine.content.all(:terrain).map { |d| d.id.to_s } | world.geography.terrains.keys | ["default"]).sort if name == "terrain"

        nil
      end

      RECORD_CHOICES = {
        "trigger" => { "on" => Triggers::Events::LIST.keys, "who" => Triggers::WHO, "per" => Triggers::PER },
        "timer" => { "start" => Timers::START, "downtime" => Timers::DOWNTIME.keys }
      }.freeze

      # A field value in full, as an editor shows it (the terminal
      # formatter shortens values and adds colour codes).
      def plain(v)
        case v
        when nil then ""
        when Array then v.any? { |x| x.is_a?(Hash) || x.is_a?(Array) } ? JSON.generate(v) : v.join(" ")
        when Hash then v.empty? ? "" : JSON.generate(v)
        when Set then v.to_a.join(" ")
        else v.to_s
        end
      end

      # Sets one field through the editor's own validator.
      def set_field(ctx, target, field_name, value)
        f = target.fields.find { |x| x.name == field_name.to_s } or raise BadRequest, "no field #{field_name}"
        value = value.is_a?(String) ? value : JSON.generate(value)
        # An emptied list, set or optional value means "unset" (the editors
        # treat a blank list edit as "no change").
        if value.strip.empty? && !f.get.(target.object).is_a?(String)
          value = "none"
        end
        f.set.(target.object, value, WB::EditContext.new(ctx, target.scope, target.geo))
        target.on_change.call
      end

      def area_visible?(ctx, area) = ctx.can?("admin") || ctx.world.can_build?(ctx.account, area)

      # A live NPC or object a builder may work on (0.27.1): what is a
      # player's (it, or what holds it: their companion, vehicle, bound
      # item, corpse; YamiMUD::Ownership) is admins', as in the commands;
      # anything else belongs to its area's builders.
      def live_entity!(ctx, e, what = "that")
        return e if ctx.can?("admin")

        c = YamiMUD::Ownership.claim(@engine, e) and raise PermissionDenied, "#{c}'s things (admins)"
        area = e.room&.area
        raise PermissionDenied, "#{what}'s area" unless area && area_visible?(ctx, area)

        e
      end

      # The draft an edit goes to: the studio always edits drafts. Starts
      # one when needed (a large area in the background: 202 until ready).
      def draft_scope(ctx, key)
        live = world.areas[key]
        d = ws.draft(key)
        raise NotFound, "no area #{key}" unless d || live

        begin
          WB.check_build!(ctx, d ? d.area : live)
        rescue CommandError => e
          raise PermissionDenied, e.message
        end
        unless d
          raise Accepted, { "preparing" => key } if ws.preparing?(key)

          if live.rooms.size >= (@engine.config["world.background_rooms"] || 1000).to_i
            ws.start_async(key, by: ctx.account.name.downcase, jobs: @engine.jobs) { |_d, err| err && Log.warn("studio draft #{key}: #{err.message}") }
            raise Accepted, { "preparing" => key, "message" => "copying #{live.rooms.size} rooms into a draft" }
          end
          ws.start(key, by: ctx.account.name.downcase)
        end
        ctx.session.draft_area = key
        WB.scope(ctx, key)
      end

      def geo_scope(ctx)
        ws.start_geo(by: ctx.account.name.downcase) unless ws.geo_draft
        ctx.session.draft_geo = true
        ws.geo_draft.geo
      end

      # -- undo / redo -------------------------------------------------------------------

      # Records an edit for undo: snapshots of the parts it touches before
      # and after. Parts: [:room, id], [:proto, id], [:meta], [:geo].
      def change(ctx, key, label, parts)
        holder = key == YamiMUD::World::GEO_KEY ? ws.geo_draft : ws.draft(key)
        before = parts.map { |part| snapshot(key, part) }
        result = yield
        holder ||= key == YamiMUD::World::GEO_KEY ? ws.geo_draft : ws.draft(key)
        after = parts.map { |part| snapshot(key, part) }
        if holder && before != after
          h = History.for(holder)
          h.push(label: label, by: ctx.account.name.downcase, parts: parts, before: before, after: after)
          # Who has worked on the draft (shown to other builders).
          if key == YamiMUD::World::GEO_KEY
            ws.save_geo(by: ctx.account.name.downcase)
          elsif !holder.editors.include?(ctx.account.name.downcase)
            ws.save(holder, by: ctx.account.name.downcase)
          end
        end
        result
      end

      def snapshot(key, part)
        return JSON.generate(ws.geo_draft&.geo&.to_h) if part[0] == :geo

        area = ws.draft(key)&.area or return nil
        case part[0]
        when :room then (r = area.rooms[part[1]]) && (area.cached_room_json(r.id) || JSON.generate(r.to_h))
        when :proto then (pr = area.prototypes[part[1]]) && JSON.generate(pr.to_h)
        when :meta then JSON.generate(area.meta_h.except("rooms", "prototypes", "version"))
        end
      end

      # -- live activity (economy inspection) ------------------------------------------------

      def subscribe_activity
        ev = @engine.events
        ev.unsubscribe_owner(:studio)
        %i[bought sold harvested shop_restocked mechanism_changed].each do |name|
          ev.subscribe(name, owner: :studio) do |e|
            @activity << activity_entry(name, e)
            @activity.shift while @activity.size > 500
          end
        end
      end

      def activity_entry(name, e)
        who = e[:actor].respond_to?(:name) ? e[:actor].name : nil
        { "at" => Time.now.utc.iso8601, "event" => name.to_s, "who" => who, "shop" => e[:shop_id] || e[:shop],
          "total" => e[:total] || e[:price], "currency" => e[:currency], "item" => e[:proto] || e[:node]&.proto_id || e[:item]&.proto_id,
          "to" => e[:to], "area" => (e[:actor].respond_to?(:room) ? e[:actor].room&.area&.key : nil) }.compact
      end
    end
  end
end
