# frozen_string_literal: true

module YamiMUD
  module Economy
    # Banks, accounts and currency exchange (mixed into Economy::System).
    #
    # A bank is found where it stands (its rooms, or an NPC made from one of
    # its keeper prototypes), or anywhere when it allows remote banking.
    # Accounts: personal (one per bank and owner, "b:<bank>:<owner id>"),
    # joint and business ("b:<bank>:<kind>-<id>"), with authorised users and
    # their permissions (view deposit withdraw manage).
    #
    # Interest and maintenance fees accrue when an account is touched, never
    # by scanning accounts: interest is exact (Rational, the fraction of the
    # smallest unit carried over), issued as new money (source "interest",
    # subject to issue limits); fees go to the bank's own account.
    module Banking
      YEAR = 365 * 86_400
      PERMS = %w[view deposit withdraw manage].freeze

      def bank_capital(bank) = "bk:#{bank.id}"

      # Banks are defined (packs, the Studio) or run by players: a business
      # of the kind "bank" is a bank at its premises ("pb-<business id>"),
      # open while someone minds it. See Businesses for what differs.
      def bank_def(id)
        return nil if id.nil?

        @defs.bank(id) || (id.to_s.start_with?("pb-") && (b = businesses.get(id.to_s.delete_prefix("pb-"))) && businesses.bank_def(b)) || nil
      end

      def all_banks = @defs.all(:bank).values + businesses.all.select { |b| b["kind"] == "bank" }.map { |b| businesses.bank_def(b) }

      def find_bank(name)
        @defs.find(:bank, name) || begin
          b = businesses.find(name)
          b && b["kind"] == "bank" ? businesses.bank_def(b) : nil
        end
      end

      # Where a bank's fees go, and its interest comes from: a defined
      # bank's reserves, or a player bank's own account.
      def bank_income(bank)
        return "bz:#{bank['player']}" if bank["player"]

        @ledger.open(bank_capital(bank), kind: "system", name: "#{bank.name} reserves")
        bank_capital(bank)
      end

      # Banks the actor can use where it stands.
      def banks_here(actor)
        room = actor.room or return []
        list = @defs.banks_in(room.id).dup
        @defs.all(:bank).each_value do |b|
          next if list.include?(b) || Array(b["keepers"]).empty?

          list << b if room.actors.any? { |a| a.is_a?(Mobile) && Array(b["keepers"]).include?(a.proto_id) }
        end
        if (pb = businesses.at(room)) && pb["kind"] == "bank" && businesses.storefront_in(room)
          list << businesses.bank_def(pb)
        end
        list
      end

      def remote_bank?(bank) = bank["remote"] || policy("remote_banking")

      # The bank to use: named, the one here, or (remote) the only one the
      # actor has an account with.
      def pick_bank(actor, name = nil)
        if name
          b = find_bank(name) or raise ValidationError, "There is no bank called #{name}."
          raise ValidationError, "You need to be at #{b.name} for that." unless banks_here(actor).include?(b) || remote_bank?(b)

          return b
        end
        here = banks_here(actor)
        return here.first if here.size == 1
        raise ValidationError, "Several banks are here: #{here.map(&:name).join(', ')}. Say which." if here.size > 1

        mine = accounts_of(actor).filter_map { |a| a["bank"] && bank_def(a["bank"]) }.uniq.select { |b| remote_bank?(b) }
        return mine.first if mine.size == 1

        raise ValidationError, "There is no bank here."
      end

      def personal_id(actor, bank) = "b:#{bank.id}:#{actor.id}"

      def accounts_of(actor)
        own = @ledger.owned_by(actor.id).reject { |a| a["kind"] == "wallet" }
        shared = @ledger.accounts.each_value.select { |a| a["users"]&.key?(actor.id) && a["owner"] != actor.id }
        own + shared
      end

      # Bank accounts (personal, joint, business at a bank) are the only ones
      # a player acts on. Escrow (bids, orders, fees, deposits, pledges,
      # collections), purses, tills and treasuries are moved only by what
      # holds them: their owners may look, never withdraw, transfer, share or close.
      BANK_ACCOUNT_KINDS = %w[personal joint business].freeze

      def bank_account?(account) = account && account["bank"] && BANK_ACCOUNT_KINDS.include?(account["kind"])

      def can?(actor, account, perm)
        return false if perm.to_s != "view" && !bank_account?(account)
        return true if account["owner"] == actor.id
        return true if staff?(actor) && perm == "view"

        Array(account.dig("users", actor.id)).include?(perm) || Array(account.dig("users", actor.id)).include?("manage")
      end

      def staff?(actor) = actor.respond_to?(:account_name) && @engine.accounts.find(actor.account_name)&.allowed?("admin")

      def open_account(actor, bank, kind: "personal", name: nil)
        kinds = Array(bank["kinds"]).empty? ? %w[personal joint] : Array(bank["kinds"])
        raise ValidationError, "#{bank.name} doesn't offer #{kind} accounts." unless kinds.include?(kind)

        if (why = unmet_requirement(actor, bank["requires"]))
          raise ValidationError, "#{bank.name} won't open an account for you: #{why}."
        end
        mine = @ledger.owned_by(actor.id).count { |a| a["bank"] == bank.id }
        raise ValidationError, "You have as many accounts at #{bank.name} as it allows." if mine >= (bank["max_accounts"] || 5).to_i
        raise ValidationError, "You have as many accounts as you may." if @ledger.owned_by(actor.id).size > policy("accounts_per_owner").to_i

        id = kind == "personal" ? personal_id(actor, bank) : "b:#{bank.id}:#{kind}-#{YamiMUD::ID.generate('a').delete_prefix('a-')}"
        raise ValidationError, "You already have a personal account at #{bank.name}." if @ledger.exist?(id)

        a = @ledger.open(id, kind: kind, owner: actor.id, bank: bank.id,
                             name: name || "#{bank.name} #{kind} account (#{actor.name})")
        a["accrued"] = wall_now.round
        @ledger.dirty(id)
        events.publish(:economy_account_opened, actor: actor, account: id, bank: bank.id)
        a
      end

      def account_for(actor, bank, id = nil)
        id = nil if id.to_s.strip.empty?
        if id
          a = @ledger.account(id) || accounts_of(actor).find { |x| x["id"].end_with?(id.to_s) || x["name"].to_s.downcase.include?(id.to_s.downcase) }
          raise ValidationError, "You have no such account." unless a && (can?(actor, a, "view") || a["owner"] == actor.id)

          return a
        end
        raise ValidationError, "Which account?" unless bank

        @ledger.account(personal_id(actor, bank)) or raise ValidationError, "You have no account at #{bank.name} ('bank open')."
      end

      # -- interest and fees (lazy) --------------------------------------------------------------

      def accrue(account)
        bank = account["bank"] && bank_def(account["bank"]) or return
        now = wall_now.round
        last = (account["accrued"] || account["opened"] || now).to_i
        dt = now - last
        return if dt <= 0

        rate = bank["interest"] ? Economy.rational(bank["interest"], "interest") : Rational(0)
        rate = Economy.rational(formula(:interest, rate, account, bank).to_s, "interest") unless rate.zero? && @defs.hooks.dig(:formulas, :interest).to_a.empty?
        changed = false
        earned = {}
        if rate.positive?
          frac = account["frac"] || {}
          account["bal"].each do |cur, bal|
            next unless bal.positive?

            r = Rational(frac[cur] || "0") + (Rational(bal) * rate * dt / (100 * YEAR))
            whole = r.floor
            frac[cur] = (r - whole).to_s
            next unless whole.positive?

            if bank["player"]
              earned[cur] = whole
            else
              issue(to: account["id"], cur: cur, amount: whole, source: "interest", meta: { "bank" => bank.id })
            end
          end
          account["frac"] = frac.reject { |_, v| v == "0/1" }
          account.delete("frac") if account["frac"].empty?
          changed = true
        end
        # a player bank: interest earned now, and what it still owes, from its own account
        if bank["player"]
          due = earned.dup
          (account["owed"] || {}).each_key { |cur| due[cur] ||= 0 }
          due.each { |cur, n| pay_player_interest(bank, account, cur, n) }
          changed ||= !due.empty?
        end
        fee = bank["fee"] || {}
        if fee["amount"].to_i.positive?
          every = (fee["every"] || 30 * 86_400).to_i
          since = (account["fee_at"] || account["opened"] || now).to_i
          periods = (now - since) / every
          if periods.positive?
            cur = fee["currency"] || default_currency
            due = periods * fee["amount"].to_i
            n = [due, @ledger.available(account["id"], cur)].min
            if n.positive?
              @ledger.transact(legs: [[account["id"], cur, -n], [bank_income(bank), cur, n]], type: "bank_fee", by: "bank:#{bank.id}",
                               meta: { "periods" => periods })
            end
            account["fee_at"] = since + (periods * every)
            changed = true
          end
        end
        account["accrued"] = now
        @ledger.dirty(account["id"]) if changed || dt.positive?
      end

      # -- operations -----------------------------------------------------------------------------

      def deposit(actor, account, cur, amount)
        c = currency(cur)
        bank = bank_def(account["bank"]) or raise ValidationError, "That account isn't at a bank."
        raise ValidationError, "You may not deposit into that account." unless can?(actor, account, "deposit")

        check_bank_currency!(bank, c)
        accrue(account)
        pct = bank["deposit_fee"] ? Economy.rational(bank["deposit_fee"], "deposit_fee") : 0
        fee = Economy.percent_of(amount, pct)
        atomic do
          pay(from: actor, to: account["id"], cur: c.id, amount: amount, type: "deposit", by: actor, fee: false,
              meta: { "bank" => bank.id })
          if fee.positive?
            @ledger.transact(legs: [[account["id"], c.id, -fee], [bank_income(bank), c.id, fee]], type: "bank_fee",
                             by: "bank:#{bank.id}", meta: { "deposit_fee" => true })
          end
        end
        amount - fee
      end

      def withdraw(actor, account, cur, amount)
        c = currency(cur)
        bank = bank_def(account["bank"]) or raise ValidationError, "That account isn't at a bank."
        raise ValidationError, "You may not withdraw from that account." unless can?(actor, account, "withdraw")

        check_bank_currency!(bank, c)
        accrue(account)
        limit = bank.dig("withdraw_limit", c.id)
        day = (wall_now / 86_400).floor
        w = account["withdrawn"] || {}
        w = { "day" => day } unless w["day"] == day
        if limit && w[c.id].to_i + amount > limit
          raise ValidationError, "#{bank.name} lets you withdraw #{c.format(limit)} a day; #{c.format([limit - w[c.id].to_i, 0].max)} remains today."
        end
        pay(from: account["id"], to: actor, cur: c.id, amount: amount, type: "withdrawal", by: actor, fee: false,
            meta: { "bank" => bank.id })
        w[c.id] = w[c.id].to_i + amount
        account["withdrawn"] = w
        @ledger.dirty(account["id"])
        amount
      end

      # From an account the actor may withdraw from, to another account or
      # a player (online or not: their personal account at the same bank,
      # else their purse).
      def bank_transfer(actor, account, target, cur, amount)
        c = currency(cur)
        raise ValidationError, "You may not move money out of that account." unless can?(actor, account, "withdraw")
        raise ValidationError, "Transfers between players are not allowed here." unless policy("player_transfers") != false && c.transfer["players"] != false

        accrue(account)
        dest, label = transfer_target(account, target)
        tx = pay(from: account["id"], to: dest, cur: c.id, amount: amount, type: "transfer", by: actor,
                 meta: { "bank" => account["bank"] })
        @ledger.notify(dest, "#{actor.name} sent you #{c.format(amount)}.") unless dest == account["id"]
        [tx, label]
      end

      def transfer_target(account, target)
        if target.is_a?(String) && @ledger.exist?(target)
          a = @ledger.account(target)
          # (into a bank account only: escrow, tills, treasuries and the system
          # accounts hold what their purpose says, and nothing more)
          raise ValidationError, "You can transfer to a bank account or a player, not to #{a['name'] || target}." unless bank_account?(a)

          return [target, a["name"] || target]
        end
        char = target.is_a?(Character) ? target : find_character(target.to_s)
        raise ValidationError, "There is no account or player called #{target}." unless char

        bank = account["bank"]
        id = bank ? "b:#{bank}:#{char.id}" : nil
        return [id, "#{char.name}'s account"] if id && @ledger.exist?(id)

        [wallet_id(char).tap { |w| @ledger.open(w, kind: "wallet", owner: char.id, name: char.name) }, char.name]
      end

      # An online character, or an offline one from its saved file (offline
      # transfers): a detached Character carrying only its id and name.
      def find_character(name)
        c = world.character(name)
        return c if c
        raise ValidationError, "Transfers to players who are away are not allowed here." if policy("offline_transfers") == false

        doc = @engine.players.load(name) rescue nil # rubocop:disable Style/RescueModifier
        doc
      end

      # Exchanges `amount` of one currency for another at the bank's or the
      # region's rate, less the spread. Returns the amount received.
      def exchange(actor, from_cur, amount, to_cur, bank: nil)
        a = currency(from_cur)
        b = currency(to_cur)
        raise ValidationError, "Those are the same currency." if a.id == b.id
        raise ValidationError, "#{bank.name} doesn't exchange money." if bank && !bank["exchange"]

        region = @defs.region_of(actor.room)
        rate = @defs.rate(a.id, b.id, region: region)
        raise ValidationError, "#{a.plural.capitalize} can't be exchanged for #{b.plural} here." unless rate.positive?

        spread = Economy.rational((bank && bank["spread"]) || policy("exchange")["spread"] || "0", "spread", max: 100)
        out = (Rational(amount) * rate * (100 - spread) / 100).floor
        out = formula(:exchange, out, a.id, b.id, amount, actor).to_i
        raise ValidationError, "#{a.format(amount)} is worth less than one #{b.name}." if out < 1
        raise ValidationError, "That's too much to exchange at once." if out > MAX_AMOUNT

        taxes = taxes_for("exchange", cur: b.id, amount: out, room: actor.room, actor: actor)
        gross = out
        out -= taxes.sum(&:amount)
        raise ValidationError, "After taxes, #{a.format(amount)} buys nothing." if out < 1

        flush_coins
        atomic do
          taxed = taxes.select(&:to)
          legs = debit_legs(actor, a, amount) + [[Ledger::SINK, a.id, amount]] +
                 [[Ledger::ISSUER, b.id, -(out + taxed.sum(&:amount))], [holder_id_for_credit(actor, b), b.id, out]]
          taxed.each { |t| legs << [treasury!(t.to), b.id, t.amount] }
          credit_coins(actor, b, out) if coins_to?(actor, b)
          @ledger.transact(legs: legs, type: "exchange", by: by_ref(actor),
                           meta: { "rate" => rate.to_s, "spread" => spread.to_s, "bank" => bank&.id, "region" => region&.id,
                                   "gross" => gross, "withheld" => taxes.empty? ? nil : taxes.map(&:to_h) }.compact)
        end
        out
      end

      private

      # A player bank pays interest from its own account, never new money:
      # what it can't pay now is owed to the account and paid first next time.
      def pay_player_interest(bank, account, cur, whole)
        src = bank_income(bank)
        owed = (account["owed"] ||= {})
        due = whole + owed[cur].to_i
        n = [due, @ledger.exist?(src) ? @ledger.available(src, cur) : 0].min
        @ledger.transact(legs: [[src, cur, -n], [account["id"], cur, n]], type: "interest", by: "bank:#{bank.id}", meta: { "bank" => bank.id }) if n.positive?
        due - n > 0 ? owed[cur] = due - n : owed.delete(cur)
        account.delete("owed") if owed.empty?
      end

      def check_bank_currency!(bank, c)
        list = Array(bank["currencies"])
        return if list.empty? || list.include?(c.id)

        raise ValidationError, "#{bank.name} deals in #{list.map { |x| currency(x).plural }.join(', ')}, not #{c.plural}."
      end

      # nil if every requirement is met, else the first unmet one.
      def unmet_requirement(actor, list)
        Array(list).each do |r|
          m = Vehicles::REQUIREMENT.match(r.to_s) or next
          hook = @defs.hooks.dig(:requirements, m[:kind])
          if hook
            ok = YamiMUD.best_effort("economy requirement #{m[:kind]}") { hook.call(actor, m[:value], m[:op], m[:num]&.to_f, @engine.api) }
            return (ok.is_a?(String) ? ok : r) unless ok == true
          elsif (why = @engine.vehicles.unmet(actor, nil, [r]))
            return why
          end
        end
        nil
      end
      public :unmet_requirement # (merchants, taxes and trades ask it too)
    end
  end
end
