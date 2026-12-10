# frozen_string_literal: true

module YamiMUD
  module Economy
    # Player-owned businesses (engine.economy.businesses). No class or
    # profession is needed: anyone may found one at suitable premises.
    #
    # A business has a name and a kind (store, smithy, tavern, dealership,
    # garage, factory, warehouse, transport, bank, auction house...: labels
    # the game lists in economy_policy business: kinds), premises (a room),
    # owners with shares, members with roles, its own ledger account
    # ("bz:<id>"), its own stock (a stockroom, as a shop's), prices, wages
    # and a history. It trades through a storefront at its premises: the
    # usual 'list' and 'buy', open while a member who may sell or a hired
    # NPC is there. An auction house may run a marketplace there too.
    #
    # Roles and permissions: view stock price sell deposit withdraw hire
    # pay manage. Defaults: owner (everything), manager, clerk, employee;
    # 'business role' changes them.
    #
    # Money: revenue (sales) and expenses (wages, upkeep, taxes, purchases)
    # all pass through the account, so 'business statement' is computed
    # from the ledger. Payroll pays each wage once per payroll period
    # (employment taxes withheld); upkeep and "business" taxes on the
    # period's revenue are charged at the same time. A business that can't
    # pay is told, and pays nothing it can't afford.
    #
    # Closing ('business close', an owner of at least close_share percent,
    # or by itself after close_unpaid periods without paying its upkeep or
    # taxes): running production stops, its auctions and orders are
    # cancelled, the money is shared out by ownership, and its stock and
    # warehouse goods wait for the closing owner (the largest owner, when it
    # closes by itself) to collect at the premises and warehouses.
    #
    # Selling: 'trade offer business' face to face, or a standing offer
    # ('business sell <price> [to <player>]') that a buyer takes at the
    # premises with 'business buy', the seller there or not. Either way
    # the buyer gets everything: account, stock, staff, facilities.
    #
    # Banks run by players: a business of the kind "bank" is a bank at its
    # premises, open while someone minds it, with the usual 'bank open',
    # 'deposit', 'withdraw' and 'bank transfer' (accounts "b:pb-<id>:...").
    # Its owners set its terms ('business bank'): interest a year, a
    # maintenance fee, a deposit fee, a daily withdrawal limit, currencies.
    #   - Deposits stay the depositors' money, in their own accounts: the
    #     owners can't spend them, and a bank that closes pays them out.
    #   - Fees go to the business's account; interest is paid from it, never
    #     created (what it can't pay is owed, and paid first next time).
    #   - It lends its own money, and only against collateral ('business
    #     lend <player> <amount> interest <pct> days <n> [secured <value>]'):
    #     the borrower pledges goods or money and takes the loan at the bank
    #     ('bank borrow <loan> pledging ...'), repays there ('bank repay').
    #     Repaid, the pledge goes back; due unpaid, the bank keeps it (see
    #     "secured loans" below), on the borrower's record for every lender.
    #
    # Hooks for later milestones (housing, property, organisations):
    #   businesses.register_premises_check { |actor, room| nil | "reason" }
    #   a business's "org" field (an organisation id, unused by the engine)
    class Businesses
      FILE = "economy/businesses.json"
      DEFAULT_ROLES = {
        "owner" => BUSINESS_PERMS,
        "manager" => %w[view stock price sell deposit withdraw hire pay],
        "clerk" => %w[view stock sell deposit],
        "employee" => %w[view sell]
      }.freeze

      # What Commerce sees: a shop made from a business.
      class Storefront
        attr_reader :business

        def initialize(system, business)
          @s = system
          @business = business
        end

        def key = "biz:#{@business['id']}"
        def name = @business["name"]
        def data = to_h
        def [](k) = to_h[k.to_s]

        def to_h
          b = @business
          { "name" => b["name"], "room" => b["room"], "currency" => b["currency"], "instances" => true, "kind" => "business",
            "business" => b["id"], "account" => "bz:#{b['id']}", "prices" => b["prices"] || {}, "buys" => [],
            "markup" => 1, "consignment" => nil }
        end
      end

      attr_reader :all_h

      def initialize(system)
        @s = system
        @all_h = {}
        @seq = 0
        @loaded = false
        @invites = {}
      end

      def world = @s.world
      def ledger = @s.ledger
      def settings = @s.policy("business") || DEFAULT_POLICY["business"]
      def now = @s.wall_now

      def load!
        return if @loaded

        doc = world.pending_document(FILE)
        doc = nil if doc == :deleted
        doc ||= @s.engine.store.read_json(FILE) || {}
        @all_h = (doc["businesses"] || {}).select { |_, v| v.is_a?(Hash) }
        @credit = (doc["credit"] || {}).select { |_, v| v.is_a?(Hash) }
        @seq = doc["seq"].to_i
        @loaded = true
        migrate_loans!(doc["format"].to_i)
      end

      FORMAT = 2

      def save! = world.queue_write(FILE, -> { { "format" => FORMAT, "seq" => @seq, "businesses" => @all_h, "credit" => @credit } })

      # Loans saved before 0.21.5 (format 1) are brought up to date, once:
      #   - unsecured loans (0.21.0): an offer gets the collateral the policy
      #     asks today; an active loan stays unsecured ("legacy"): nothing to
      #     pledge or watch, and if it falls due unpaid it is a default, as
      #     it was when it was made (not a foreclosure);
      #   - pledged goods saved without their value (0.21.1-0.21.2): valued
      #     now, where the bank is (they were counted as nothing, which made
      #     margin calls of loans that were fully secured);
      #   - every loan gets its collateral basis ("loan").
      def migrate_loans!(format)
        return if format >= FORMAT

        changed = 0
        all.each do |b|
          (b["loans"] || {}).each_value do |l|
            room = world.room(b["room"])
            l["basis"] ||= "loan"
            if l["state"] == "offered" && !l.key?("secured")
              l["secured"] = (Rational(l["principal"].to_i) * collateral_ratio / 100).ceil
            elsif %w[active defaulted].include?(l["state"]) && !l["pledge"]
              l["secured"] ||= 0
              l["legacy"] = "unsecured"
              l["pledge"] = { "items" => [], "money" => 0, "worth" => 0 }
            end
            Array(l.dig("pledge", "items")).each do |e|
              next if e.size >= 4

              i = world.find(e[0])
              e[3] = i && room ? appraise(i, l["cur"], room) : 0
            end
            changed += 1
          end
        end
        Log.info("economy: brought #{changed} loan(s) up to date (businesses format #{format} -> #{FORMAT})") if changed.positive?
        save!
      end

      # Loan defaults per borrower (character id): {"defaults" => n, "last" => time}.
      def credit = (@credit ||= {})

      def start
        load!
        @s.engine.scheduler.every(300, owner: :economy, name: "business payroll") { YamiMUD.best_effort("business: payroll") { payroll! } }
      end

      def all = @all_h.values
      def get(id) = @all_h[id.to_s]
      def account(b) = "bz:#{b['id']}"
      def premises_checks = (@premises_checks ||= [])
      def register_premises_check(&blk) = premises_checks << blk

      def find(word)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        get(w) || all.find { |b| b["name"].downcase == w } || all.find { |b| b["name"].downcase.start_with?(w) }
      end

      def of(char) = all.select { |b| b["owners"].key?(char.id) || b["members"].key?(char.id) }
      def at(room) = all.find { |b| b["room"] == room&.id }

      def role(b, char)
        return "owner" if b["owners"].key?(char.id)

        b["members"][char.id]
      end

      def perms(b, char)
        r = role(b, char) or return []
        (b["roles"] || DEFAULT_ROLES)[r] || DEFAULT_ROLES[r] || []
      end

      def can?(b, char, perm) = perms(b, char).include?(perm.to_s) || perms(b, char).include?("manage")

      def can!(b, char, perm)
        raise ValidationError, "You may not #{perm} for #{b['name']}." unless can?(b, char, perm)
      end

      # -- founding ---------------------------------------------------------------------------------------

      def premises_problem(actor, room)
        return "You can't found a business here." unless room
        return "#{at(room)['name']} already trades here." if at(room)

        premises_checks.each do |blk|
          why = YamiMUD.best_effort("business premises check") { blk.call(actor, room) }
          return why if why.is_a?(String)
        end
        return nil if settings["premises"] == "any"
        return "Businesses can only be founded on premises (a room marked as such)." unless room.flag?("premises")

        nil
      end

      def create(actor, name, kind: "store")
        name = name.to_s.strip.gsub(/\s+/, " ")
        raise ValidationError, "Name it (2-40 letters)." unless name.match?(/\A[[:alnum:]][[:alnum:] '&.-]{1,39}\z/)
        raise ValidationError, "#{name} already exists." if all.any? { |b| b["name"].casecmp?(name) }

        kinds = Array(settings["kinds"])
        raise ValidationError, "Kinds of business: #{kinds.join(', ')}." unless kinds.include?(kind.to_s)
        raise ValidationError, "You own enough businesses." if all.count { |b| b["owners"].key?(actor.id) } >= settings["max_per_player"].to_i
        if (why = premises_problem(actor, actor.room))
          raise ValidationError, why
        end

        id = "b#{(@seq += 1).to_s(36)}#{now.to_i.to_s(36)[-3..]}"
        cur = @s.default_currency(actor.room)
        b = { "id" => id, "name" => name, "kind" => kind.to_s, "room" => actor.room.id, "currency" => cur,
              "owners" => { actor.id => 100 }, "names" => { actor.id => actor.name }, "members" => {}, "roles" => nil,
              "prices" => {}, "wages" => {}, "npcs" => [], "created" => now.round, "founder" => actor.name,
              "paid_at" => now.round, "revenue" => 0, "org" => nil }.compact
        @s.atomic do
          cost = settings["create_cost"].to_i
          ccur = settings["create_currency"] || cur
          if cost.positive?
            to = settings["treasury"] && @s.treasury!(@s.treasury_id(settings["treasury"]))
            @s.charge(actor, ccur, cost, to: to, sink: "business_registration", meta: { "business" => id })
          end
          ledger.open(account(b), kind: "business", owner: "business:#{id}", name: name)
          @all_h[id] = b
        end
        save!
        @s.events.publish(:economy_business_created, business: id, by: actor)
        b
      end

      # -- people ---------------------------------------------------------------------------------------

      def invite(b, actor, who, role_name, wage: 0)
        can!(b, actor, "hire")
        raise ValidationError, "Roles: #{(b['roles'] || DEFAULT_ROLES).keys.join(', ')}." unless (b["roles"] || DEFAULT_ROLES).key?(role_name)
        raise ValidationError, "Only an owner can make owners." if role_name == "owner"
        raise ValidationError, "#{b['name']} has enough people." if b["members"].size >= settings["max_members"].to_i

        @invites[[b["id"], who.id]] = { "role" => role_name, "wage" => wage.to_i, "until" => now + 600, "by" => actor.name }
        who.send_text("{yellow}#{actor.name} offers you a place at #{b['name']} as #{role_name}#{" for #{@s.fmt(b['currency'], wage)} a day" if wage.to_i.positive?} ('business join #{b['name']}').{x}")
      end

      def join(b, char)
        inv = @invites.delete([b["id"], char.id])
        raise ValidationError, "#{b['name']} hasn't offered you a place." unless inv && inv["until"] >= now

        b["members"][char.id] = inv["role"]
        b["names"][char.id] = char.name
        b["wages"][char.id] = inv["wage"] if inv["wage"].positive?
        save!
        b
      end

      def hire_npc(b, actor, npc, wage: 0)
        can!(b, actor, "hire")
        raise ValidationError, "#{b['name']} can't hire NPCs." unless settings["hire_npcs"]
        raise ValidationError, "#{npc.name} isn't at #{b['name']}." unless npc.room&.id == b["room"]

        proto = npc.proto_id && world.prototype(npc.proto_id)
        hireable = npc.flag?("hireable") || Array(proto&.[]("flags")).include?("hireable")
        raise ValidationError, "#{npc.name} won't work for you." unless hireable
        raise ValidationError, "#{npc.name} already works here." if b["npcs"].include?(npc.id)
        raise ValidationError, "#{npc.name} works for #{all.find { |x| x['npcs'].include?(npc.id) }['name']}." if all.any? { |x| x["npcs"].include?(npc.id) }

        b["npcs"] << npc.id
        b["names"][npc.id] = npc.name
        b["wages"][npc.id] = wage.to_i if wage.to_i.positive?
        save!
      end

      def fire(b, actor, who_id)
        can!(b, actor, "hire")
        raise ValidationError, "Owners can't be fired." if b["owners"].key?(who_id)

        gone = b["members"].delete(who_id) || b["npcs"].delete(who_id)
        raise ValidationError, "They don't work here." unless gone

        b["wages"].delete(who_id)
        save!
      end

      def set_role(b, actor, name, perms)
        can!(b, actor, "manage")
        bad = perms - BUSINESS_PERMS
        raise ValidationError, "Permissions: #{BUSINESS_PERMS.join(' ')}." unless bad.empty?
        raise ValidationError, "The owner role can't change." if name == "owner"

        b["roles"] = (b["roles"] || DEFAULT_ROLES.dup.transform_values(&:dup))
        perms.empty? ? b["roles"].delete(name) : b["roles"][name] = perms.uniq
        save!
      end

      # Shares out ownership (percentages adding up to 100).
      def set_owner_share(b, actor, who, share)
        lien!(b)
        raise ValidationError, "Only an owner may change ownership." unless b["owners"].key?(actor.id)

        share = share.to_i
        raise ValidationError, "A share is 0-100%." unless share.between?(0, 100)

        others = b["owners"].except(who.id).sum { |_, v| v }
        mine = b["owners"][actor.id]
        if who.id != actor.id
          raise ValidationError, "Give away at most your own #{mine}%." if share > mine + b["owners"][who.id].to_i
        end
        b["owners"][who.id] = share
        b["names"][who.id] = who.name
        b["owners"][actor.id] = 100 - b["owners"].except(actor.id).sum { |_, v| v } unless who.id == actor.id
        b["owners"].delete_if { |_, v| v <= 0 }
        raise ValidationError, "Shares must add up to 100%." unless b["owners"].values.sum == 100 || others.zero?

        b["members"].delete(who.id)
        b.delete("sale")
        save!
      end

      # The whole business passes to another (a sale through 'trade', or a gift).
      def transfer!(b, from, to)
        raise ValidationError, "Only an owner may hand #{b['name']} over." unless b["owners"].key?(from.id)

        hand_over(b, from.id, from.name, to)
        @s.events.publish(:economy_business_transferred, business: b["id"], from: from, to: to)
      end

      def hand_over(b, from_id, from_name, to, force: false)
        lien!(b) unless force
        if !force && all.count { |x| x["owners"].key?(to.id) } >= settings["max_per_player"].to_i
          raise ValidationError, "#{to.name} owns enough businesses."
        end

        b["owners"] = { to.id => 100 }
        b["names"][to.id] = to.name
        b["members"].delete(to.id)
        b["wages"].delete(to.id)
        b.delete("sale")
        b.delete("unpaid")
        @invites.delete_if { |(bid, _), _| bid == b["id"] }
        note(b, "owned by #{to.name} (from #{from_name || b['names'][from_id] || from_id})")
        save!
      end

      def note(b, text)
        (b["history"] ||= []) << [now.round, text]
        b["history"] = b["history"].last(50)
      end

      # A business pledged as collateral can't be sold, given, re-shared or
      # closed until the loan is settled (or the lender takes it).
      def lien!(b)
        raise ValidationError, "#{b['name']} is pledged as collateral (#{b['lien']['for']}): it can't change hands until that is settled." if b["lien"]
      end

      # -- selling --------------------------------------------------------------------------------------

      # A standing offer: anyone (or only `to`) may buy it at the premises.
      def offer_for_sale(b, actor, price, cur, to: nil)
        lien!(b)
        raise ValidationError, "Only its sole owner can sell #{b['name']} (shares: 'business share')." unless b["owners"] == { actor.id => 100 }
        raise ValidationError, "Ask for more than nothing." unless price.to_i.positive?
        raise ValidationError, "You can't sell it to yourself." if to&.id == actor.id

        @s.currency(cur) # (known)
        b["sale"] = { "price" => price.to_i, "cur" => cur.to_s, "by" => actor.id, "at" => now.round, "to" => to&.id, "to_name" => to&.name }.compact
        save!
        to&.send_text("{yellow}#{actor.name} offers to sell you #{b['name']} for #{@s.fmt(cur, price.to_i)} ('business buy #{b['name']}' there).{x}")
        @s.events.publish(:economy_business_offered, business: b["id"], by: actor, price: price.to_i, cur: cur.to_s)
        b["sale"]
      end

      def withdraw_sale(b, actor)
        raise ValidationError, "#{b['name']} isn't for sale." unless b["sale"]
        raise ValidationError, "Only its owner can take it off the market." unless b["owners"].key?(actor.id)

        b.delete("sale")
        save!
      end

      # Businesses this character may buy.
      def for_sale(actor) = all.select { |x| (s = x["sale"]) && (s["to"].nil? || s["to"] == actor.id) && !x["owners"].key?(actor.id) }

      def buy(b, buyer)
        s = b["sale"] or raise ValidationError, "#{b['name']} isn't for sale."
        raise ValidationError, "#{b['name']} isn't offered to you." if s["to"] && s["to"] != buyer.id
        raise ValidationError, "You own it already." if b["owners"].key?(buyer.id)
        raise ValidationError, "Go to #{b['name']} to buy it." unless buyer.room&.id == b["room"]

        seller = s["by"]
        unless b["owners"] == { seller => 100 }
          b.delete("sale") # (stale: the ownership changed)
          save!
          raise ValidationError, "#{b['name']} isn't for sale any more."
        end
        cur = s["cur"]
        raise ValidationError, "It costs #{@s.fmt(cur, s['price'])}; you have #{@s.fmt(cur, @s.carried(buyer, cur))}." if @s.carried(buyer, cur) < s["price"]

        @s.atomic do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          @s.pay(from: buyer, to: @s.payee(seller), cur: cur, amount: s["price"], type: "business_sale", by: buyer, fee: false,
                 meta: { "business" => b["id"], "name" => b["name"] })
          hand_over(b, seller, nil, buyer)
        end
        text = "#{buyer.name} bought #{b['name']} from you for #{@s.fmt(cur, s['price'])}."
        if (c = @s.online(seller))
          @s.tell_char(c, "{yellow}#{text}{x}")
          @s.notice(c, text)
        else
          ledger.notify(@s.wallet_id_for(seller), text)
        end
        @s.events.publish(:economy_business_transferred, business: b["id"], from: @s.online(seller), to: buyer, price: s["price"], cur: cur)
        b
      end

      # -- banks run by players ---------------------------------------------------------------------------

      BANK_TERMS = %w[interest deposit_fee fee withdraw_limit currencies].freeze

      def bank?(b) = b && b["kind"] == "bank"

      # The bank a bank business is, as banking sees a defined bank (the
      # same object until its terms change).
      def bank_def(b)
        cfg = b["bank"] || {}
        data = { "name" => b["name"], "rooms" => [b["room"]], "currencies" => Array(cfg["currencies"]).empty? ? [b["currency"]] : cfg["currencies"],
                 "interest" => cfg["interest"], "deposit_fee" => cfg["deposit_fee"], "fee" => cfg["fee"],
                 "withdraw_limit" => cfg["withdraw_limit"], "kinds" => %w[personal joint business], "max_accounts" => 3,
                 "player" => b["id"] }.compact
        sig = data.hash
        cached = (@bank_defs ||= {})[b["id"]]
        return cached[1] if cached && cached[0] == sig

        d = Gear::Def.new(:bank, "pb-#{b['id']}", data, "business")
        @bank_defs[b["id"]] = [sig, d]
        d
      end

      def set_bank_terms(b, actor, terms)
        can!(b, actor, "manage")
        raise ValidationError, "Only a bank can take deposits ('business found <name> bank')." unless bank?(b)

        cfg = (b["bank"] ||= {})
        terms.each do |k, v|
          raise ValidationError, "Terms: #{BANK_TERMS.join(', ')}." unless BANK_TERMS.include?(k)

          case k
          when "interest" then Economy.rational(v, "interest (percent a year)", max: 100)
          when "deposit_fee" then Economy.rational(v, "deposit_fee (percent)", max: 100)
          end
          v.nil? || v == "" || v == "0" ? cfg.delete(k) : cfg[k] = v
        end
        save!
        cfg
      end

      def bank_accounts(b) = ledger.accounts.values.select { |a| a["bank"] == "pb-#{b['id']}" }

      def loans(b) = (b["loans"] ||= {})

      def loan!(b, lid) = loans(b)[lid.to_s] || raise(ValidationError, "#{b['name']} has no loan #{lid}.")

      def credit_of(char_id) = record_of(char_id)["foreclosures"].to_i + record_of(char_id)["defaults"].to_i

      # -- secured loans ------------------------------------------------------------------------------
      #
      # Every loan is secured. The offer names what the pledge must be worth
      # (`secured`, at least `collateral` percent of the loan: policy
      # business.collateral, 100 by default). The borrower pledges goods
      # and/or money when taking the loan; goods are appraised at what they
      # are worth here, money at face value. The pledge waits in escrow:
      #   repaid      it goes back to the borrower (at the bank)
      #   forgiven    it goes back too
      #   due unpaid  what is owed is taken from the borrower's accounts at
      #               the bank; if anything is still owed, the bank takes the
      #               pledged money (up to what is owed: the rest goes back)
      #               and the pledged goods (into its stock), and the loan is
      #               closed: foreclosed, on the borrower's record.

      def collateral_ratio = Economy.rational((settings["collateral"] || "100").to_s, "business.collateral (percent)", max: 1000)

      def offer_loan(b, actor, borrower, amount, cur, rate:, days:, secured: nil, basis: nil)
        basis = (basis || settings["collateral_basis"] || "loan").to_s
        raise ValidationError, "Collateral basis: loan or outstanding." unless %w[loan outstanding].include?(basis)
        can!(b, actor, "manage")
        raise ValidationError, "Only a bank lends." unless bank?(b)
        raise ValidationError, "Lend more than nothing." unless amount.to_i.positive?
        raise ValidationError, "A loan runs 1 to 365 days." unless days.to_f.between?(1, 365)

        pct = Economy.rational(rate.to_s, "interest (percent of the loan)", max: 1000)
        least = (Rational(amount) * collateral_ratio / 100).ceil
        secured = (secured || least).to_i
        raise ValidationError, "Loans are secured by at least #{@s.fmt(cur, least)} of collateral here." if secured < least
        raise ValidationError, "#{b['name']} has #{@s.fmt(cur, ledger.available(account(b), cur))}." if ledger.available(account(b), cur) < amount
        if loans(b).values.any? { |l| l["borrower"] == borrower.id && %w[offered active].include?(l["state"]) }
          raise ValidationError, "#{borrower.name} already has a loan from #{b['name']}."
        end

        lid = "ln#{(@seq += 1).to_s(36)}"
        owed = amount + (Rational(amount) * pct / 100).ceil
        loans(b)[lid] = { "id" => lid, "borrower" => borrower.id, "borrower_name" => borrower.name, "principal" => amount.to_i,
                          "owed" => owed, "repaid" => 0, "cur" => cur.to_s, "rate" => rate.to_s, "days" => days.to_f,
                          "secured" => secured, "basis" => basis, "state" => "offered", "offered" => now.round, "expires" => (now + 3600).round, "by" => actor.name }
        save!
        @s.tell_char(borrower, "{yellow}#{b['name']} offers you a loan of #{@s.fmt(cur, amount)}, #{@s.fmt(cur, owed)} to repay within " \
                               "#{days.to_f.round(1)} days, secured by #{@s.fmt(cur, secured)} of collateral " \
                               "('bank borrow #{lid} pledging <goods or money>' there, within the hour).{x}")
        [loans(b)[lid], record_of(borrower.id)]
      end

      def record_of(char_id) = credit[char_id.to_s] || {}

      def loan_for(char, lid)
        all.each do |b|
          l = b["loans"]&.[](lid.to_s)
          return [b, l] if l && l["borrower"] == char.id
        end
        raise ValidationError, "You have no loan #{lid}."
      end

      def loans_of(char) = all.flat_map { |b| (b["loans"] || {}).values.select { |l| l["borrower"] == char.id }.map { |l| [b, l] } }

      # Is this loan holding a pledge (an escrow reference "loan:<id>" or an account "e:loan:<id>")?
      def loan_live?(ref)
        lid = ref.to_s.delete_prefix("loan:")
        all.any? { |b| %w[active].include?(b.dig("loans", lid, "state")) }
      end

      # Liens (vehicles, businesses) whose loan is over: the audit reports them.
      def orphan_liens
        out = []
        vs = @s.engine.vehicles
        world.each_entity do |e|
          next unless e.is_a?(Vehicle) && (l = vs.lien(e))

          out << "#{e.name} (#{e.id}): pledged for #{l['ref']}, which is over" unless loan_live?(l["ref"])
        end
        all.each { |x| out << "#{x['name']}: pledged for #{x['lien']['ref']}, which is over" if x["lien"] && !loan_live?(x["lien"]["ref"]) }
        out
      end

      def pledge_ref(l) = "loan:#{l['id']}"
      def pledge_acct(l) = "e:loan:#{l['id']}"

      # What goods are worth as collateral here (what a buyer would give for them, at most).
      def appraise(item, cur, room)
        region = @s.defs.region_of(room)
        (@s.worth(world.prototype(item.proto_id), item, cur, region, :sell) * Gear::ItemData.qty(item)).floor
      end

      # -- what collateral is worth while the loan runs ----------------------------------------------
      #
      # Goods and money in escrow keep the worth they were pledged at;
      # vehicles and businesses are valued as they are now (a destroyed
      # vehicle, or one whose lien staff overrode, counts nothing). A
      # pledged business can't pay out (withdraw, dividend, unstock) what
      # would take the loan's collateral below what it must be worth (the
      # loan's `secured`). Each sweep checks every secured loan: short of
      # it, the borrower and the bank are told (a margin call), and after
      # `margin_grace` hours (policy business, 24; -1: only warn) still
      # short, the loan falls due.

      def loan_by_ref(ref)
        lid = ref.to_s.delete_prefix("loan:")
        all.each { |b| (l = b.dig("loans", lid)) && (return [b, l]) }
        nil
      end

      def collateral_now(b, l)
        pl = l["pledge"] or return 0
        cur = l["cur"]
        room = world.room(b["room"])
        vs = @s.engine.vehicles
        n = pl["money"].to_i
        n += pl["items"].sum { |id, _, _, val| @s.vault.records.dig(id, "ref") == pledge_ref(l) ? val.to_i : 0 }
        Array(pl["vehicles"]).each do |id, _, _|
          v = world.find(id)
          n += vehicle_worth(v, cur, room) if v.is_a?(Vehicle) && vs.lien(v)&.[]("ref") == pledge_ref(l)
        end
        Array(pl["businesses"]).each do |id, _, _|
          x = get(id)
          n += business_worth(x, cur, room) if x && x.dig("lien", "ref") == pledge_ref(l)
        end
        n
      end

      # Refuses to let a pledged business pay out `amount` (in `cur`) if that
      # would take its loan's collateral below what it must be worth.
      def keep_collateral!(x, cur, amount)
        return unless x["lien"] && amount.to_i.positive?

        b, l = loan_by_ref(x["lien"]["ref"])
        return unless l && l["state"] == "active" && cur.to_s == l["cur"]

        now = collateral_now(b, l)
        need = required_collateral(l)
        return if now - amount.to_i >= need

        raise ValidationError, "#{x['name']} secures #{x['lien']['for']}: its collateral is worth #{@s.fmt(cur, now)} and must stay at " \
                               "#{@s.fmt(cur, need)}, so at most #{@s.fmt(cur, [now - need, 0].max)} can go."
      end

      # Staff took a pledged vehicle out of a loan (an audited override).
      def collateral_lost(ref, entity_id, why)
        b, l = loan_by_ref(ref)
        return unless l

        (l["lost"] ||= []) << [entity_id, why, now.round]
        tell(b, "Collateral of loan #{l['id']} (#{entity_id}) was taken out of it: #{why}.")
        save!
      end

      def margin_calls!(b, t)
        grace = settings["margin_grace"]
        grace = 24 if grace.nil?
        b["loans"].each_value do |l|
          next unless l["state"] == "active" && l["pledge"]

          now = collateral_now(b, l)
          need = required_collateral(l)
          if now >= need
            l.delete("margin")
            next
          end
          unless l["margin"]
            l["margin"] = { "since" => t.round, "worth" => now }
            text = "Margin call on loan #{l['id']} from #{b['name']}: its collateral is worth #{@s.fmt(l['cur'], now)}, " \
                   "#{@s.fmt(l['cur'], need - now)} short of #{@s.fmt(l['cur'], need)}." +
                   (grace.to_f.negative? ? "" : " Pledge more ('bank pledge #{l['id']} ...') or repay within #{grace}h, or the loan falls due.")
            (c = @s.online(l["borrower"])) ? @s.tell_char(c, "{yellow}#{text}{x}") : ledger.notify(@s.wallet_id_for(l["borrower"]), text)
            tell(b, text)
            @s.events.publish(:economy_loan_margin_call, business: b["id"], loan: l["id"], worth: now, secured: need)
          end
          l["margin"]["worth"] = now
          if !grace.to_f.negative? && t - l["margin"]["since"].to_i >= grace.to_f * 3600
            l["due"] = [l["due"].to_i, t.round].min # (falls due now)
          end
        end
      end

      # A vehicle as collateral: what a dealer would give for it, in the loan's currency.
      def vehicle_worth(v, cur, room)
        vs = @s.engine.vehicles
        rate = vs.currency.to_s == cur.to_s ? Rational(1) : @s.defs.rate(vs.currency, cur, region: @s.defs.region_of(room))
        rate = Rational(1) unless rate.positive? # (as goods are appraised: an unpriced currency counts one for one)
        (Rational(vs.trade_in_value(v)) * rate).floor
      end

      # A business as collateral: its money (in the loan's currency) and its stock, appraised.
      def business_worth(x, cur, room)
        ledger.available(account(x), cur) + stock_room(x).items.sum { |i| appraise(i, cur, room) }
      end

      # Takes the loan: `goods` (carried items) and `money` ([[cur, amount]])
      # pledged, worth at least the loan's `secured`.
      def borrow(char, lid, goods: [], money: [], vehicles: [], businesses: [])
        b, l = loan_for(char, lid)
        raise ValidationError, "That offer is #{l['state']}." unless l["state"] == "offered"
        raise ValidationError, "The offer has expired." if now > l["expires"].to_i
        raise ValidationError, "Go to #{b['name']} to take the loan." unless char.room&.id == b["room"]

        cur = l["cur"]
        pledge = value_pledge(char, b, l, goods: goods, money: money, vehicles: vehicles, businesses: businesses)
        if pledge[:worth] < l["secured"]
          raise ValidationError, "The loan needs #{@s.fmt(cur, l['secured'])} of collateral; that is worth #{@s.fmt(cur, pledge[:worth])}."
        end

        @s.settle_once(l, "lend") do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          l["pledge"] = { "items" => [], "money" => 0, "worth" => 0 }
          attach_pledge(char, b, l, pledge)
          @s.pay(from: account(b), to: char, cur: cur, amount: l["principal"], type: "loan", by: char, fee: false,
                 meta: { "business" => b["id"], "loan" => l["id"] })
          l["state"] = "active"
          l["lent"] = now.round
          l["due"] = (now + (l["days"] * 86_400)).round
        end
        save!
        @s.events.publish(:economy_loan_taken, business: b["id"], loan: l["id"], borrower: char, amount: l["principal"], currency: cur,
                                               collateral: pledge[:worth])
        [b, l]
      end

      # Checks and values what `char` offers as collateral for loan `l` at bank `b`.
      def value_pledge(char, b, l, goods: [], money: [], vehicles: [], businesses: [])
        cur = l["cur"]
        pl = l["pledge"] || {}
        held = pl["items"].to_a.map(&:first) + pl["vehicles"].to_a.map(&:first) + pl["businesses"].to_a.map { |id, *| "bz-#{id}" }
        ids = goods.map(&:id) + vehicles.map(&:id) + businesses.map { |x| "bz-#{x['id']}" }
        raise ValidationError, "Pledge each thing once." unless ids.uniq.size == ids.size && (ids & held).empty?
        raise ValidationError, "Pledge something." if ids.empty? && money.empty?

        worth = 0
        goods.each do |i|
          raise ValidationError, "You aren't carrying #{i.name}." unless i.location.equal?(char)
          raise ValidationError, "#{i.name} is bound to you; it can't be pledged." if Gear::ItemData.bound(i)
          if @s.gear.enabled? && @s.gear.gear?(i) && @s.gear.view(i).no_trade
            raise ValidationError, "#{i.name} can't change hands; it can't be pledged."
          end

          v = appraise(i, cur, char.room)
          raise ValidationError, "#{b['name']} won't take #{i.name} as collateral (worthless here)." unless v.positive?

          worth += v
        end
        money.each do |c, n|
          raise ValidationError, "Pledge money in #{@s.currency(cur).plural}." unless c.to_s == cur
          raise ValidationError, "Pledge more than nothing." unless n.to_i.positive?
        end
        cash = money.sum { |_, n| n.to_i } # (all of it at once: what is carried covers the total, not each part)
        raise ValidationError, "You have #{@s.fmt(cur, @s.carried(char, cur))}." if @s.carried(char, cur) < cash

        worth += cash
        vs = @s.engine.vehicles
        vehicles = vehicles.map do |v|
          raise ValidationError, "#{v.name} isn't yours alone to pledge." unless vs.owners(v) == [vs.ref(char)]
          raise ValidationError, "#{v.name} has to be here, for the bank to see it." unless v.room.equal?(char.room)
          raise ValidationError, "#{v.name} is already pledged (#{vs.lien(v)['for']})." if vs.lien(v)

          val = vehicle_worth(v, cur, char.room)
          raise ValidationError, "#{b['name']} won't take #{v.name} as collateral (worthless here)." unless val.positive?

          worth += val
          [v, val]
        end
        businesses = businesses.map do |x|
          raise ValidationError, "#{x['name']} can't secure a loan from itself." if x["id"] == b["id"]
          raise ValidationError, "You don't own all of #{x['name']}." unless x["owners"] == { char.id => 100 }
          raise ValidationError, "#{x['name']} is already pledged (#{x['lien']['for']})." if x["lien"]

          val = business_worth(x, cur, char.room)
          raise ValidationError, "#{b['name']} won't take #{x['name']} as collateral (it has nothing of worth)." unless val.positive?

          worth += val
          [x, val]
        end
        { goods: goods, cash: cash, vehicles: vehicles, businesses: businesses, worth: worth }
      end

      # Puts a valued pledge under the loan (inside its unit).
      def attach_pledge(char, b, l, pledge)
        cur = l["cur"]
        vs = @s.engine.vehicles
        pl = l["pledge"]
        pledge[:goods].each do |i|
          val = appraise(i, cur, char.room)
          @s.vault.put(i, ref: pledge_ref(l), owner: char.id, note: "collateral for loan #{l['id']}")
          pl["items"] << [i.id, i.name, Gear::ItemData.qty(i), val]
        end
        what = "loan #{l['id']} from #{b['name']}"
        pledge[:vehicles].each do |v, val|
          @s.guard_vehicle(v)
          vs.set_lien(v, pledge_ref(l), what)
          (pl["vehicles"] ||= []) << [v.id, v.name, val]
        end
        pledge[:businesses].each do |x, val|
          @s.guard(x) { |r| @all_h[r["id"]] = r }
          x["lien"] = { "ref" => pledge_ref(l), "for" => what }
          (pl["businesses"] ||= []) << [x["id"], x["name"], val]
        end
        if pledge[:cash].positive?
          ledger.open(pledge_acct(l), kind: "escrow", owner: char.id, name: "collateral for loan #{l['id']}") unless ledger.exist?(pledge_acct(l))
          @s.pay(from: char, to: pledge_acct(l), cur: cur, amount: pledge[:cash], type: "escrow", by: char, fee: false, meta: { "loan" => l["id"] })
          pl["money"] = pl["money"].to_i + pledge[:cash]
        end
        pl["worth"] = pl["worth"].to_i + pledge[:worth]
      end

      # -- more collateral, and some of it back ----------------------------------------------------------

      # What a loan's collateral must be worth now: its `secured` (basis
      # "loan"), or that in proportion to what is still owed (basis
      # "outstanding": repaying half frees half). The basis is the bank's
      # policy (business.collateral_basis) when the loan is offered, or the
      # offer's own ('business lend ... basis outstanding').
      def required_collateral(l)
        secured = l["secured"].to_i
        return secured unless l["basis"] == "outstanding" && l["owed"].to_i.positive?

        (Rational(secured) * [l["owed"].to_i - l["repaid"].to_i, 0].max / l["owed"].to_i).ceil
      end

      # More collateral for an active loan (a margin call answered, or ahead of one).
      def add_pledge(char, lid, goods: [], money: [], vehicles: [], businesses: [])
        b, l = loan_for(char, lid)
        raise ValidationError, "That loan is #{l['state']}." unless l["state"] == "active"
        # (an unsecured loan from before 0.21.1 defaults as it was made: collateral added to it
        # would have nowhere to go, and turning it secured would trade the debt for whatever is pledged)
        raise ValidationError, "Loan #{l['id']} was made unsecured; it takes no collateral. Repay it, or ask the bank to forgive it." if l["legacy"]
        raise ValidationError, "Go to #{b['name']} to pledge more." unless char.room&.id == b["room"]

        pledge = value_pledge(char, b, l, goods: goods, money: money, vehicles: vehicles, businesses: businesses)
        @s.atomic do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          attach_pledge(char, b, l, pledge)
          l.delete("margin") if collateral_now(b, l) >= required_collateral(l)
        end
        save!
        @s.events.publish(:economy_loan_pledged, business: b["id"], loan: l["id"], borrower: char, worth: pledge[:worth])
        [b, l, pledge[:worth]]
      end

      # Part of the collateral back: the borrower may take back what isn't
      # needed (what is left still worth what the loan requires); the bank
      # ('business release') may give back anything. `what` is an item id,
      # a vehicle id, a business id, or [:money, amount].
      def release_part(actor, b, l, what, by_bank: false)
        raise ValidationError, "That loan is #{l['state']}." unless l["state"] == "active"

        if by_bank
          can!(b, actor, "manage")
        else
          raise ValidationError, "That isn't your loan." unless l["borrower"] == actor.id
          raise ValidationError, "Go to #{b['name']} to take collateral back." unless actor.room&.id == b["room"]
        end
        pl = l["pledge"] or raise ValidationError, "Loan #{l['id']} holds no collateral."
        cur = l["cur"]
        room = world.room(b["room"])
        kind, entry, value = locate_pledged(l, what, room)
        unless by_bank
          left = collateral_now(b, l) - value
          need = required_collateral(l)
          if left < need
            raise ValidationError, "Loan #{l['id']} needs #{@s.fmt(cur, need)} of collateral; without that it would have #{@s.fmt(cur, left)}."
          end
        end
        borrower = @s.online(l["borrower"])
        here = borrower && borrower.room&.id == b["room"]
        place = "dest:#{b['room']}"
        vs = @s.engine.vehicles
        @s.atomic do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          case kind
          when :item
            # still there, and still held for this loan (not delivered, seized or re-filed meanwhile)
            i = world.find(entry[0])
            unless i&.world && @s.vault.records.dig(i.id, "ref") == pledge_ref(l) && @s.vault.held?(i)
              raise ValidationError, "#{entry[1]} is no longer held for loan #{l['id']}."
            end

            @s.vault.deliver(place, l["borrower"], items: [i], auto: here, note: "Collateral back from loan #{l['id']}")
            pl["items"].delete(entry)
          when :money
            have = ledger.exist?(pledge_acct(l)) ? ledger.available(pledge_acct(l), cur) : 0
            raise ValidationError, "Loan #{l['id']} holds #{@s.fmt(cur, have)} of pledged money." if have < value

            @s.vault.deliver(place, l["borrower"], money: [[pledge_acct(l), cur, value, { "loan" => l["id"], "collateral" => true }]], auto: here,
                                                   note: "Collateral back from loan #{l['id']}")
            pl["money"] -= value
          when :vehicle
            v = world.find(entry[0])
            raise ValidationError, "#{entry[1]} is no longer pledged to loan #{l['id']}." unless v.is_a?(Vehicle) && vs.lien(v)&.[]("ref") == pledge_ref(l) || by_bank
            if v.is_a?(Vehicle) && vs.lien(v)&.[]("ref") == pledge_ref(l)
              @s.guard_vehicle(v)
              vs.lift_lien(v, pledge_ref(l))
            end
            pl["vehicles"].delete(entry)
          when :business
            x = get(entry[0])
            if x && x.dig("lien", "ref") == pledge_ref(l)
              @s.guard(x) { |r| @all_h[r["id"]] = r }
              x.delete("lien")
            end
            pl["businesses"].delete(entry)
          end
        end
        save!
        @s.events.publish(:economy_loan_released, business: b["id"], loan: l["id"], what: entry&.[](1) || @s.fmt(cur, value), by: actor)
        [kind, entry, value]
      end

      # [kind, pledge entry, value now] for something pledged to `l`.
      def locate_pledged(l, what, room)
        pl = l["pledge"]
        cur = l["cur"]
        if what.is_a?(Array) && what[0] == :money
          n = what[1].to_i
          raise ValidationError, "Take back more than nothing." unless n.positive?
          raise ValidationError, "Loan #{l['id']} holds #{@s.fmt(cur, pl['money'].to_i)} of pledged money." if n > pl["money"].to_i

          return [:money, nil, n]
        end
        id = what.to_s
        if (e = pl["items"].find { |x| x[0] == id })
          return [:item, e, @s.vault.records.dig(id, "ref") == pledge_ref(l) ? e[3].to_i : 0]
        end
        if (e = Array(pl["vehicles"]).find { |x| x[0] == id })
          v = world.find(id)
          return [:vehicle, e, v.is_a?(Vehicle) && @s.engine.vehicles.lien(v)&.[]("ref") == pledge_ref(l) ? vehicle_worth(v, cur, room) : 0]
        end
        if (e = Array(pl["businesses"]).find { |x| x[0] == id })
          x = get(id)
          return [:business, e, x && x.dig("lien", "ref") == pledge_ref(l) ? business_worth(x, cur, room) : 0]
        end
        raise ValidationError, "Loan #{l['id']} holds no such collateral."
      end

      # The pledge goes back to the borrower (repaid, forgiven), to collect at the bank or into their hands there.
      def release_pledge(b, l)
        lift_liens(l)
        place = "dest:#{b['room']}"
        borrower = @s.online(l["borrower"])
        here = borrower && borrower.room&.id == b["room"]
        items = @s.vault.items(pledge_ref(l))
        @s.vault.deliver(place, l["borrower"], items: items, auto: here, note: "Your collateral for loan #{l['id']}") unless items.empty?
        if ledger.exist?(pledge_acct(l))
          n = ledger.balance(pledge_acct(l), l["cur"])
          @s.vault.deliver(place, l["borrower"], money: [[pledge_acct(l), l["cur"], n, { "loan" => l["id"], "collateral" => true }]], auto: here,
                                                 note: "Your collateral for loan #{l['id']}")
          ledger.close(pledge_acct(l)) if ledger.balances(pledge_acct(l)).values.all?(&:zero?)
        end
      end

      # The vehicles and businesses pledged for `l`: [vehicle or nil, ...], [business or nil, ...].
      def pledged_vehicles(l) = Array(l.dig("pledge", "vehicles")).filter_map { |id, _, _| (v = world.find(id)).is_a?(Vehicle) ? v : nil }
      def pledged_businesses(l) = Array(l.dig("pledge", "businesses")).filter_map { |id, _, _| get(id) }

      def lift_liens(l)
        vs = @s.engine.vehicles
        pledged_vehicles(l).each do |v|
          next unless vs.lien(v)&.[]("ref") == pledge_ref(l)

          @s.guard_vehicle(v)
          vs.lift_lien(v, pledge_ref(l))
        end
        pledged_businesses(l).each do |x|
          next unless x.dig("lien", "ref") == pledge_ref(l)

          @s.guard(x) { |r| @all_h[r["id"]] = r }
          x.delete("lien")
        end
      end

      # Foreclosed: the pledged vehicles and businesses become the bank's
      # (its largest owner's, as a vehicle a business builds does).
      def seize_holdings(b, l, seized)
        heir_id = b["owners"].max_by { |_, sh| sh }&.first or return
        heir = @s.online(heir_id) || Struct.new(:id, :name).new(heir_id, b["names"][heir_id])
        vs = @s.engine.vehicles
        pledged_vehicles(l).each do |v|
          next unless vs.lien(v)&.[]("ref") == pledge_ref(l)

          @s.guard_vehicle(v)
          vs.lift_lien(v, pledge_ref(l))
          vs.set_owner(v, heir.is_a?(Character) ? heir : "c:#{heir.name.to_s.downcase}", by: "bank:#{b['id']}", force: true)
          seized << v.name
        end
        pledged_businesses(l).each do |x|
          next unless x.dig("lien", "ref") == pledge_ref(l)

          @s.guard(x) { |r| @all_h[r["id"]] = r }
          x.delete("lien")
          hand_over(x, l["borrower"], l["borrower_name"], heir, force: true)
          seized << x["name"]
        end
      end

      def repay(char, lid, amount, cur: nil)
        b, l = loan_for(char, lid)
        raise ValidationError, "Loan #{l['id']} is repaid in #{@s.currency(l['cur']).plural}." if cur && cur.to_s != l["cur"]
        raise ValidationError, "That loan is #{l['state']}." unless %w[active defaulted].include?(l["state"])
        raise ValidationError, "Repay at #{b['name']}." unless char.room&.id == b["room"]

        left = l["owed"] - l["repaid"]
        amount = [amount.to_i, left].min
        raise ValidationError, "Repay more than nothing." unless amount.positive?

        @s.atomic do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          @s.pay(from: char, to: account(b), cur: l["cur"], amount: amount, type: "loan_repayment", by: char, fee: false,
                 meta: { "business" => b["id"], "loan" => l["id"] })
          l["repaid"] += amount
          if l["repaid"] >= l["owed"]
            @s.settle_once(l, "release") { release_pledge(b, l) }
            l["state"] = "repaid"
            l["ended"] = now.round
            @s.events.publish(:economy_loan_repaid, business: b["id"], loan: l["id"], borrower: char.id)
          end
        end
        save!
        [b, l, amount]
      end

      def forgive(b, actor, lid)
        can!(b, actor, "manage")
        l = loan!(b, lid)
        raise ValidationError, "That loan is #{l['state']}." unless %w[offered active defaulted].include?(l["state"])

        @s.atomic do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          @s.settle_once(l, "release") { release_pledge(b, l) } if l["state"] == "active"
          l["state"] = l["state"] == "offered" ? "withdrawn" : "forgiven"
          l["ended"] = now.round
        end
        save!
        l
      end

      # Due loans: repaid from the borrower's accounts at the bank, or
      # foreclosed. Offers expire; old loans are pruned.
      def sweep_loans!
        t = now
        all.select { |b| bank?(b) && b["loans"] }.each do |b|
          YamiMUD.best_effort("margin calls #{b['id']}") { margin_calls!(b, t) }
          b["loans"].each_value do |l|
            if l["state"] == "offered" && t > l["expires"].to_i
              l["state"] = "expired"
              l["ended"] = t.round
            elsif l["state"] == "active" && t >= l["due"].to_i
              YamiMUD.best_effort("loan #{l['id']} due") { fall_due(b, l) }
            end
          end
          done = b["loans"].values.select { |l| %w[repaid forgiven expired withdrawn foreclosed].include?(l["state"]) }.sort_by { |l| l["ended"].to_i }
          done.first([done.size - 50, 0].max).each { |l| b["loans"].delete(l["id"]) }
        end
        save!
      end

      def fall_due(b, l)
        seized = []
        @s.settle_once(l, "due") do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          left = l["owed"] - l["repaid"]
          # 1. from the borrower's accounts at the bank
          ledger.owned_by(l["borrower"]).select { |a| a["bank"] == "pb-#{b['id']}" && !a["frozen"] }.each do |a|
            break unless left.positive?

            @s.accrue(a)
            n = [ledger.available(a["id"], l["cur"]), left].min
            next unless n.positive?

            @s.pay(from: a["id"], to: account(b), cur: l["cur"], amount: n, type: "loan_repayment", fee: false,
                   meta: { "business" => b["id"], "loan" => l["id"], "taken" => true })
            l["repaid"] += n
            left -= n
          end
          l["ended"] = now.round
          if left.positive? && l["legacy"] == "unsecured"
            # an unsecured loan from before 0.21.1: a default, as it was made
            # (anything pledged to it all the same goes back, nothing left under the loan)
            release_pledge(b, l)
            l["state"] = "defaulted"
            c = (credit[l["borrower"]] ||= {})
            c["defaults"] = c["defaults"].to_i + 1
            c["last"] = now.round
          elsif left.positive?
            # 2. the collateral: pledged money up to what is owed, the goods into the bank's stock
            if ledger.exist?(pledge_acct(l)) && (m = ledger.balance(pledge_acct(l), l["cur"])).positive?
              take = [m, left].min
              @s.pay(from: pledge_acct(l), to: account(b), cur: l["cur"], amount: take, type: "foreclosure", fee: false,
                     meta: { "business" => b["id"], "loan" => l["id"] })
              l["repaid"] += take
              left -= take
            end
            if left.positive? # (the debt isn't covered: the goods, vehicles and businesses are the bank's)
              @s.vault.items(pledge_ref(l)).each do |i|
                @s.vault.release(i, stock_room(b))
                seized << i.name
              end
              seize_holdings(b, l, seized)
            end
            l["seized"] = seized unless seized.empty?
            release_pledge(b, l) # (whatever wasn't needed goes back)
            l["state"] = "foreclosed"
            c = (credit[l["borrower"]] ||= { "foreclosures" => 0 })
            c["foreclosures"] = c["foreclosures"].to_i + 1
            c["last"] = now.round
          else
            release_pledge(b, l)
            l["state"] = "repaid"
          end
        end
        text = if l["state"] == "defaulted"
                 "You defaulted on loan #{l['id']} from #{b['name']}: #{@s.fmt(l['cur'], l['owed'] - l['repaid'])} unpaid. It is on your record."
               elsif l["state"] == "repaid"
                 "Your loan #{l['id']} from #{b['name']} fell due and was repaid from your account there; your collateral waits for you there."
               else
                 "Loan #{l['id']} from #{b['name']} fell due unpaid: the bank kept your collateral#{" (#{seized.join(', ')})" unless seized.empty?}. It is on your record."
               end
        (c = @s.online(l["borrower"])) ? @s.tell_char(c, "{yellow}#{text}{x}") : ledger.notify(@s.wallet_id_for(l["borrower"]), text)
        tell(b, "Loan #{l['id']} to #{l['borrower_name']} fell due: #{l['state']}#{" (kept: #{seized.join(', ')})" unless seized.empty?}.")
        @s.events.publish(:"economy_loan_#{l['state']}", business: b["id"], loan: l["id"], borrower: l["borrower"], seized: seized)
      end

      # -- closing --------------------------------------------------------------------------------------

      def closing_problem(b)
        return "#{b['name']} is pledged as collateral (#{b['lien']['for']}): it can't close until that is settled." if b["lien"]

        n = @s.logistics.shipments.values.count { |sh| sh["business"] == b["id"] && %w[accepted transit].include?(sh["state"]) }
        return "#{b['name']} is carrying #{n} shipment(s): deliver or abandon them first." if n.positive?

        out = (b["loans"] || {}).values.count { |l| l["state"] == "active" }
        return "#{b['name']} has #{out} loan(s) out: wait for them to be repaid, or forgive them ('business forgive <loan>')." if out.positive?

        busy = stock_room(b).items.find { |i| Gear::ItemData.worn?(i) || (i.respond_to?(:contents) && !i.contents.empty?) }
        busy ? "Empty #{busy.name} in the stock first ('business unstock')." : nil
      end

      def stock_room(b) = @s.engine.gameplay.commerce.stockroom(storefront(b))

      # What closing would do, for 'business close' before 'confirm'.
      def closing_preview(b)
        money = ledger.balances(account(b)).reject { |_, n| n.zero? }
        deposits = bank?(b) ? bank_accounts(b).size : 0
        spaces = @s.vault.records.count { |_, r| r["ref"].to_s.end_with?(":bz-#{b['id']}") && r["ref"].to_s.start_with?("wh:") }
        { "money" => money, "stock" => stock_room(b).items.size, "stored" => spaces,
          "listings" => @s.markets.listings.values.count { |l| l["market"] == "biz-#{b['id']}" && l["state"] == "open" },
          "facilities" => (b["facilities"] || {}).size, "staff" => b["members"].size + b["npcs"].size,
          "deposits" => deposits }
      end

      def close(b, actor)
        need = settings["close_share"].to_i.clamp(1, 100)
        unless b["owners"][actor.id].to_i >= need
          raise ValidationError, "Closing #{b['name']} takes an owner of at least #{need}% (you have #{b['owners'][actor.id].to_i}%)."
        end
        if (why = closing_problem(b))
          raise ValidationError, why
        end

        close!(b, actor.id, "closed by #{actor.name}", actor: actor)
      end

      # Closes it for good. `heir` (a character id) gets the goods.
      #
      # All or nothing: every movement of money and goods (cancelled
      # auctions, storage fees, the stock, warehouse goods, the shares, the
      # account closed, the business removed) happens in one unit. If any
      # step is refused (a frozen account, say) the unit rolls back and
      # nothing has changed: no auction cancelled, no goods moved, no money
      # paid. Running production stops only once that has succeeded; the
      # materials it held come back into the stock and are handed over too.
      def close!(b, heir, why, actor: nil)
        id = b["id"]
        place = "dest:#{b['room']}"
        out = { "money" => {}, "items" => 0, "stored" => 0, "listings" => 0 }
        prod = @s.production
        facilities = prod.of_businesses.select { |f| f.business == id }
        acct = account(b)
        lg = @s.logistics
        @s.atomic do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          # its marketplace: goods back to their sellers, bids to their bidders (to collect)
          @s.markets.listings.values.select { |l| l["market"] == "biz-#{id}" && l["state"] == "open" }.each do |l|
            @s.markets.cancel(nil, l["id"], staff: true)
            out["listings"] += 1
          end
          # warehouse goods: storage paid from the account, then the heir's to collect there
          @s.vault.records.select { |_, r| r["ref"].to_s.start_with?("wh:") && r["ref"].to_s.end_with?(":bz-#{id}") }.each_key do |iid|
            i = world.find(iid) or next
            w = @s.defs.all(:warehouse)[@s.vault.ref_of(i).split(":")[1]]
            if w && (fee = lg.storage_fee(w, i, Gear::ItemData.qty(i))).positive?
              cur = w["currency"] || b["currency"]
              fee = [fee, ledger.available(acct, cur)].min
              to = w["treasury"] && @s.treasury!(@s.treasury_id(w["treasury"]))
              if to
                @s.pay(from: acct, to: to, cur: cur, amount: fee, type: "fee", fee: false, meta: { "warehouse" => w.id, "business" => id }) if fee.positive?
              elsif fee.positive?
                @s.destroy(from: acct, cur: cur, amount: fee, sink: "warehouse_fee", meta: { "warehouse" => w.id })
              end
            end
            @s.vault.deliver("dest:#{Array(w&.[]('rooms')).first || b['room']}", heir, items: [i], note: "#{b['name']}'s stored goods")
            out["stored"] += 1
          end
          # the stock (what production isn't using): the heir's, at the premises
          stock_room(b).items.reject { |i| Gear::ItemData.reserved(i) }.each do |i|
            @s.vault.put(i, ref: "bzc-#{id}", owner: heir, note: "stock of #{b['name']}")
            @s.vault.deliver(place, heir, items: [i], note: "The stock of #{b['name']}")
            out["items"] += 1
          end
          # a bank: its depositors' money goes back to them (interest due first, from the bank's account)
          bank_accounts(b).each do |a|
            @s.accrue(a)
            a["bal"].each do |cur, n|
              n = ledger.available(a["id"], cur)
              next unless n.positive?

              @s.pay(from: a["id"], to: @s.payee(a["owner"]), cur: cur, amount: n, type: "withdrawal", fee: false,
                     meta: { "business" => id, "settlement" => "close:#{id}:#{a['id']}", "bank_closed" => true })
              note = "#{b['name']} closed: #{@s.fmt(cur, n)} from #{a['name']} was paid out to you."
              (c = @s.online(a["owner"])) ? @s.tell_char(c, "{yellow}#{note}{x}") : ledger.notify(@s.wallet_id_for(a["owner"]), note)
            end
            ledger.close(a["id"])
            out["deposits"] = out["deposits"].to_i + 1
          end
          (b["loans"] || {}).each_value { |l| l["state"] = "withdrawn" if l["state"] == "offered" }
          # the money: shared out by ownership (the remainder to the heir)
          ledger.balances(acct).each_key do |cur|
            total = ledger.available(acct, cur)
            next unless total.positive?

            given = 0
            b["owners"].each do |oid, share|
              n = total * share / 100
              next unless n.positive?

              @s.pay(from: acct, to: @s.payee(oid), cur: cur, amount: n, type: "business_closure", fee: false,
                     meta: { "business" => id, "settlement" => "close:#{id}:#{oid}" })
              given += n
            end
            rest = total - given
            if rest.positive?
              @s.pay(from: acct, to: @s.payee(heir), cur: cur, amount: rest, type: "business_closure", fee: false,
                     meta: { "business" => id, "settlement" => "close:#{id}:rest" })
            end
            out["money"][cur] = total
          end
          ledger.close(acct) if ledger.exist?(acct)
          b.delete("facilities")
          @all_h.delete(id)
        end

        # Committed. Production stops; what it held is handed over as well.
        stop_jobs(b, facilities)
        left = stock_room(b).items
        unless left.empty?
          YamiMUD.best_effort("business close: materials of #{id}") do
            @s.atomic do
              left.each do |i|
                Gear::ItemData.change(i) { |g| g.delete("rsv") } if Gear::ItemData.reserved(i)
                @s.vault.put(i, ref: "bzc-#{id}", owner: heir, note: "stock of #{b['name']}")
                @s.vault.deliver(place, heir, items: [i], note: "The stock of #{b['name']}")
                out["items"] += 1
              end
            end
          end
        end
        @invites.delete_if { |(bid, _), _| bid == id }
        @bank_defs&.delete(id)
        YamiMUD.best_effort("business close: stockroom of #{id}") { @s.engine.gameplay.commerce.drop_stockroom(storefront(b)) }
        save!
        prod.save!
        # the heir, there, takes the stock at once
        if actor && actor.id == heir && actor.room&.id == b["room"]
          @s.vault.collect!(actor) { |pl| pl == place }
        end
        text = "#{b['name']} has closed (#{why})." +
               (out["money"].empty? ? "" : " Its money is shared out: #{out['money'].map { |c, n| @s.fmt(c, n) }.join(', ')}.") +
               (out["items"] + out["stored"]).then { |n| n.positive? ? " #{n} lot(s) of goods go to #{b['names'][heir] || 'the owner'}." : "" }
        b["owners"].each_key do |oid|
          (c = @s.online(oid)) ? c.send_text("{yellow}#{text}{x}") : ledger.notify(@s.wallet_id_for(oid), text)
        end
        Log.audit("ECONOMY business #{id} #{b['name']} closed: #{why}")
        @s.events.publish(:economy_business_closed, business: id, name: b["name"], by: actor, reason: why, **out.transform_keys(&:to_sym))
        out
      end

      # Jobs of a closed business's facilities stop (materials back into the
      # stock); their state goes.
      def stop_jobs(b, facilities)
        prod = @s.production
        facilities.each do |f|
          if (job = prod.st(f)["job"])
            op = b["npcs"].lazy.filter_map { |nid| world.find(nid) }.find do |n|
              job.to_s.start_with?("vp") ? @s.engine.vehicles.active_project(n) : Array(n.craft_data["jobs"]).any? { |j| j["id"] == job }
            end
            if op
              YamiMUD.best_effort("business close: stop #{job}") do
                job.to_s.start_with?("vp") ? @s.engine.vehicles.cancel_project(op, reason: "the business closed") : @s.gear.cancel_job(op, job, reason: "the business closed")
              rescue ValidationError
                nil
              end
            end
          end
          prod.state.delete(f.id)
        end
      end

      # Running jobs stop (materials back into the stock), facilities go.
      def stop_production(b)
        stop_jobs(b, @s.production.of_businesses.select { |f| f.business == b["id"] })
        b.delete("facilities")
      end

      # -- money ----------------------------------------------------------------------------------------

      def deposit(b, actor, cur, amount)
        can!(b, actor, "deposit")
        @s.pay(from: actor, to: account(b), cur: cur, amount: amount, type: "deposit", by: actor, fee: false, meta: { "business" => b["id"] })
      end

      def withdraw(b, actor, cur, amount)
        can!(b, actor, "withdraw")
        keep_collateral!(b, cur, amount)
        @s.pay(from: account(b), to: actor, cur: cur, amount: amount, type: "withdrawal", by: actor, fee: false, meta: { "business" => b["id"] })
      end

      # Pays every owner their share of `amount`.
      def dividend(b, actor, cur, amount)
        raise ValidationError, "Only an owner may pay a dividend." unless b["owners"].key?(actor.id)
        raise ValidationError, "#{b['name']} doesn't have #{@s.fmt(cur, amount)}." if ledger.available(account(b), cur) < amount

        keep_collateral!(b, cur, amount)

        @s.atomic do
          @s.guard(b) { |r| @all_h[r["id"]] = r }
          b["owners"].each do |id, share|
            n = amount * share / 100
            next unless n.positive?

            @s.pay(from: account(b), to: @s.payee(id), cur: cur, amount: n, type: "dividend", by: actor, fee: false,
                   meta: { "business" => b["id"] })
          end
        end
      end

      def set_price(b, actor, item_or_proto, price)
        can!(b, actor, "price")
        key = item_or_proto.respond_to?(:id) ? item_or_proto.id : item_or_proto.to_s
        price.to_i.positive? ? b["prices"][key] = price.to_i : b["prices"].delete(key)
        save!
      end

      # An item from a member's hands into the business's stock, at a price.
      def stock(b, actor, item, price = nil)
        can!(b, actor, "stock")
        sf = storefront(b)
        c = @s.engine.gameplay.commerce
        raise ValidationError, "You aren't carrying #{item.name}." unless item.location.equal?(actor)
        raise ValidationError, "#{item.name} is in use." if Gear::ItemData.reserved(item) || Gear::ItemData.worn?(item)

        world.transfer(item, c.stockroom(sf), actor: actor, reason: :admin)
        b["prices"][item.id] = price.to_i if price.to_i.positive?
        save!
        item
      end

      def unstock(b, actor, item)
        can!(b, actor, "stock")
        if b["lien"] && (_, l = loan_by_ref(b["lien"]["ref"]))
          keep_collateral!(b, l["cur"], appraise(item, l["cur"], world.room(b["room"])))
        end
        world.transfer(item, actor, actor: actor, reason: :admin)
        b["prices"].delete(item.id)
        save!
      end

      def inventory(b) = @s.engine.gameplay.commerce.instances(storefront(b))

      def storefront(b) = Storefront.new(@s, b)

      # The storefront open in a room: [storefront, keeper or nil].
      def storefront_in(room)
        b = at(room) or return nil
        npc = room.actors.find { |a| b["npcs"].include?(a.id) }
        clerk = room.actors.find { |a| a.is_a?(Character) && can?(b, a, "sell") }
        return nil unless npc || clerk || b["vending"]

        [storefront(b), npc]
      end

      def note_sale(b, amount)
        b["revenue"] = b["revenue"].to_i + amount
        save!
      end

      # -- payroll, upkeep, taxes -------------------------------------------------------------------------

      def payroll!
        load!
        every = settings["payroll_every"].to_i.clamp(3600, 86_400 * 30)
        all.dup.each do |b| # (one may close)
          next if now - b["paid_at"].to_i < every

          b["paid_at"] = (b["paid_at"].to_i + every).round
          b["paid_at"] = now.round if now - b["paid_at"] >= every # (a long gap: one period, no back pay)
          run_payroll(b)
        end
        sweep_loans!
        save!
      end

      def run_payroll(b)
        cur = b["currency"]
        acct = account(b)
        room = world.room(b["room"])
        unpaid = []
        b["wages"].each do |who, wage|
          next unless wage.to_i.positive?

          if ledger.available(acct, cur) < wage
            unpaid << (b["names"][who] || who)
            next
          end
          taxes = @s.taxes_for("wage", cur: cur, amount: wage, room: room)
          npc = world.find(who)
          to = npc.is_a?(Mobile) ? npc : @s.payee(who)
          @s.atomic do
            @s.pay(from: acct, to: to, cur: cur, amount: wage - taxes.sum(&:amount), type: "payroll", fee: false, meta: { "business" => b["id"], "to" => b["names"][who] })
            @s.collect_taxes(taxes, from: acct, cur: cur, meta: { "business" => b["id"], "wage" => who })
          end
        end
        upkeep = settings["upkeep"].to_i
        if upkeep.positive?
          if ledger.available(acct, cur) >= upkeep
            @s.destroy(from: acct, cur: cur, amount: upkeep, sink: "business_upkeep", meta: { "business" => b["id"] })
          else
            unpaid << "upkeep"
          end
        end
        rev = b["revenue"].to_i
        taxes = @s.taxes_for("business", cur: cur, amount: rev, room: room)
        if taxes.any?
          due = taxes.sum(&:amount)
          if ledger.available(acct, cur) >= due
            @s.atomic { @s.collect_taxes(taxes, from: acct, cur: cur, meta: { "business" => b["id"], "revenue" => rev }) }
          else
            unpaid << "taxes"
          end
        end
        b["revenue"] = 0
        owed = unpaid.include?("upkeep") || unpaid.include?("taxes")
        owed ? b["unpaid"] = b["unpaid"].to_i + 1 : b.delete("unpaid")
        return if unpaid.empty?

        limit = settings["close_unpaid"].to_i
        if owed && limit.positive? && b["unpaid"] >= limit && !closing_problem(b)
          heir = b["owners"].max_by { |_, sh| sh }&.first
          return close!(b, heir, "#{limit} payroll period(s) without paying its upkeep or taxes")
        end
        tell(b, "#{b['name']} couldn't pay: #{unpaid.join(', ')}." +
                (owed && limit.positive? ? " It closes after #{limit} such period(s) in a row (#{b['unpaid']} so far)." : ""))
      end

      def tell(b, text)
        b["owners"].each_key do |id|
          c = @s.online(id)
          c ? @s.tell_char(c, "{yellow}#{text}{x}") : ledger.notify(@s.wallet_id_for(id), text)
        end
      end

      # Revenue and expenses from the ledger, over the last `days`.
      def statement(b, days: 7)
        since = now - (days * 86_400)
        acct = account(b)
        rows = Hash.new { |h, k| h[k] = Hash.new(0) }
        ledger.history(acct, limit: 1000).each do |tx|
          next if tx["at"].to_f < since

          tx["legs"].each do |id, cur, d|
            next unless id == acct

            label = case tx["type"]
                    when "payment" then d.positive? ? "sales" : "purchases"
                    when "commission" then "commissions"
                    when "tax" then "taxes"
                    when "destroy" then tx.dig("meta", "sink").to_s.then { |x| x.empty? ? "other" : x }
                    else tx["type"]
                    end
            rows[cur][label] += d
          end
        end
        rows
      end

      # A business as structured data (GMCP Economy.Business): its accounts
      # only for those who may view them.
      def payload(b, char)
        out = { "id" => b["id"], "name" => b["name"], "kind" => b["kind"], "room" => b["room"], "role" => role(b, char),
                "owners" => b["owners"].map { |id, s| { "name" => b["names"][id], "share" => s } } }
        if (s = b["sale"]) && (s["to"].nil? || s["to"] == char.id || b["owners"].key?(char.id))
          out["sale"] = { "price" => s["price"], "text" => @s.fmt(s["cur"], s["price"]), "to" => s["to_name"] }.compact
        end
        if can?(b, char, "view")
          out["balances"] = ledger.balances(account(b)).to_h { |c, n| [c, { "amount" => n, "text" => @s.fmt(c, n) }] }
          out["staff"] = b["members"].map { |id, r| { "name" => b["names"][id], "role" => r, "wage" => b["wages"][id] } } +
                         b["npcs"].map { |id| { "name" => b["names"][id], "role" => "npc", "wage" => b["wages"][id] } }
          out["stock"] = inventory(b).size
          if bank?(b)
            out["bank"] = { "terms" => b["bank"] || {}, "accounts" => bank_accounts(b).size,
                            "loans" => loans(b).values.map { |l| l.slice("id", "borrower_name", "principal", "owed", "repaid", "cur", "state", "due") } }
          end
        end
        out
      end

      def live?(ref) = ref.to_s.start_with?("bz") && get(ref.to_s.delete_prefix("bz:"))
    end
  end
end
