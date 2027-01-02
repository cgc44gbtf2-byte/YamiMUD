# frozen_string_literal: true

module YamiMUD
  class Engine
    # Connections becoming sessions, characters entering and leaving the
    # game, name reservation, link-dead handling and announcements.
    module SessionManagement
      # What a connection reads first. The logo in text where the game goes by
      # the engine's name (server.banner_art: false leaves it out); not for the
      # browser, whose sign-in page has it already.
      def banner(session = nil)
        file = config.path_for("server.banner_file")
        return banner_fill(File.read(file)) if file && File.file?(file)

        name = config["server.name"].to_s
        ask = "Enter your account name, or a new name to create an account.\n"
        ask += "Type 'policies' to read the policies and terms of service first.\n" if presentation.policies.any?
        about = "{dim}Version #{VERSION}  -  #{online_words}{x}"
        browser = session&.connection.respond_to?(:websocket?) && session.connection.websocket?
        unless browser || config["server.banner_art"] == false || Presentation::Brand.logo(name).nil?
          return "\n#{Presentation::Brand.picture(name, config['webclient.tagline'] && "{white}#{ANSI.escape(config['webclient.tagline'].to_s)}{x}", about)}\n\n#{ask}"
        end
        "\n{bwhite}#{Presentation::Brand.name(name)}{x}  {dim}powered by YamiMUD #{VERSION}{x}\n#{ask}"
      end

      # A banner file may say %{name}, %{version}, %{online} (how many players
      # are in the game) and %{logo} (the engine's, in text).
      def banner_fill(text)
        text.gsub("%{logo}") { Presentation::Brand.picture("YamiMUD") }
            .gsub("%{name}", config["server.name"].to_s).gsub("%{version}", VERSION).gsub("%{online}", online_words)
      end

      def online_words
        n = @world.players.size
        n.zero? ? "No one is online yet" : "#{n} player#{'s' unless n == 1} online"
      end

      def motd
        file = config.path_for("server.motd_file")
        file && File.file?(file) ? File.read(file) : nil
      end

      def announce(message)
        @world.players.each { |c| c.tagged({ "c" => "system" }) { c.send_text("{bwhite}[Announcement]{x} #{message}") } }
      end

      def sessions_for_account(account) = @sessions.values.select { |s| s.account.equal?(account) }

      def reserve_name(name)
        key = name.downcase
        return false if @pending_names.include?(key)

        @pending_names << key
        true
      end

      def release_name(name) = @pending_names.delete(name.to_s.downcase)

      # Writes the new character and the account in one transaction, then
      # yields true/false. The account is only changed in memory once the
      # write succeeded.
      def create_character(session, char, &callback)
        account = session.account
        # Hooks run first so the props they set are part of the first save.
        @events.publish(:character_created, character: char, session: session, account: account)
        tx = Store::Transaction.new(@store)
        @players.write(char, tx, seq: @world.snapshot_seq)
        tx.write_json(@accounts.path(account.name), account.to_h.merge("characters" => account.characters + [char.name]))
        session.busy = true
        @store.submit(tx.ops, label: "create #{char.name}") do |error|
          finish_create(session, account, char, error, callback)
        end
      end

      def enter_game(session, name)
        unless session.account.owns_character?(name)
          session.send_line("That is not one of your characters.")
          return
        end
        arrived = nil
        char = @world.character(name)
        if char&.leaving
          session.send_line("That character is being saved right now; please try again in a moment.")
          return
        end
        if char.nil? && offline.locked?(name)
          session.send_line("That character is being updated by staff right now; please try again in a moment.")
          return
        end
        if char
          old = char.session
          if old && !old.equal?(session)
            old.character = nil
            old.close("{yellow}This character has been taken over by another connection.{x}")
          end
          @scheduler.cancel(char.linkdead_task)
          char.linkdead_task = nil
          attach(session, char)
          char.room&.broadcast("#{char.pn} has reconnected.", except: char)
          Log.info("#{char.name} reconnected from #{session.host}")
          @events.publish(:character_reconnect, character: char, session: session)
        else
          char = @players.load(name)
          unless char
            session.send_line("{red}That character's save file is missing or unreadable.{x}")
            Log.error("character file missing for #{name} (account #{session.account.name})")
            return
          end
          room = @world.room(char.room_id) || @world.room(config["game.start_room"])
          @world.place_character(char, room)
          attach(session, char)
          room.broadcast("#{char.pn} has entered the world.", except: char)
          Log.info("#{char.name} entered the game from #{session.host}")
          @events.publish(:character_login, character: char, session: session)
          arrived = room
        end
        char.last_login = Time.now.utc.iso8601
        skip = session.take_motd_skip
        session.send_line(motd) if !skip && motd
        session.replace_handler(Session::Handlers::Playing.new)
        # GMCP Char.Techniques and Char.Autotech for clients that take them
        YamiMUD.best_effort("techniques protocol") { autotech.send_techniques(char) && nil; autotech.send_protocol(char, force: true) } if combat.enabled?
        @events.publish(:actor_entered, actor: char, room: arrived, from: nil, direction: nil) if arrived
      rescue StorageError => e
        incident = Log.exception(e, "entering game as #{name}")
        session.send_line("{red}Your character could not be loaded (incident #{incident}).{x}")
      end

      def on_connect(conn)
        session = Session.new(self, conn)
        @sessions[conn.id] = session
        if @maintenance_reason
          session.send_line("The server is going down for maintenance (an update with a data migration). Please come back in a few minutes.")
          conn.drain!(1) if conn.respond_to?(:drain!)
          conn.close("maintenance")
          return
        end
        @server.activity.input!(conn) if conn.lines_pending? # lines that arrived first
        conn.protocols = Protocols::Client.new(conn, self, enabled: enabled_protocols,
                                                           strict_supports: config["protocols.gmcp_strict_supports"])
        gmcp_watch.connected(session)
        conn.protocols.start!
        session.push_handler(Session::Handlers::Login.new)
      end

      def on_disconnect(conn)
        session = @sessions.delete(conn.id)
        return unless session

        gmcp_watch.disconnected(session)
        webui.disconnected(session)
        session.handler&.leave(session) if session.handler.respond_to?(:leave)
        char = session.character
        return unless char && char.session.equal?(session)

        char.session = nil
        session.character = nil
        if config["network.linkdead_timeout"].to_f <= 0
          remove_character(char, "has left the game.")
          return
        end
        save_character(char)
        char.room&.broadcast("#{char.pn} has lost their link.", except: char)
        @events.publish(:character_linkdead, character: char)
        Log.info("#{char.name} went link-dead")
        schedule_linkdead(char)
      end

      def schedule_linkdead(char)
        timeout = [config["network.linkdead_timeout"].to_f, 0.1].max
        char.linkdead_task = @scheduler.after(timeout, name: "linkdead #{char.name}") do
          next unless char.world && char.session.nil?

          # A link-dead fighter stays until the fight is over (disconnecting
          # is no way out of combat).
          if @combat&.keep_linkdead?(char)
            schedule_linkdead(char)
          else
            remove_character(char, "fades from the world.")
          end
        end
      end

      private

      def attach(session, char)
        char.session = session
        session.character = char
        webui.entering(session, char)
      end

      def finish_create(session, account, char, error, callback)
        session.busy = false
        if error
          Log.error("creating #{char.name} failed: #{error.message}")
          return callback.call(false)
        end
        account.characters << char.name unless account.owns_character?(char.name)
        Log.info("character created: #{char.name} (account #{account.name})")
        callback.call(true)
      end
    end
  end
end
