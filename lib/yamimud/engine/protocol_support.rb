# frozen_string_literal: true

module YamiMUD
  class Engine
    # Engine-side implementation of client protocols: the data provider for
    # Protocols::Client (MSSP variables, MSDP variables, inbound GMCP) and the
    # standard out-of-band messages sent to clients such as Mudlet.
    #
    # GMCP sent by the engine (all content-neutral):
    #   Char.Name, Room.Info, Comm.Channel.List, Comm.Channel.Text, Core.Goodbye,
    #   Yami.Line (what the next text is about; only to clients that ask for it),
    #   Char.Login.Default / Char.Login.Result (Mudlet GMCP authentication),
    #   Client.GUI, Client.Map, Client.Media.Default, External.Discord.Info/Status
    # Content packs send their own (e.g. Char.Vitals) with api.gmcp.
    # What the server can send or take is registered (gmcp_packages) and,
    # from 1.0.28, announced to the client: advertise_gmcp.
    module ProtocolSupport
      MsdpVariable = Struct.new(:name, :owner, :block)

      def enabled_protocols
        Protocols::Client::ALL.select { |p| config["protocols.#{p}"] != false }
      end

      # Stable positive integer for a room id (GMCP/MSDP room numbers).
      def room_num(room) = room ? Zlib.crc32(room.id) & 0x7fffffff : 0

      # -- MSSP ---------------------------------------------------------------

      def mssp_variables
        on = ->(p) { enabled_protocols.include?(p) ? 1 : 0 }
        world = @world
        protos = world ? world.areas.values.flat_map { |a| a.prototypes.values } : []
        tls_port = @server&.port("tls")
        vars = {
          "NAME" => config["server.name"],
          "PLAYERS" => world ? world.players.count(&:online?) : 0,
          "UPTIME" => (@boot_time || Time.now).to_i,
          "CODEBASE" => "YamiMUD #{VERSION}",
          "FAMILY" => "Custom",
          "CRAWL DELAY" => -1,
          "PORT" => @server&.port("telnet"),
          "SSL" => tls_port,
          "TLS" => tls_port,
          "AREAS" => world&.areas&.size || 0,
          "ROOMS" => world ? world.rooms.size : 0,
          "MOBILES" => protos.count { |p| p.kind == "npc" },
          "OBJECTS" => protos.count { |p| p.kind == "item" },
          "HELPFILES" => @content.ids(:help_topic).size + @commands.all.size,
          "RACES" => @content.all(:race).size,
          "CLASSES" => @content.all(:character_class).size,
          "SKILLS" => @content.all(:skill).size,
          "LEVELS" => 0,
          "CHARSET" => "UTF-8",
          "ANSI" => 1, "UTF-8" => 1, "VT100" => 0, "XTERM 256 COLORS" => 1, "XTERM TRUE COLORS" => 1,
          "GMCP" => on.("gmcp"), "MSDP" => on.("msdp"), "MCCP" => on.("mccp"), "MSSP" => 1, "MXP" => on.("mxp"),
          "MSP" => 0, "ATCP" => 0, "PUEBLO" => 0, "ZMP" => 0,
          "PAY TO PLAY" => 0, "PAY FOR PERKS" => 0, "HIRING BUILDERS" => 0, "HIRING CODERS" => 0
        }
        if config["websocket.enabled"]
          url = config["websocket.public_url"]
          host = config["mssp"].to_h["HOSTNAME"]
          url ||= "#{config['websocket.tls'] ? 'wss' : 'ws'}://#{host}:#{@server&.port('websocket')}#{config['websocket.path']}" if host
          vars["WEBSOCKET"] = url if url
          vars["WEBSOCKET_SUBPROTOCOLS"] = WebSocket::PREFERENCE.join(",")
        end
        (config["mssp"] || {}).each { |k, v| vars[k.to_s.upcase] = v }
        vars.compact
      end

      # -- MSDP ---------------------------------------------------------------

      def register_msdp_variable(name, owner: :core, &block)
        name = name.to_s.upcase
        raise ContentError, "invalid MSDP variable #{name}" unless name.match?(/\A[A-Z][A-Z0-9_]{0,47}\z/)
        raise ContentError, "MSDP variable #{name} needs a block" unless block

        existing = @msdp_variables[name]
        raise ContentError, "MSDP variable #{name} already defined by #{existing.owner}" if existing && existing.owner != owner

        @msdp_variables[name] = MsdpVariable.new(name, owner, block)
      end

      def unregister_msdp_owner(owner) = @msdp_variables.delete_if { |_, v| v.owner == owner }

      def msdp_variable_names = @msdp_variables.keys.sort

      def msdp_value(conn, name)
        var = @msdp_variables[name] or return nil
        session = @sessions[conn.id] or return nil
        var.block.call(session)
      rescue StandardError, ScriptError => e
        Log.exception(e, "MSDP variable #{name}")
        nil
      end

      def msdp_room(room)
        return {} unless room

        exits = room.visible_exits.to_h { |ex| [ex.direction, room_num(@world.room(ex.to)).to_s] }
        { "VNUM" => room_num(room).to_s, "ID" => room.id, "NAME" => ANSI.strip(room.name),
          "AREA" => room.area&.name.to_s, "EXITS" => exits }
      end

      def register_core_msdp
        reg = ->(n, &b) { register_msdp_variable(n, &b) }
        reg.("SERVER_ID") { |_s| config["server.name"] }
        reg.("SERVER_TIME") { |_s| Time.now.to_i.to_s }
        reg.("PLAYERS_ONLINE") { |_s| @world.players.count(&:online?).to_s }
        reg.("ACCOUNT_NAME") { |s| s.account&.name.to_s }
        reg.("CHARACTER_NAME") { |s| s.character&.name.to_s }
        reg.("ROOM") { |s| msdp_room(s.character&.room) }
        reg.("ROOM_VNUM") { |s| room_num(s.character&.room).to_s }
        reg.("ROOM_NAME") { |s| ANSI.strip(s.character&.room&.name.to_s) }
        reg.("AREA_NAME") { |s| s.character&.room&.area&.name.to_s }
        reg.("ROOM_EXITS") { |s| msdp_room(s.character&.room)["EXITS"] || {} }
        # The player's own statistics only (empty when the library is off).
        reg.("STATS") { |s| rpg.config("msdp", true) && s.character ? rpg.msdp_value(s) : {} }
      end

      # -- GMCP packages (1.0.28) ---------------------------------------------

      # The registry of the packages this server supports.
      attr_reader :gmcp_packages

      def register_gmcp_package(name, version: 1, owner: :core, enabled: true, requires: [], &available)
        gmcp_packages.register(name, version: version, owner: owner, enabled: enabled, requires: requires, &available)
      end

      # Staff watching connections' GMCP (the gmcp command).
      def gmcp_watch = (@gmcp_watch ||= GmcpWatch.new(self))

      def unregister_gmcp_owner(owner) = gmcp_packages.unregister_owner(owner)

      # The engine's own, then each system's (register_gmcp, beside the code
      # that sends them). Core itself is not listed: it is what carries the
      # list. Client.Media also counts when a pack that plays sounds
      # registers it.
      def register_core_gmcp
        %w[Char.Name Room.Info Comm.Channel Yami.Line].each { |n| register_gmcp_package(n) }
        register_gmcp_package("Char.Login", requires: "mudlet.gmcp_login")
        register_gmcp_package("Client.GUI", requires: "mudlet.gui_url")
        register_gmcp_package("Client.Map", requires: "mudlet.map_url")
        register_gmcp_package("Client.Media", requires: "mudlet.media_url")
        register_gmcp_package("External.Discord") { %w[discord_invite discord_application_id discord_status].any? { |k| config["mudlet.#{k}"] } }
        # (masks the web client's input line: only over the GMCP WebSocket)
        register_gmcp_package("Yami.Input") { |client| client.nil? || client.ws_mode == :gmcp }
        # (the web client's own messages; sent only after its Yami.UI.Hello)
        register_gmcp_package("Yami.UI") { |client| client.nil? || client.ws_mode == :gmcp }
        [rpg, combat, gear, vehicles, economy, appearance, companions, parties, notes, extraction, territories, properties,
         warfare, construction, achievements, mapping, environs].each(&:register_gmcp)
      end

      # EXPERIMENTAL: tells a client that has just agreed to GMCP what the
      # server supports, in the form clients use to tell the server. Sent
      # straight through its Protocols::Client, so that what the client
      # declares neither holds it back nor is touched by it.
      def advertise_gmcp(conn)
        return unless config["protocols.gmcp"] != false && config["protocols.gmcp_advertise_supports"] != false

        list = gmcp_packages.supported(conn.protocols)
        conn.protocols.gmcp_send("Core.Supports.Set", list) unless list.empty?
      end

      # -- callbacks from Protocols::Client -----------------------------------

      def protocol_ready(conn, name)
        session = @sessions[conn.id] or return
        advertise_gmcp(conn) if name == :gmcp # (before anything else over GMCP)
        send_login_default(session) if name == :gmcp && session.account.nil?
      end

      def gmcp_received(conn, package, data)
        session = @sessions[conn.id] or return
        case package.downcase
        when "char.login.credentials"
          if data.is_a?(Hash) && session.handler.is_a?(Session::Handlers::Login) && session.account.nil?
            name = (data["account"] || data["character"] || data["name"]).to_s.strip
            password = data["password"].to_s
            session.handler.gmcp_login(session, name, password) unless name.empty? || password.empty?
          end
        when "core.supports.set", "core.supports.add"
          send_login_default(session) if session.account.nil? && conn.protocols.gmcp_supports.key?("char.login")
        when "external.discord.hello"
          discord_info(session)
        end
        @events.publish(:gmcp, session: session, character: session.character, package: package, data: data)
      end

      # -- outbound messages --------------------------------------------------

      def send_login_default(session)
        return unless config["mudlet.gmcp_login"]

        session.gmcp("Char.Login.Default", { "type" => ["password-credentials"] })
      end

      def client_entered_game(session)
        char = session.character
        session.gmcp("Char.Name", { "name" => char.name, "fullname" => char.name })
        gmcp_room_info(session, char.room)
        list = @channels.all.select { |c| @channels.can_hear?(char, c) }
        session.gmcp("Comm.Channel.List", list.map { |c| { "name" => c.name, "caption" => c.name.capitalize, "command" => c.name } })
        if (url = config["mudlet.gui_url"])
          session.gmcp("Client.GUI", { "version" => config["mudlet.gui_version"].to_s, "url" => url })
        end
        session.gmcp("Client.Map", { "url" => config["mudlet.map_url"] }) if config["mudlet.map_url"]
        session.gmcp("Client.Media.Default", { "url" => config["mudlet.media_url"] }) if config["mudlet.media_url"]
        discord_info(session)
        discord_status(session)
        session.protocols&.msdp_update!
        webui.entered(session)
      end

      def gmcp_room_info(session, room)
        return unless session && room
        return unless Session.wants_gmcp?(session, "Room.Info") # (0.28.0: built only for a client that takes it)

        viewer = session.character
        exits = mapping.ways(viewer, room) # (the same ways as every map: 1.1.4)
        exits = exits.to_h { |ex| [Directions::ABBREV.key(ex.direction) || ex.direction, room_num(@world.room(ex.to))] }
        env = @world.env(room)
        terrain = @world.terrain_of(room)
        # Mudlet's generic mapper reads num/name/area/environment/exits;
        # coords, terrain and map space let mappers place rooms exactly.
        info = { "num" => room_num(room), "id" => room.id, "name" => ANSI.strip(room.name),
                 "area" => room.area&.name.to_s, "environment" => room["environment"]&.to_s || terrain.name,
                 "terrain" => env["terrain"], "symbol" => terrain.symbol, "exits" => exits,
                 "details" => room.flags.to_a.sort, "map" => room.area ? @world.room_space(room) : nil }
        # What a player cannot see (a room only entered in the dark) or may not
        # map (no_map) is not told either.
        dim = viewer && mapping.dim?(viewer, room)
        info.merge!("name" => Mapping::Knowledge::DARK_NAME, "environment" => "Darkness", "terrain" => nil, "symbol" => nil, "details" => nil) if dim
        coords = room.flag?("no_map") ? nil : mapping.place_of(room) || room["coords"]
        info["coords"] = coords if coords
        # (1.1.4) the layer (surface, underground, orbit...) and what the floor is called
        info["layer"] = mapping.layer_id(room) if room.area
        info["floor"] = mapping.space(@world.room_space(room)).floor_name(coords[2].to_i) if coords && room.area
        info["zone"] = @world.zone_chain(room.area).map(&:key) unless @world.zone_chain(room.area).empty?
        session.gmcp("Room.Info", info.compact)
      end

      def gmcp_channel_text(char, channel, talker, text)
        char&.session&.gmcp("Comm.Channel.Text", { "channel" => channel, "talker" => talker, "text" => ANSI.strip(text) })
      end

      def discord_info(session)
        invite = config["mudlet.discord_invite"]
        app = config["mudlet.discord_application_id"]
        return unless invite || app

        session.gmcp("External.Discord.Info", { "inviteurl" => invite, "applicationid" => app }.compact)
      end

      def discord_status(session, extra = {})
        return unless config["mudlet.discord_status"]

        status = { "game" => config["server.name"], "starttime" => (@boot_time || Time.now).to_i }
        status["details"] = "Playing as #{session.character.name}" if session.character
        session.gmcp("External.Discord.Status", status.merge(extra))
      end

      def install_protocol_hooks
        @events.subscribe(:actor_entered, owner: :protocols) do |e|
          actor = e[:actor]
          next unless actor.is_a?(Character) && actor.session

          gmcp_room_info(actor.session, e[:room])
          actor.session.protocols&.msdp_update!
        end
        webui.install
        @scheduler.every(1, name: "msdp updates") do
          @sessions.each_value { |s| s.protocols&.msdp_update! unless s.closed? }
        end
      end
    end
  end
end
