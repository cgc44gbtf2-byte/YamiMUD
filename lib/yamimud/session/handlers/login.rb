# frozen_string_literal: true

module YamiMUD
  class Session
    module Handlers
      # Account login and account creation.
      class Login
        def enter(session)
          @step = :name
          @attempts = 0
          session.send_line(session.engine.banner(session))
        end

        def prompt(_session)
          case @step
          when :name then "Account name: "
          when :password then "Password: "
          when :confirm_new then "Create a new account named '#{@name}'? (y/n): "
          when :new_password then "Choose a password: "
          when :new_password2 then "Repeat the password: "
          end
        end

        def handle(session, line)
          engine = session.engine
          accounts = engine.accounts
          if line.strip == "MSSP-REQUEST"
            return session.connection.write(Protocols::MSSP.text_reply(engine.mssp_variables))
          end

          case @step
          when :name
            name = line.strip
            return if name.empty?
            return session.close("Goodbye.") if name.casecmp?("quit")
            return policies(session, $1) if name =~ /\Apolicies(?:\s+(.+))?\z/i && !accounts.exists?("policies")

            unless session.secure? || engine.config["security.allow_plaintext_login"]
              tls = engine.server.port("tls")
              return session.close("This server only accepts logins over an encrypted connection#{tls ? " (TLS port #{tls})" : ''}.")
            end
            unless accounts.valid_name?(name)
              return session.send_line("The name '#{name}' is reserved. Choose another account name.") if Account.valid_name?(name)

              return session.send_line("Account names are 3-20 letters or digits and start with a letter.")
            end

            @name = name
            if accounts.exists?(name)
              @step = :password
              session.echo_off!
            elsif engine.config["security.allow_new_accounts"]
              @step = :confirm_new
            else
              session.send_line("New accounts are not being accepted right now.")
            end
          when :password
            session.echo_on!
            session.send_line
            engine.authenticate(session, @name, line) do |account, reason|
              next login_failed(session, reason) unless account
              next session.close("This account has been banned.") if account.banned

              login(session, account)
            end
          when :confirm_new
            if line.strip.downcase.start_with?("y")
              @step = :new_password
              session.send_line("Please read the policies of this game too: 'policies' shows them once you are in it.") if engine.presentation.policies.any?
              session.send_line("Passwords must be at least #{engine.config['security.min_password_length']} characters.")
              session.echo_off!
            else
              @step = :name
            end
          when :new_password
            session.send_line
            begin
              accounts.validate_password!(line, @name)
            rescue ValidationError => e
              return session.send_line(e.message)
            end
            @password = line
            @step = :new_password2
          when :new_password2
            session.echo_on!
            session.send_line
            if line != @password
              session.send_line("Passwords did not match.")
              @step = :new_password
              session.echo_off!
              return
            end
            password = @password
            @password = nil
            engine.create_account(session, @name, password) do |account, error|
              if error
                @step = :name
                next session.send_line(error)
              end
              session.send_line("{green}Account created.{x}#{account.role == 'owner' ? ' You are the server owner.' : ''}")
              login(session, account)
            end
          end
        end

        # GMCP Char.Login.Credentials (Mudlet auto-login). `name` may be an
        # account or a character; a character name logs straight into the game.
        def gmcp_login(session, name, password)
          engine = session.engine
          # (as at the "Account name:" prompt)
          return gmcp_failed(session, name, :insecure) unless session.secure? || engine.config["security.allow_plaintext_login"]

          char_name = nil
          account_name = name
          if !engine.accounts.exists?(name) && engine.players.exists?(name)
            char_name = name.capitalize
            account_name = engine.players.load(name)&.account_name
          end
          return gmcp_failed(session, name, :invalid) unless account_name

          engine.authenticate(session, account_name, password) do |account, reason|
            next gmcp_failed(session, name, reason) unless account
            next gmcp_failed(session, name, :banned) if account.banned

            session.echo_on!
            session.gmcp("Char.Login.Result", { "success" => true })
            login(session, account)
            engine.enter_game(session, char_name) if char_name && account.owns_character?(char_name)
          end
        end

        # A web client that lost its connection comes back with its one-time
        # key (WebUI::System#resume has checked it).
        def resume_login(session, account, char_name)
          session.echo_on!
          login(session, account)
          session.engine.enter_game(session, char_name) if account.owns_character?(char_name)
        end

        private

        # Before there is an account: what one agrees to live with. In whole
        # sections, because there are no pages yet.
        def policies(session, asked)
          p = session.engine.presentation
          asked = nil if asked.to_s.strip.casecmp?("all")
          session.send_line("#{p.policies.text(p.format_for(session), asked)}\n")
        end

        def login_failed(session, reason)
          @attempts += 1
          engine = session.engine
          Log.warn("failed login for #{@name} from #{session.host} (#{@attempts}, #{reason})")
          if reason == :blocked
            return session.close("Too many failed login attempts. Please wait before trying again.")
          end
          return session.close("Too many failed attempts.") if @attempts >= engine.config["security.max_login_attempts"]

          session.send_line("Incorrect password.")
          session.echo_off!
        end

        def gmcp_failed(session, name, reason)
          @attempts += 1
          Log.warn("failed GMCP login for #{name} from #{session.host} (#{@attempts}, #{reason})")
          message = { banned: "Account banned", blocked: "Too many attempts; try later",
                      insecure: "This server only accepts logins over an encrypted connection" }[reason] || "Invalid credentials"
          session.gmcp("Char.Login.Result", { "success" => false, "message" => message })
          session.close("Too many failed attempts.") if @attempts >= session.engine.config["security.max_login_attempts"] || reason == :blocked
        end

        def login(session, account)
          account.last_login = Time.now.utc.iso8601
          account.last_host = session.host
          engine = session.engine
          engine.store.transaction_async(label: "login #{account.name}") { |tx| engine.accounts.save(account, tx) }
          session.account = account
          Log.info("login: #{account.name} from #{session.host}")
          engine.metrics.increment("logins")
          engine.events.publish(:account_login, account: account, session: session)
          session.replace_handler(CharacterMenu.new)
        end
      end
    end
  end
end
