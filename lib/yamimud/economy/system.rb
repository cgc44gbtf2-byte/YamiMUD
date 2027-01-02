# frozen_string_literal: true

module YamiMUD
  module Economy
    # The economy (engine.economy): definitions, the ledger, and every
    # money operation the game performs.
    #
    # Holders are actors (characters and NPCs) or account ids. An actor's
    # money is its purse account ("w:<id>", counter and digital currencies)
    # and, for physical currencies, the coin items it carries. Every
    # operation is one balanced ledger transaction; physical coins are
    # destroyed and made around it so that no coin and no amount is ever
    # duplicated or lost:
    #
    #   pay(from, to, cur, amount)        a transfer (money moves, nothing is created)
    #   issue(to, cur, amount, source:)   money created (rewards, wages, grants): recorded
    #   destroy(from, cur, amount, sink:) money removed (fees, repairs, sinks): recorded
    #
    # The 0.8 purse API (actor.balance / adjust_balance) still works: an
    # adjustment is an issue or a destroy with the caller's reason.
    class System
      include Banking
      include Taxes
      include Pricing

      attr_reader :engine, :ledger, :defs, :stats

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @ledger = Ledger.new(self)
        @stats = Hash.new(0)
        @pending_coins = Hash.new(0) # [currency, source] => value appeared (+) or vanished (-)
        @started = false
        @clock = nil
      end

      def trades = (@trades ||= Trades.new(self))
      def vault = (@vault ||= Vault.new(self))
      def markets = (@markets ||= Markets.new(self))
      def businesses = (@businesses ||= Businesses.new(self))
      def contracts = (@contracts ||= Contracts.new(self))
      def production = (@production ||= Production.new(self))
      def logistics = (@logistics ||= Logistics.new(self))
      def tolls = (@tolls ||= Tolls.new(self))

      # Structured data to a character's own client (GMCP), never anyone else's.
      def gmcp(char, package, data)
        s = char.respond_to?(:session) && char.session or return
        return if s.respond_to?(:closed?) && s.closed?

        s.gmcp(package, data) if s.respond_to?(:gmcp)
      end

      # An economic notification (GMCP Economy.Notice) besides the text.
      def notice(char, text)
        return unless char

        after_commit { gmcp(char, "Economy.Notice", { "text" => ANSI.strip(text.to_s), "at" => wall_now.round }) }
      end

      # A message about money or goods, sent once the change has happened.
      def tell_char(char, text)
        return unless char

        after_commit { Presentation::Categories.about("economy") { char.send_text(text) } }
      end

      # The character with this id if they are in the world (O(1)).
      def online(char_id)
        return nil unless char_id

        c = world.find(char_id.to_s)
        c.is_a?(Character) && c.world ? c : nil
      end

      # A character's purse account by id (opened if need be: offline
      # payments and notices).
      def wallet_id_for(char_id)
        id = "w:#{char_id}"
        @ledger.open(id, kind: "wallet", owner: char_id) unless @ledger.exist?(id)
        id
      end

      # Where money for a character goes: into their hands when they are in
      # the world (coins, for a coin currency), else their purse account;
      # coin money waiting there becomes coins when they arrive.
      def payee(char_id) = online(char_id) || wallet_id_for(char_id)

      # Purse money in a currency carried only as coins can't be spent from
      # the purse: it becomes coins in the character's hands.
      def coins_from_purse(char)
        wid = wallet_id(char)
        return unless @ledger.exist?(wid)

        @ledger.balances(wid).each_key do |cur|
          c = @defs.currency(cur) or next
          next unless coins_to?(char, c) && !c.account_carried?

          n = @ledger.available(wid, cur)
          atomic { pay(from: wid, to: char, cur: cur, amount: n, type: "purse_to_coins", fee: false) } if n.positive?
        end
      rescue ValidationError => e
        Log.warn("economy: coins for #{char.name}'s purse: #{e.message}")
      end

      # Is an escrow reference (a listing, an order, a contract) still live?
      def escrow_live?(ref)
        markets.live?(ref) || contracts.live?(ref) || logistics.live?(ref) || (ref.to_s.start_with?("loan:", "ln") && businesses.loan_live?(ref))
      end

      def world = @engine.world
      def config(key, default = nil) = @engine.config["economy.#{key}"].then { |v| v.nil? ? default : v }
      def policy(key) = @defs.policy[key.to_s]

      # Room flags the economy reads (Building::Validator.room_flags).
      def room_flags = %w[premises]
      # Economy events go out once the change they report has happened: an
      # event published inside a unit waits for it to succeed, and is
      # dropped if it fails (a quest or faction never reacts to a payment
      # that was rolled back).
      def events = (@commit_events ||= CommitEvents.new(self, @engine.events))

      class CommitEvents
        def initialize(system, bus)
          @s = system
          @bus = bus
        end

        def publish(name, **payload)
          return @bus.publish(name, **payload) unless @s.in_unit?

          @s.after_commit { @bus.publish(name, **payload) }
          nil
        end

        def method_missing(name, ...) = @bus.respond_to?(name) ? @bus.public_send(name, ...) : super
        def respond_to_missing?(name, priv = false) = @bus.respond_to?(name, priv) || super
      end
      def gear = @engine.gear

      attr_writer :clock

      def wall_now = @clock ? @clock.call : Time.now.to_f

      # -- definitions -----------------------------------------------------------------

      def pack_loaded(pack, ops, hooks)
        @pack_ops[pack] = ops
        @pack_hooks[pack] = hooks
      end

      def pack_unloaded(pack)
        @pack_ops.delete(pack)
        @pack_hooks.delete(pack)
      end

      def flat_ops(pack_ops = @pack_ops)
        @engine.rpg.ordered_packs(pack_ops.keys).flat_map { |p| pack_ops[p].map { |op| [p, op] } }
      end

      def merged_hooks(pack_hooks = @pack_hooks)
        out = { formulas: PackDSL::FORMULAS.to_h { |k| [k, []] }, requirements: {} }
        @engine.rpg.ordered_packs(pack_hooks.keys).each do |p|
          h = pack_hooks[p]
          h[:formulas].each { |k, v| out[:formulas][k].concat(v) }
          out[:requirements].merge!(h[:requirements])
        end
        out
      end

      def live_records = world ? world.geography.records : {}

      def check_pack(name, ops, hooks)
        before = Registry.build(flat_ops(@pack_ops.except(name)), {}).problems
        after = Registry.build(flat_ops(@pack_ops.merge(name => ops)), {}, hooks: merged_hooks(@pack_hooks.merge(name => hooks))).problems
        after - before
      end

      def check_records(records)
        base = Registry.build(flat_ops, {}).problems
        Registry.build(flat_ops, records).problems - base
      end

      def rebuild!
        @defs = Registry.build(flat_ops, live_records, hooks: merged_hooks)
        @defs.problems.each { |p| Log.warn("economy: #{p}") }
        return if @defs.empty?

        Log.info("economy: #{@defs.currencies.size} currencies, #{@defs.ids(:bank).size} banks, " \
                 "#{@defs.ids(:region).size} regions, #{@defs.ids(:tax).size} tax policies")
      end

      def definitions_changed! = rebuild!

      # Runs a block against other definitions (the Studio's draft preview):
      # computations only, nothing saved; the live ones come back after.
      def with_defs(reg)
        live = @defs
        @defs = reg
        yield
      ensure
        @defs = live
      end

      def formula(stage, value, *args)
        list = @defs.hooks.dig(:formulas, stage)
        return value if list.nil? || list.empty?

        list.each do |h|
          out = YamiMUD.best_effort("economy formula #{stage}") { h.call(value, *args, @engine.api) }
          value = out unless out.nil?
        end
        value
      end

      # -- lifecycle ----------------------------------------------------------------------

      def start
        world.economy = self
        # item events inside a unit reach packs' hooks only once it succeeds
        @engine.events.hold = lambda do
          if @dropping then ->(&_blk) {} # (a savepoint putting things back: packs never heard them go)
          elsif @unit then method(:after_commit)
          elsif @finishing then ->(&blk) { @finishing << blk } # (while a unit finishes: in order, or dropped with it)
          end
        end
        unless @engine.config["storage.durable_ack"]
          Log.warn("economy: storage.durable_ack is off: players may be told of payments that a crash then loses " \
                   "(up to storage.snapshot_delay). Turn it on for money.")
        end
        @ledger.load! unless @ledger.loaded?
        @engine.scheduler.cancel_owner(:economy)
        @engine.scheduler.every(config("protocol_interval", 0.5).to_f.clamp(0.1, 10), owner: :economy, name: "economy updates") { flush_protocols }
        prices.load!
        tick = [policy("pricing").to_h["interval"].to_i, 60].min.clamp(10, 3600)
        @engine.scheduler.every(tick, owner: :economy, name: "economy prices") { YamiMUD.best_effort("economy: prices") { prices.tick! } }
        trades.start
        vault.load!
        markets.start
        businesses.start
        contracts.start
        production.start
        logistics.start
        tolls.start
        if gear.respond_to?(:register_reservation_owner)
          gear.register_reservation_owner(:vault, live: ->(_actor, rid) { rid.to_s.start_with?("vt-") }, cancel: ->(*_) {})
        end
        register_msdp
        unless @started
          ev = events
          ev.unsubscribe_owner(:economy)
          ev.subscribe(:character_login, owner: :economy) { |e| arrived(e[:character]) }
          ev.subscribe(:character_restored, owner: :economy) { |e| arrived(e[:character]) }
          ev.subscribe(:entity_spawned, owner: :economy) { |e| coin_spawned(e[:entity]) }
          ev.subscribe(:entity_destroyed, owner: :economy) do |e|
            coin_destroyed(e[:entity])
            purse_gone(e[:entity]) if e[:entity].is_a?(Mobile)
          end
          @started = true
        end
        # Purses kept on NPCs and characters before 0.20 move into the ledger
        # once; coins already in the world are counted (not created).
        world.each_entity do |e|
          migrate_wallet(e) if e.respond_to?(:legacy_wallet) && e.legacy_wallet
          track_coins(e) if e.is_a?(Item)
        end
      end

      def stop = events.unsubscribe_owner(:economy)

      # -- client protocols ----------------------------------------------------------------

      # GMCP Char.Wallet to the purse's owner only (never anyone else's
      # money), when it changed; MSDP MONEY.
      def wallet_payload(char)
        { "currencies" => wallet_of(char).sort.map { |c, n| { "id" => c, "name" => currency(c).plural, "amount" => n, "text" => fmt(c, n) } },
          "accounts" => accounts_of(char).map do |a|
            { "id" => a["id"], "name" => a["name"], "bank" => a["bank"], "frozen" => !a["frozen"].nil?,
              "balances" => a["bal"].to_h { |c, n| [c, { "amount" => n, "text" => fmt(c, n) }] } }
          end }
      end

      def flush_protocols
        @sent_wallet&.delete_if { |s, _| s.respond_to?(:closed?) && s.closed? } # (sessions gone since)
        return if changed_wallets.empty?

        list = changed_wallets.to_a
        changed_wallets.clear
        list.each do |c|
          s = c.session or next
          next if s.respond_to?(:closed?) && s.closed?

          data = wallet_payload(c)
          next if @sent_wallet&.[](s) == data

          (@sent_wallet ||= {}.compare_by_identity)[s] = data
          s.gmcp("Char.Wallet", data)
          s.protocols&.msdp_update! if s.respond_to?(:protocols)
        end
      end

      def register_gmcp
        %w[Char.Wallet Economy.Notice Economy.Shop Economy.Market Economy.Business Economy.Trade Economy.Shipment].each { |n| @engine.register_gmcp_package(n, owner: :economy) { @defs.currencies.any? } }
      end

      def register_msdp
        return unless @engine.respond_to?(:register_msdp_variable)

        @engine.unregister_msdp_owner(:economy)
        @engine.register_msdp_variable("MONEY", owner: :economy) do |s|
          c = s.character or next("")
          wallet_of(c).sort.map { |cur, n| fmt(cur, n) }.join(", ")
        end
      rescue ContentError => e
        Log.warn("economy: MSDP: #{e.message}")
      end

      # -- audits ---------------------------------------------------------------------------

      # Coins actually in existence (the world, and players who are away,
      # from their saved files) against the ledger's cash account.
      def coin_audit
        flush_coins
        have = Hash.new(0)
        world.each_entity do |e|
          next unless e.is_a?(Item) && (c = coin_currency(e))

          have[c.id] += c.denom_for_item(e.proto_id).value * Gear::ItemData.qty(e)
        end
        online = world.players.map { |p| p.name.downcase }
        @engine.players.names.each do |name|
          next if online.include?(name.downcase)

          doc = @engine.store.read_json(PlayerStore.path_for(name)) or next
          walk = lambda do |list|
            Array(list).each do |h|
              next unless h.is_a?(Hash)

              if (c = h["proto_id"] && @defs.currency_for_coin(h["proto_id"]))
                have[c.id] += c.denom_for_item(h["proto_id"]).value * (h.dig("gear", "n") || 1).to_i
              end
              walk.(h["contents"])
            end
          end
          walk.(doc["character"]&.[]("contents") || doc["contents"])
        end
        out = []
        (have.keys | @defs.currencies.select(&:coins?).map(&:id)).each do |cur|
          cash = @ledger.balance(Ledger::CASH, cur)
          next if cash == have[cur]

          out << "#{cur}: coins in the world are worth #{fmt(cur, have[cur])}, the ledger's cash account says #{fmt(cur, cash)}"
        end
        out
      rescue StandardError => e
        ["coin audit failed: #{e.class}: #{e.message}"]
      end

      # Holds and escrow whose purpose is gone (a crafting job that ended,
      # a trade or listing that no longer exists). Purposes register a check.
      def orphaned_holds
        out = []
        @ledger.accounts.each_value do |a|
          if a["kind"] == "escrow" && !a["bal"].empty? && (ref = a["id"][/\Ae:craft:(.+)\z/, 1])
            out << "#{a['id']}: crafting escrow of a job that no longer runs" unless gear.respond_to?(:job_alive?) && gear.job_alive?(ref)
          end
          if a["kind"] == "escrow" && a["bal"].values.any?(&:positive?) && (ref = a["id"][/\Ae:trade:([^:]+):/, 1]) && !trades.live?(ref)
            out << "#{a['id']}: escrow of a trade that ended (returned when its owner comes back)"
          end
          if a["kind"] == "escrow" && a["bal"].values.any?(&:positive?) && (ref = a["id"][/\Ae:(?:bid|lst|ord|ct|sh|loan):([^:]+)/, 1]) && !escrow_live?(ref)
            out << "#{a['id']}: escrow of a listing, order or contract that is gone"
          end
          a["holds"].each do |hid, h|
            next if h.nil?

            check = hold_checks[h["purpose"]]
            alive = check ? YamiMUD.best_effort("hold check #{h['purpose']}") { check.call(h["ref"], a) } : nil
            out << "#{a['id']} hold #{hid}: #{fmt(h['cur'], h['amount'])} for #{h['purpose']} #{h['ref']} (gone)" if alive == false
          end
        end
        out + vault.orphans + businesses.orphan_liens
      end

      # A purpose of holds says whether a hold's reference still exists.
      def hold_checks = (@hold_checks ||= {})
      def register_hold_check(purpose, &blk) = hold_checks[purpose.to_s] = blk

      # A character came into the world: purse migration, coins counted,
      # notices of what happened while away (offline transfers).
      def arrived(char)
        migrate_wallet(char)
        coins_from_purse(char) if char.is_a?(Character)
        trades.sweep(char) if char.is_a?(Character)
        each_item(char) { |i| track_coins(i) }
        changed_wallets << char if char.respond_to?(:session) && char.session
        notes = @ledger.take_notes(wallet_id(char))
        @ledger.owned_by(char.id).each { |a| notes.concat(@ledger.take_notes(a["id"])) unless a["kind"] == "wallet" }
        return if notes.empty? || !char.respond_to?(:send_text)

        char.send_text("{yellow}While you were away:{x}\n" + notes.last(10).map { |n| "  #{n['text']}" }.join("\n"))
      end

      # Moves a purse kept on the entity (0.8-0.15) into the ledger, once.
      def migrate_wallet(entity)
        legacy = entity.legacy_wallet
        return if legacy.nil? || legacy.empty?

        id = wallet_id(entity)
        a = @ledger.open(id, kind: "wallet", owner: entity.id, name: entity.name)
        if a["migrated"]
          entity.legacy_wallet = nil # already in the ledger (a copy saved before the move)
          return
        end
        @ledger.atomically do
          legs = legacy.flat_map { |cur, n| [[Ledger::ISSUER, cur, -n], [id, cur, n]] }
          @ledger.transact(legs: legs, type: "migration", by: "system", op: "migrate:#{entity.id}",
                           meta: { "from" => "purse", "entity" => entity.name })
          a = @ledger.account(id)
          a["migrated"] = true
          @ledger.dirty(id)
        end
        entity.legacy_wallet = nil
        world.mark_dirty(entity, counted: false) # its file no longer carries the purse
        @stats[:migrated] += 1
      end

      # -- currencies -----------------------------------------------------------------------

      # The money a bare amount ("40") means: where `at` is (its region's
      # currency), else the policy's, else world.currency when a pack
      # defines it, else the first defined currency, else world.currency
      # as an implicit one ("coins": games without an economy pack).
      def default_currency(at = nil)
        room = at.respond_to?(:room) ? at.room : at
        local = room && @defs.region_chain(@defs.region_of(room)).filter_map { |r| r["currency"] }.first
        return local.to_s if local

        set = policy("default_currency")
        return set.to_s if set

        cfg = (@engine.config["world.currency"] || "coins").to_s
        return cfg if @defs.currencies.any? { |c| c.id == cfg }

        @defs.currencies.first&.id || cfg
      end

      def currency(id) = @defs.currency(id || default_currency)
      def fmt(cur, n, short: false) = currency(cur).format(n, short: short)

      # [Currency, amount] from player text ("3 gold 2 silver", "12.50 credits").
      def parse_money(text, default: nil, at: nil) = @defs.parse_money(text, default: default || default_currency(at))

      # -- holders --------------------------------------------------------------------------

      def wallet_id(entity) = "w:#{entity.id}"

      def holder_id(h) = h.is_a?(String) ? h : wallet_id(h)
      def actor?(h) = !h.is_a?(String)

      # Money an actor carries: the purse account plus coin items.
      def carried(actor, cur)
        c = currency(cur)
        n = @ledger.available(wallet_id(actor), c.id)
        n += coin_value(actor, c) if c.coins?
        n
      end

      # { currency => amount } of everything an actor carries.
      def wallet_of(actor)
        out = @ledger.balances(wallet_id(actor))
        out.each_key { |c| out[c] -= @ledger.held(wallet_id(actor), c) }
        @defs.currencies.each do |c|
          next unless c.coins?

          v = coin_value(actor, c)
          out[c.id] = out[c.id].to_i + v if v.positive?
        end
        out.reject { |_, v| v <= 0 }
      end

      # -- money operations -------------------------------------------------------------------

      # Moves money between holders (actors or account ids). Physical
      # currencies paid by an actor come out of the coins it carries (with
      # change); paid to an actor they arrive as coins. Returns the transaction.
      def pay(from:, to:, cur:, amount:, type: "transfer", by: nil, op: nil, meta: nil, items: nil, holds: nil, fee: true)
        c = currency(cur)
        Economy.amount!(amount)
        return nil if amount.zero?
        return nil if op && @ledger.op_seen?(op) # (before any coin moves)
        raise ValidationError, "The smallest #{c.name} payment is #{c.format(c.min_transfer)}." if amount < c.min_transfer && type == "transfer"

        flush_coins
        atomic do
          legs = []
          out_legs = debit_legs(from, c, amount, holds: holds)
          legs.concat(out_legs)
          f = fee ? transfer_fee(c, amount, type) : 0
          legs << [holder_id_for_credit(to, c), c.id, amount - f]
          legs << [fee_account(c), c.id, f] if f.positive?
          credit_coins(to, c, amount - f) if coins_to?(to, c)
          parties = [from, to].select { |h| actor?(h) }.map do |h|
            @ledger.open(wallet_id(h), kind: "wallet", owner: h.id, name: h.name)["id"]
          end
          tx = @ledger.transact(legs: legs, type: type, by: by_ref(by), op: op, holds: holds && { holder_id(from) => holds },
                                meta: meta, items: items, parties: parties)
          # Transaction taxes on payments between players, paid on top by the payer.
          if type == "transfer" && fee && (payer = actor?(from) ? from : (by if by.is_a?(Character))) && payer.room
            collect_taxes(taxes_for("transfer", cur: c.id, amount: amount, room: payer.room, actor: payer), from: from, cur: c.id, by: by,
                                                                                                          meta: { "transfer" => tx&.[]("id") })
          end
          money_moved(from, to, c, amount - f, type)
          tx
        end
      end

      # Tells whoever keeps count (1.0.0: records, achievements) that money
      # changed hands, with who paid and who was paid: a transaction's
      # legs don't say for coins, which pass from hand to hand. Published
      # once the unit it belongs to has succeeded.
      def money_moved(from, to, c, amount, type, source = nil)
        return unless amount.positive?

        after_commit { events.publish(:economy_money_moved, from: from, to: to, currency: c.id, amount: amount, type: type.to_s, source: source&.to_s) }
      end

      # Taxes withheld from new money of a kind (wages, interest): what the
      # recipient gets, and the taxes ([Tax]) issued to their treasuries.
      def withheld(applies, to, c, n)
        actor = actor?(to) ? to : nil
        room = actor&.room
        room ||= (a = @ledger.account(to)) && a["bank"] && (b = bank_def(a["bank"])) && b["rooms"]&.first && world.room(b["rooms"].first)
        list = taxes_for(applies, cur: c.id, amount: n, room: room, actor: actor)
        [n - list.sum(&:amount), list]
      end

      # Creates money (a reward, a wage, a grant). Policy issue limits cap
      # it (cap: false refuses instead). Returns the amount issued.
      def issue(to:, cur:, amount:, source:, by: nil, op: nil, meta: nil, cap: true, force: false, type: "issue")
        c = currency(cur)
        Economy.amount!(amount)
        return 0 if amount.zero?
        return 0 if op && @ledger.op_seen?(op)

        n = force ? amount : @ledger.issuable(source, c.id, amount)
        if n < amount
          raise ValidationError, "Issuing #{c.format(amount)} would exceed the limits for #{source}." unless cap

          Log.warn("economy: #{source} issue of #{c.format(amount)} capped to #{c.format(n)}")
          @stats[:capped] += 1
        end
        return 0 if n.zero?

        flush_coins
        applies = { "wage" => "wage" }[type.to_s] || { "interest" => "interest" }[source.to_s]
        net, taxes = applies ? withheld(applies, to, c, n) : [n, []]
        atomic do
          legs = [[Ledger::ISSUER, c.id, -(net + taxes.select(&:to).sum(&:amount))], [holder_id_for_credit(to, c), c.id, net]]
          taxes.select(&:to).each { |t| legs << [treasury!(t.to), c.id, t.amount] }
          credit_coins(to, c, net) if coins_to?(to, c) && net.positive?
          @ledger.transact(legs: legs.reject { |_, _, d| d.zero? }, type: type, by: by_ref(by), op: op,
                           meta: { "source" => source.to_s }.merge(taxes.empty? ? {} : { "withheld" => taxes.map(&:to_h) }).merge(meta || {}))
          @ledger.note_issued(source, c.id, n)
          money_moved(nil, to, c, net, type, source)
        end
        net
      end

      # Removes money (fees, repairs, services with no merchant). Raises if
      # the holder can't pay. Returns the transaction.
      def destroy(from:, cur:, amount:, sink:, by: nil, op: nil, meta: nil, holds: nil)
        c = currency(cur)
        Economy.amount!(amount)
        return nil if amount.zero?
        return nil if op && @ledger.op_seen?(op)

        flush_coins
        atomic do
          legs = debit_legs(from, c, amount, holds: holds) + [[Ledger::SINK, c.id, amount]]
          @ledger.transact(legs: legs, type: "destroy", by: by_ref(by), op: op, holds: holds && { holder_id(from) => holds },
                           meta: { "sink" => sink.to_s }.merge(meta || {}))
        end
      end

      # The 0.8 purse API: adds (issue) or takes (destroy) money. Returns
      # the new carried amount.
      def adjust(actor, cur, delta, reason: "adjust")
        cur = cur.to_s
        if delta.positive?
          issue(to: actor, cur: cur, amount: delta, source: reason, cap: false, force: true)
        elsif delta.negative?
          raise ValidationError, "not enough #{cur}" if carried(actor, cur) < -delta

          destroy(from: actor, cur: cur, amount: -delta, sink: reason)
        end
        carried(actor, cur)
      end

      # An actor pays for something: to an account (a merchant with its own
      # money) or, without one, the money leaves the economy (a sink).
      def charge(actor, cur, amount, to: nil, sink:, by: nil, meta: nil, op: nil)
        if to
          pay(from: actor, to: to, cur: cur, amount: amount, type: "payment", by: by || actor, fee: false, op: op,
              meta: { "for" => sink.to_s }.merge(meta || {}))
        else
          destroy(from: actor, cur: cur, amount: amount, sink: sink, by: by || actor, meta: meta, op: op)
        end
      end

      # An actor is paid: from an account, or new money (a source).
      def reward(actor, cur, amount, from: nil, source:, by: nil, meta: nil, op: nil)
        if from
          pay(from: from, to: actor, cur: cur, amount: amount, type: "payment", by: by, fee: false, op: op,
              meta: { "for" => source.to_s }.merge(meta || {}))
          amount
        else
          issue(to: actor, cur: cur, amount: amount, source: source, by: by, meta: meta, op: op, cap: true)
        end
      end

      # The ledger account of a shop with its own money ("wallet" in its
      # record), nil for shops with unlimited money. The money a shop had
      # before 0.20 (world/economy.json) moves into the ledger once.
      def merchant_account(shop)
        if shop && (acct = shop["account"]) # (a business's storefront)
          @ledger.open(acct, kind: "business", name: shop.name) unless @ledger.exist?(acct)
          return acct
        end
        if shop && (t = shop["treasury"]) # (an organisation's or a government's shop)
          return treasury!(treasury_id(t))
        end
        return nil unless shop && !shop["wallet"].nil?

        id = "m:#{shop.key}"
        return id if @ledger.exist?(id)

        @ledger.open(id, kind: "merchant", name: shop.name, owner: "shop:#{shop.key}", meta: { "shop" => shop.key })
        start = @engine.gameplay&.economy&.legacy_wallet(shop) || shop["wallet"].to_i
        cur = shop["currency"] || default_currency
        if start.positive?
          issue(to: id, cur: cur, amount: start, source: "merchant_capital", force: true, op: "#{id}:capital",
                meta: { "shop" => shop.key })
        end
        id
      end

      def can_pay?(holder, cur, amount)
        c = currency(cur)
        actor?(holder) ? carried(holder, c.id) >= amount : @ledger.available(holder, c.id) >= amount
      end

      # Every change inside the block happens or none does (ledger rolled
      # back, coins made in it removed; coins to destroy are destroyed only
      # when it succeeds).
      #
      # Nested, a unit is a savepoint: if the inner block raises, what it
      # did is put back at once (money, coins, records, goods) and what it
      # queued for the world is dropped, while the outer unit's own work
      # stands, still to succeed or fail as a whole. Code that rescues an
      # inner failure (a trade refused inside a larger unit) goes on from
      # where the inner block started.
      def atomic
        return savepoint { yield } if @unit

        begin
          @unit = { made: [], destroy: [], merge: [], after: [], undo: [], guarded: {}.compare_by_identity }
          ok = false
          result = @ledger.atomically { yield }
          ok = true
          result
        ensure
          u = @unit
          @unit = nil
          finish_unit(u, ok) if u
        end
      end

      # Inside a unit: what to do once the outermost unit has succeeded
      # (events, messages), or to undo if it fails (record changes, goods
      # moved in escrow). Outside one, after_commit runs at once.
      def in_unit? = !@unit.nil?

      # While a failed unit is being put back: states passed through then
      # were never real, so nothing announces them (Gear: sets, resonance).
      def rolling_back? = @rolling_back == true

      def after_commit(&blk)
        return blk.call unless @unit

        @unit[:after] << blk
        nil
      end

      # A step of a long-lived agreement (a contract's third wage, a
      # shipment's delivery, an auction's settlement) happens at most once,
      # however long the agreement lasts: the record keeps the steps it has
      # settled ("settled"), saved in the same snapshot as the money, so
      # this doesn't depend on the ledger's idempotency window. Every
      # transaction the step makes names it ("settlement" in its meta:
      # "<record id>:<step>"). Returns false if it was settled already.
      attr_reader :settling

      def settle_once(record, step)
        list = (record["settled"] ||= [])
        return false if list.include?(step.to_s)

        outer = @settling
        atomic do
          guard(record)
          @settling = "#{record['id']}:#{step}"
          yield
          list << step.to_s
        ensure
          @settling = outer
        end
        true
      end

      def unit_merge(holder, item) = @unit && @unit[:merge] << [holder, item]

      def on_rollback(&blk)
        @unit[:undo] << blk if @unit
      end

      # A record (a contract, shipment, listing, business) changed inside
      # the unit comes back as it was if the unit fails. `back` puts it back
      # where it was removed from.
      #
      # Each savepoint guards for itself: a record the outer unit already
      # guarded gets a fresh copy when a nested unit guards it, so a failed
      # nested unit puts back exactly what it changed (its undo runs at
      # once), and the outer unit, if it fails later, still puts back the
      # record as it was before it began (undo runs newest first, so the
      # oldest copy is restored last).
      def guard_frame = (@unit[:frames]&.last || @unit)

      def guard(record, &back)
        return unless @unit && record.is_a?(Hash)

        frame = guard_frame
        return if frame[:guarded].key?(record)

        copy = Ledger.dcopy(record)
        frame[:guarded][record] = true
        on_rollback do
          Ledger.restore_into(record, copy)
          back&.call(record)
        end
      end

      # A vehicle whose ownership (owner, lien, history) the unit changes
      # comes back as it was if the unit fails.
      def guard_vehicle(v)
        return unless @unit && v

        frame = guard_frame
        return if frame[:guarded].key?(v)

        frame[:guarded][v] = true
        vs = @engine.vehicles
        snap = vs.ownership_snapshot(v)
        on_rollback { vs.restore_ownership(v, snap) if v.world }
      end

      def savepoint
        u = @unit
        mark = { made: u[:made].size, destroy: u[:destroy].size, merge: u[:merge].size, after: u[:after].size, undo: u[:undo].size }
        frame = { guarded: {}.compare_by_identity }
        (u[:frames] ||= []) << frame
        ok = false
        result = @ledger.atomically { yield } # (the ledger's own savepoint: its changes go back first)
        ok = true
        result
      ensure
        u[:frames].pop if frame && u[:frames]&.last.equal?(frame)
        undo_savepoint(u, mark) if u && mark && !ok
      end

      def undo_savepoint(u, mark)
        made = u[:made].slice!(mark[:made]..)
        destroy = u[:destroy].slice!(mark[:destroy]..)
        merge = u[:merge].slice!(mark[:merge]..)
        u[:after].slice!(mark[:after]..) # (events and messages of what didn't happen)
        undo = u[:undo].slice!(mark[:undo]..)
        # A part split, inside this savepoint, off coins made before it
        # (change from an earlier payment of the outer unit) goes back into
        # them: they outlive the savepoint, so destroying it would lose its
        # value. Parts of coins made inside the savepoint go with them.
        older = u[:made]
        rejoin = made.select do |i|
          src = u[:split_from]&.[](i)
          src && older.any? { |m| m.equal?(src) }
        end
        made -= rejoin
        coins_quietly do
          # (back into the very coins it was split from, so it shares their
          # fate: kept if the outer unit succeeds, gone with them if not)
          rejoin.each do |i|
            src = u[:split_from][i]
            next unless i.world && src.world

            gear.change_item(src) { |g| g["n"] = Gear::ItemData.qty(src) + Gear::ItemData.qty(i) }
            track_coins(src)
            value_moved!(i)
            world.destroy(i)
          end
          made.each { |i| value_moved!(i); world.destroy(i) if i.world }
          destroy.each do |i|
            next if made.any? { |m| m.equal?(i) } || rejoin.any? { |m| m.equal?(i) }

            i.remove_instance_variable(:@value_moved) if i.instance_variable_defined?(:@value_moved)
            track_coins(i)
            next unless i.world && gear.enabled? && (holder = i.location).respond_to?(:items)

            gear.merge_stack(holder, i)
          end
        end
        merge.each { |_, i| i.remove_instance_variable(:@merge_later) if i.instance_variable_defined?(:@merge_later) }
        was = @dropping
        @dropping = true
        begin
          undo.reverse_each { |blk| YamiMUD.best_effort("economy: undo") { blk.call } }
        ensure
          @dropping = was
        end
        @stats[:savepoint_rollbacks] += 1
      end

      # @finishing is put back as it was, not cleared: a unit can finish
      # while another is being put back (a refund made by an undo), and the
      # outer rollback must stay quiet after it.
      def finish_unit(u, ok)
        outer = @finishing
        @finishing = ok ? u[:after] : []
        begin
          finish_coins(u, ok)
        ensure
          @finishing = outer
        end
        if ok
          u[:after].each { |blk| YamiMUD.best_effort("economy: after commit") { blk.call } }
        else
          # (putting things back moves them: packs never heard them go, so they don't hear them come back)
          @finishing = []
          was = @rolling_back
          @rolling_back = true
          begin
            u[:undo].reverse_each { |blk| YamiMUD.best_effort("economy: undo") { blk.call } }
          ensure
            @finishing = outer
            @rolling_back = was
          end
        end
      end

      def finish_coins(u, ok)
        if u
          coins_quietly do
            if ok
              u[:destroy].each { |i| value_moved!(i); world.destroy(i) if i.world }
              u[:merge].each do |dest, i|
                i.remove_instance_variable(:@merge_later) if i.instance_variable_defined?(:@merge_later)
                gear.merge_stack(dest, i) if i.world && gear.enabled? && dest.respond_to?(:items) && i.location.equal?(dest)
              end
            else
              u[:made].each { |i| value_moved!(i); world.destroy(i) if i.world }
              u[:destroy].each do |i| # set aside, not spent: counted again, and back in its stack
                i.remove_instance_variable(:@value_moved) if i.instance_variable_defined?(:@value_moved)
                track_coins(i)
                next unless i.world && gear.enabled? && (holder = i.location).respond_to?(:items)

                coins_quietly { gear.merge_stack(holder, i) }
              end
            end
          end
        end
      end

      # -- ledger events -------------------------------------------------------------------------

      def transaction_applied(tx)
        @stats[:transactions] += 1
        events.publish(:economy_transaction, transaction: tx)
        tx["legs"].each do |id, _, _|
          next unless id.start_with?("w:")

          c = world.find(id.delete_prefix("w:"))
          changed_wallets << c if c.is_a?(Character) && c.session
        end
      end

      def changed_wallets = (@changed_wallets ||= Set.new.compare_by_identity)

      # Before a snapshot is written: coins that appeared or vanished in the
      # world (loot, builders, decay) become ledger entries, so the snapshot
      # holds coins and ledger in agreement.
      def before_snapshot = flush_coins

      # -- physical coins -----------------------------------------------------------------------

      def coin_currency(item) = item.proto_id && @defs.currency_for_coin(item.proto_id)

      def coin_value(actor, c)
        sum = 0
        each_item(actor) do |i|
          d = c.denom_for_item(i.proto_id) if i.proto_id
          sum += d.value * Gear::ItemData.qty(i) if d && !Gear::ItemData.reserved(i)
        end
        sum
      end

      # Counts a coin item as it is (boot, login): nothing appears.
      def track_coins(item)
        return unless item.is_a?(Item) && (c = coin_currency(item))

        item.instance_variable_set(:@coin_value, c.denom_for_item(item.proto_id).value * Gear::ItemData.qty(item))
      end

      # An NPC left the world for good: once what happens to it now is over
      # (its money shared out by a defeat), what is left in its purse is
      # destroyed (recorded) and the empty account closed.
      def purse_gone(npc)
        id = wallet_id(npc)
        return unless @ledger.exist?(id)

        @engine.scheduler.after(0, name: "purse of #{npc.name}") do
          next if npc.world # (back in the world)

          a = @ledger.account(id) or next
          a["holds"].keys.each { |h| @ledger.release(id, h) }
          a["bal"].each do |cur, n|
            next unless n.positive?

            @ledger.transact(legs: [[id, cur, -n], [Ledger::SINK, cur, n]], type: "destroy", by: "world",
                             meta: { "sink" => "npc_removed", "npc" => npc.name }, force: true)
          end
          @ledger.close(id)
        end
      end

      # A coin item was spawned outside the economy (loot, builders, resets).
      def coin_spawned(item)
        return unless item.is_a?(Item) && (c = coin_currency(item))
        return if item.instance_variable_defined?(:@coin_value) && !item.instance_variable_get(:@coin_value).nil?

        v = c.denom_for_item(item.proto_id).value * Gear::ItemData.qty(item)
        item.instance_variable_set(:@coin_value, v)
        @pending_coins[[c.id, "spawned:#{item.spawned_by || 'world'}"]] += v unless @making_coins
      end

      # A coin item's quantity may have changed (Gear#item_changed).
      def coin_changed(item)
        return unless (c = coin_currency(item))

        old = item.instance_variable_get(:@coin_value)
        v = c.denom_for_item(item.proto_id).value * Gear::ItemData.qty(item)
        item.instance_variable_set(:@coin_value, v)
        delta = v - old.to_i
        @pending_coins[[c.id, old.nil? ? "split" : "changed"]] += delta unless delta.zero? || @making_coins
      end

      def coin_destroyed(entity)
        return if @making_coins

        each_item(entity, include_self: true) do |i|
          v = i.instance_variable_get(:@coin_value) or next
          c = coin_currency(i) or next
          i.instance_variable_set(:@coin_value, nil)
          @pending_coins[[c.id, "destroyed"]] -= v unless i.instance_variable_get(:@value_moved)
        end
      end

      # A coin item about to be destroyed whose value moved elsewhere (a
      # stack merge, a payment): not money leaving the world.
      def value_moved!(item) = item.instance_variable_set(:@value_moved, true)

      # Coin bookkeeping the economy does itself (payments, change): the
      # ledger records it, so the world hooks must not count it again.
      def coins_quietly
        was = @making_coins
        @making_coins = true
        yield
      ensure
        @making_coins = was
      end

      def flush_coins
        return if @pending_coins.empty?

        list = @pending_coins.reject { |_, v| v.zero? }
        @pending_coins = Hash.new(0)
        list.group_by { |(cur, _), _| cur }.each do |cur, entries|
          net = entries.sum { |_, v| v }
          next if net.zero?

          legs = net.positive? ? [[Ledger::ISSUER, cur, -net], [Ledger::CASH, cur, net]] : [[Ledger::CASH, cur, net], [Ledger::SINK, cur, -net]]
          sources = entries.to_h { |(_, src), v| [src, v] }
          begin
            @ledger.transact(legs: legs, type: net.positive? ? "coins_appeared" : "coins_vanished", by: "world",
                             meta: { "sources" => sources }, force: true)
          rescue ValidationError => e
            Log.warn("economy: coin accounting for #{cur}: #{e.message}")
          end
        end
      end

      def each_item(holder, include_self: false, &blk)
        yield holder if include_self && holder.is_a?(Item)
        return unless holder.respond_to?(:contents)

        holder.contents.each do |x|
          next unless x.is_a?(Item)

          yield x
          each_item(x, &blk) if x.respond_to?(:contents) && !x.contents.empty?
        end
      end

      # -- money routing ---------------------------------------------------------------------------

      private

      def by_ref(by)
        case by
        when nil then nil
        when String then by
        else "#{by.class.name.split('::').last.downcase}:#{by.respond_to?(:name) ? by.name : by.id}"
        end
      end

      def coins_to?(holder, c) = actor?(holder) && c.coins? && !c.hybrid?

      def holder_id_for_credit(holder, c)
        return holder_id(holder) unless actor?(holder)
        return Ledger::CASH if coins_to?(holder, c) # value goes out as coins

        id = wallet_id(holder)
        @ledger.open(id, kind: "wallet", owner: holder.id, name: holder.name)["id"]
      end

      # Legs taking `amount` from a holder: an account, or an actor's purse
      # (and, physical currencies, its coins).
      def debit_legs(holder, c, amount, holds: nil)
        return [[holder_id(holder), c.id, -amount]] unless actor?(holder)

        legs = []
        left = amount
        wid = wallet_id(holder)
        if c.account_carried? || c.hybrid?
          from_purse = holds ? amount : [@ledger.available(wid, c.id), left].min
          if from_purse.positive?
            legs << [wid, c.id, -from_purse]
            left -= from_purse
          end
        end
        if left.positive? && c.coins?
          take_coins(holder, c, left)
          legs << [Ledger::CASH, c.id, -left]
          left = 0
        end
        raise ValidationError, "You don't have #{c.format(amount)}." if left.positive?

        legs
      end

      # Takes coins worth at least `amount` (largest first), destroying them
      # when the unit succeeds and giving change in coins.
      def take_coins(actor, c, amount)
        have = []
        each_item(actor) do |i|
          d = i.proto_id && c.denom_for_item(i.proto_id)
          # (coins already set aside by this unit stay carried until it ends: not twice)
          next if i.instance_variable_get(:@value_moved)

          have << [i, d] if d && !Gear::ItemData.reserved(i) && !Gear::ItemData.worn?(i)
        end
        total = have.sum { |i, d| d.value * Gear::ItemData.qty(i) }
        raise ValidationError, "You don't have #{c.format(amount)} in coin." if total < amount

        # Largest coins first without overpaying; whatever is still owed
        # then comes from the smallest single coin that covers it (change
        # is given back), else the largest left. `total >= amount` makes
        # this terminate.
        left = amount
        taken = 0
        pick = Hash.new(0).compare_by_identity
        avail = ->(i) { Gear::ItemData.qty(i) - pick[i] }
        have.sort_by { |_, d| -d.value }.each do |item, d|
          n = [avail.(item), left / d.value].min
          next unless n.positive?

          pick[item] += n
          left -= n * d.value
        end
        while left.positive?
          rest = have.select { |i, _| avail.(i).positive? }
          item, d = rest.select { |_, x| x.value >= left }.min_by { |_, x| x.value } || rest.max_by { |_, x| x.value }
          pick[item] += 1
          left -= d.value
        end
        pick.each do |item, n|
          take_item_qty(item, n)
          taken += n * have.find { |i, _| i.equal?(item) }[1].value
        end
        raise ValidationError, "You can't make up #{c.format(amount)} with your coins." if taken < amount

        credit_coins(actor, c, taken - amount) if taken > amount # change
      end

      # Goods a unit uses up (an advancement's materials, a consumable, an
      # item destroyed by a failed attempt): set aside now (n of a stack is
      # split off), destroyed when the outermost unit commits, back where
      # they were (and in their stack) if it fails.
      def set_aside(item, n)
        raise ValidationError, "goods can be set aside only inside an economy unit" unless @unit
        raise ValidationError, "nothing to set aside" unless n.to_i.positive? && n.to_i <= Gear::ItemData.qty(item)

        take_item_qty(item, n.to_i)
      end
      public :set_aside

      def take_item_qty(item, n)
        q = Gear::ItemData.qty(item)
        part = n < q ? coins_quietly { gear.split_stack(item, n) } : item
        track_coins(item) if n < q
        value_moved!(part)
        part.instance_variable_set(:@coin_value, nil)
        # Spent when the unit succeeds. A part split off coins made in this
        # unit (change from an earlier payment) was made in it too: if the
        # unit fails it goes with them, not back into a purse.
        if !part.equal?(item) && @unit[:made].any? { |m| m.equal?(item) }
          @unit[:made] << part
          (@unit[:split_from] ||= {}.compare_by_identity)[part] = item # (a savepoint may need to put it back)
        end
        @unit[:destroy] << part
      end

      # Makes coins worth `amount` in an actor's hands (largest first).
      def credit_coins(actor, c, amount)
        left = amount
        c.denoms.each do |d|
          next unless d.item && d.value.positive?

          n = left / d.value
          next if n.zero?

          make_coins(actor, d, n)
          left -= n * d.value
        end
        raise ValidationError, "#{c.name}: no coin is small enough to pay #{c.format(left)}" if left.positive?
      end

      def make_coins(actor, d, n)
        stackable = world.prototype(d.item)&.dig("gear", "stackable") == true && gear.enabled?
        coins_quietly do
          (stackable ? 1 : n).times do
            item = world.spawn(d.item, into: actor, spawned_by: "economy") do |fresh|
              fresh.instance_variable_set(:@merge_later, true) if stackable
              Gear::ItemData.change(fresh) { |g| g["n"] = n } if stackable && n > 1
            end
            item.instance_variable_set(:@coin_value, d.value * Gear::ItemData.qty(item))
            @unit[:made] << item
            @unit[:merge] << [actor, item] if stackable
          end
        end
      end

      def transfer_fee(c, amount, type)
        return 0 unless type == "transfer"

        f = c.fee
        return 0 if f.empty?

        pct = f["percent"] ? Economy.rational(f["percent"], "fee") : 0
        n = Economy.percent_of(amount, pct) + f["flat"].to_i
        formula(:fee, n.clamp(0, amount), c.id, amount).to_i.clamp(0, amount)
      end

      def fee_account(c)
        to = c.fee["to"]
        return Ledger::SINK if to.nil? || to == "destroy"

        "t:#{to}"
      end
    end
  end
end
