# frozen_string_literal: true

module YamiMUD
  module Economy
    # The ledger: every account and every movement of money.
    #
    # Accounts hold integer balances per currency. A transaction is a list
    # of legs [account, currency, delta] that sums to zero per currency
    # (double entry): money is never created by a transfer. Creating money
    # is a debit of the issuer (the only account that may go below zero; its
    # negative balance is everything ever issued), destroying it a credit of
    # the sink, and coins in the world are mirrored by the cash account, so
    #   sum of all balances = 0, per currency, always
    #   in circulation      = -issuer - sink
    #
    # Holds reserve part of a balance (available = balance - held) for a
    # trade, an auction bid or a crafting fee; a transaction may consume
    # holds. Operation ids make repeated requests apply once.
    #
    # Persistence: accounts in 64 shard documents, the open history segment,
    # and a small meta document, all queued with World#queue_write so they
    # are written in the same snapshot transaction as the characters, rooms
    # and items they concern: after a crash (SIGKILL included) or a copyover
    # either all of a game unit's changes are on disk or none.
    class Ledger
      SHARDS = 64
      META = "economy/ledger.json"
      ACCOUNT_DIR = "economy/accounts"
      HISTORY_DIR = "economy/history"
      ARCHIVE_DIR = "economy/archive"
      ISSUER = "sys:issuer"
      SINK = "sys:sink"
      CASH = "sys:cash"
      SYSTEM = [ISSUER, SINK, CASH].freeze
      MAX_NOTES = 50
      FORMAT = 1

      attr_reader :seq, :segment, :stats

      def initialize(system)
        @system = system
        @accounts = {}
        @by_owner = Hash.new { |h, k| h[k] = [] }
        @seq = 0
        @segment = 0
        @current = []
        @ops = {}
        @op_segments = {} # segment => [ops] (forgotten when the segment leaves the window)
        @windows = {}     # "source|currency|hour" => issued (issue limits)
        @volume = {}      # currency => { "tx" => n, "moved" => amount }
        @seg_cache = {}
        @unit = nil
        @stats = Hash.new(0)
        @loaded = false
      end

      def world = @system.world
      def store = @system.engine.store
      def policy(k) = @system.policy(k)
      def now = @system.wall_now

      # -- loading ------------------------------------------------------------------

      def load!
        meta = read(META) || {}
        @seq = meta["seq"].to_i
        @segment = meta["segment"].to_i
        @volume = (meta["volume"] || {}).to_h { |c, v| [c, { "tx" => v["tx"].to_i, "moved" => v["moved"].to_i }] }
        @windows = (meta["windows"] || {}).select { |_, v| v.is_a?(Integer) }
        @accounts = {}
        store.list(ACCOUNT_DIR).each do |path| # ("economy/accounts/0a.json")
          doc = read(path) or next
          (doc["accounts"] || {}).each { |id, a| @accounts[id] = normalize(id, a) if a.is_a?(Hash) }
        end
        # Queued shard documents not yet on disk (a reload inside one process).
        world.pending_writes.each_key do |path|
          next unless path.start_with?("#{ACCOUNT_DIR}/")

          doc = read(path) or next
          (doc["accounts"] || {}).each { |id, a| @accounts[id] = normalize(id, a) if a.is_a?(Hash) }
          accounts_changed!
        end
        SYSTEM.each { |id| @accounts[id] ||= normalize(id, { "kind" => "system", "name" => id.delete_prefix("sys:") }) }
        @by_owner = Hash.new { |h, k| h[k] = [] }
        @accounts.each { |id, a| @by_owner[a["owner"]] << id if a["owner"] }
        @current = Array((read(segment_path(@segment)) || {})["tx"])
        @ops = {}
        @op_segments = {}
        first = [@segment - policy("idempotency_segments").to_i, 0].max
        (first..@segment).each do |s|
          list = s == @segment ? @current : Array((read(segment_path(s)) || {})["tx"])
          list.each { |tx| note_op(tx["op"], tx["id"], s) if tx["op"] }
        end
        @loaded = true
        self
      end

      def loaded? = @loaded

      def normalize(id, a)
        a["id"] = id
        a["bal"] = (a["bal"] || {}).to_h { |c, n| [c, n.to_i] }.reject { |_, n| n.zero? && !SYSTEM.include?(id) }
        a["held"] = (a["held"] || {}).to_h { |c, n| [c, n.to_i] }.reject { |_, n| n.zero? }
        a["holds"] ||= {}
        a["recent"] ||= []
        a
      end

      def read(path)
        doc = world.pending_document(path)
        return nil if doc == :deleted

        doc || store.read_json(path)
      end

      # -- accounts -----------------------------------------------------------------

      def account(id) = @accounts[id.to_s]
      def exist?(id) = @accounts.key?(id.to_s)
      def accounts = @accounts
      def owned_by(owner) = @by_owner.fetch(owner.to_s, []).filter_map { |id| @accounts[id] }

      # Creates an account (no-op if it exists). Returns it.
      def open(id, kind:, owner: nil, name: nil, bank: nil, meta: nil)
        id = id.to_s
        return @accounts[id] if @accounts.key?(id)
        raise ValidationError, "unknown account kind #{kind}" unless ACCOUNT_KINDS.include?(kind.to_s)
        raise ValidationError, "account id #{id} is too long" if id.size > 96

        a = normalize(id, { "kind" => kind.to_s, "owner" => owner&.to_s, "name" => name, "bank" => bank,
                            "opened" => now.round, "meta" => meta }.compact)
        frames.each { |f| f[:new] << id } if @unit
        @accounts[id] = a
        accounts_changed!
        @by_owner[a["owner"]] << id if a["owner"]
        dirty(id)
        a
      end

      # Removes an empty account (no balance, no holds). Its transactions stay in history.
      def close(id)
        a = @accounts[id.to_s] or return false
        raise ValidationError, "#{a['name'] || id} still holds money." if a["bal"].any? { |_, n| n != 0 }
        raise ValidationError, "#{a['name'] || id} has money reserved." unless a["holds"].empty?
        raise ValidationError, "system accounts can't be closed" if SYSTEM.include?(a["id"])

        touch(a)
        @accounts.delete(a["id"])
        accounts_changed!
        if a["owner"]
          @by_owner[a["owner"]].delete(a["id"])
          @by_owner.delete(a["owner"]) if @by_owner[a["owner"]].empty?
        end
        dirty(a["id"])
        true
      end

      def balance(id, cur) = @accounts[id.to_s]&.dig("bal", cur.to_s).to_i
      def held(id, cur) = @accounts[id.to_s]&.dig("held", cur.to_s).to_i
      def available(id, cur) = balance(id, cur) - held(id, cur)
      def balances(id) = (@accounts[id.to_s]&.[]("bal") || {}).dup

      def frozen?(id) = !@accounts[id.to_s]&.[]("frozen").nil?

      def freeze!(id, by:, reason:, credits: true)
        a = account!(id)
        touch(a)
        a["frozen"] = { "by" => by.to_s, "reason" => reason.to_s[0, 200], "at" => now.round, "credits" => credits }
        dirty(a["id"])
      end

      def unfreeze!(id)
        a = account!(id)
        touch(a)
        a.delete("frozen")
        dirty(a["id"])
      end

      def account!(id) = @accounts[id.to_s] || raise(ValidationError, "No account #{id}.")

      # Short messages for the owner ("received 5 gold from Bram"), shown at
      # login (offline transfers) and kept up to policy notices.
      def notify(id, text)
        a = @accounts[id.to_s] or return
        touch(a)
        (a["notes"] ||= []) << { "at" => now.round, "text" => text.to_s[0, 200] }
        keep = policy("notices").to_i
        a["notes"] = a["notes"].last(keep.clamp(0, MAX_NOTES))
        a.delete("notes") if a["notes"].empty?
        dirty(a["id"])
      end

      def take_notes(id)
        a = @accounts[id.to_s] or return []
        list = a["notes"] || []
        return [] if list.empty?

        touch(a)
        a.delete("notes")
        dirty(a["id"])
        list
      end

      # -- holds --------------------------------------------------------------------

      # Reserves `amount` of an account's available balance. Returns the hold id.
      def hold(id, cur, amount, purpose:, ref: nil, hold_id: nil)
        Economy.amount!(amount)
        a = account!(id)
        cur = cur.to_s
        raise ValidationError, "#{a['name'] || id} is frozen." if a["frozen"]
        raise ValidationError, "Not enough available: #{@system.fmt(cur, available(id, cur))}." if available(id, cur) < amount

        touch(a)
        hid = hold_id || "h#{@seq + 1}.#{a['holds'].size}.#{rand(36**4).to_s(36)}"
        raise ValidationError, "hold #{hid} exists" if a["holds"].key?(hid)

        a["holds"][hid] = { "cur" => cur, "amount" => amount, "purpose" => purpose.to_s, "ref" => ref&.to_s, "at" => now.round }.compact
        a["held"][cur] = a["held"][cur].to_i + amount
        dirty(a["id"])
        hid
      end

      def hold_info(id, hid) = @accounts[id.to_s]&.dig("holds", hid.to_s)

      def release(id, hid)
        a = @accounts[id.to_s] or return nil
        h = a["holds"][hid.to_s] or return nil
        touch(a)
        a["holds"].delete(hid.to_s)
        n = a["held"][h["cur"]].to_i - h["amount"]
        n.positive? ? a["held"][h["cur"]] = n : a["held"].delete(h["cur"])
        dirty(a["id"])
        h
      end

      def holds(id) = (@accounts[id.to_s]&.[]("holds") || {})

      # -- transactions -------------------------------------------------------------

      # Applies a balanced transaction. legs: [[account, currency, delta], ...].
      #   op:     idempotency key: a repeated op returns the first transaction
      #   holds:  { account => [hold ids] } consumed (released) first
      #   force:  staff corrections may move frozen accounts' money
      # Returns the transaction (a Hash; "duplicate" => true for a repeat).
      #   parties: accounts the transaction concerns besides its legs (coins
      #           handed from one purse to another move no ledger money, but
      #           both histories show the payment)
      def transact(legs:, type:, by: nil, op: nil, holds: nil, items: nil, meta: nil, force: false, record: nil, parties: nil)
        if op && (prev = @ops[op])
          @stats[:duplicates] += 1
          return { "id" => prev, "op" => op, "duplicate" => true }
        end
        legs = normalize_legs(legs)
        if legs.empty? && (holds.nil? || holds.empty?) && Array(parties).empty?
          raise ValidationError, "a transaction needs at least one movement"
        end

        sums = Hash.new(0)
        legs.each { |_, c, d| sums[c] += d }
        bad = sums.reject { |_, s| s.zero? }
        raise ValidationError, "unbalanced transaction (#{bad.map { |c, s| "#{c} #{s}" }.join(', ')})" unless bad.empty?

        consumed = check_holds(holds)
        check_legs(legs, consumed, force)
        begin_change
        consumed.each { |id, list| list.each { |hid| release(id, hid) } }
        legs.each do |id, c, d|
          a = @accounts[id] || auto_open(id)
          touch(a)
          n = a["bal"][c].to_i + d
          n.zero? && !SYSTEM.include?(id) ? a["bal"].delete(c) : a["bal"][c] = n
          dirty(id)
        end
        if (step = @system.respond_to?(:settling) && @system.settling) # (a settlement step: named in every transaction it makes)
          meta = (meta || {}).merge("settlement" => step)
        end
        tx = { "id" => "t#{@seq += 1}", "at" => now.round(3), "type" => type.to_s, "by" => by&.to_s, "op" => op,
               "legs" => legs, "parties" => (Array(parties).empty? ? nil : Array(parties)), "items" => items, "meta" => meta }.compact
        record = !Array(policy("aggregate")).include?(type.to_s) if record.nil?
        sums_moved(legs)
        if record
          append(tx)
          keep = policy("account_history").to_i
          if keep.positive?
            (legs.map(&:first) + Array(parties)).uniq.each do |id|
              next if SYSTEM.include?(id) || !@accounts[id]

              touch(@accounts[id])
              dirty(id)
              r = @accounts[id]["recent"]
              r << tx["id"]
              r.shift while r.size > keep
            end
          end
        end
        note_op(op, tx["id"], @segment) if op
        @stats[:transactions] += 1
        dirty_meta
        @system.transaction_applied(tx)
        tx
      end

      def transaction(id)
        id = id.to_s
        return nil unless id.match?(/\At\d+\z/)

        found = @current.find { |t| t["id"] == id }
        return found if found

        n = id.delete_prefix("t").to_i
        # Segments are in order: search back from the newest.
        @segment.downto([@segment - policy("history_segments").to_i - policy("archive_segments").to_i - 1, 0].max) do |s|
          list = segment_tx(s)
          next if list.empty? || list.first["id"].delete_prefix("t").to_i > n

          return list.find { |t| t["id"] == id }
        end
        nil
      end

      # Recent transactions touching an account, newest first.
      def history(id, limit: 20)
        a = @accounts[id.to_s] or return []
        a["recent"].last(limit).reverse.filter_map { |t| transaction(t) }
      end

      def op_seen?(op) = @ops.key?(op)

      # The transaction an operation id was recorded with (nil: never, or
      # no longer within the idempotency window).
      def op_transaction(op) = (id = @ops[op]) && transaction(id)

      # The most recent transactions, newest first (at most `limit`, from
      # the open segment and the sealed ones before it).
      def recent(limit = 2000)
        out = @current.reverse.first(limit)
        s = @segment - 1
        while out.size < limit && s >= 0 && s >= @segment - 50
          list = Array((read(segment_path(s)) || {})["tx"])
          out.concat(list.reverse.first(limit - out.size))
          s -= 1
        end
        out
      end

      # -- atomic units -------------------------------------------------------------

      # Runs the block; if it raises, every account change it made is put
      # back (balances, holds, new accounts, history, operation ids).
      # Nested, it is a savepoint: if the inner block raises, its own
      # changes are put back, the outer unit's stay (and the outer unit
      # still decides about them).
      def atomically
        return savepoint { yield } if @unit

        begin
          @unit = { saved: {}, new: [], seq: @seq, current: @current.size, ops: [], volume: Ledger.dcopy(@volume),
                    windows: @windows.dup, segment: @segment }
          ok = false
          result = yield
          ok = true
          result
        ensure
          u = @unit
          @unit = nil
          rollback(u) if u && !ok
        end
      end

      def in_unit? = !@unit.nil?

      def savepoint
        sp = { saved: {}, new: [], seq: @seq, current: @current.size, ops: [], volume: Ledger.dcopy(@volume),
               windows: @windows.dup, segment: @segment }
        (@savepoints ||= []) << sp
        ok = false
        result = yield
        ok = true
        result
      ensure
        @savepoints.delete_at(@savepoints.rindex { |x| x.equal?(sp) }) if sp
        rollback(sp, fresh: true) if sp && !ok
      end

      # The unit and its open savepoints, innermost last.
      def frames = @savepoints.nil? || @savepoints.empty? ? [@unit] : [@unit, *@savepoints]

      # -- issue limits ---------------------------------------------------------------

      # How much of `amount` may be issued for `source` now (policy
      # issue_limits per hour, currency issue.per_hour and max_supply).
      def issuable(source, cur, amount)
        c = @system.currency(cur)
        limit = policy("issue_limits").dig(source.to_s, cur.to_s)
        hour = (now / 3600).floor
        allowed = amount
        if limit
          used = @windows["#{source}|#{cur}|#{hour}"].to_i
          allowed = [allowed, limit.to_i - used].min
        end
        if (ph = c.issue["per_hour"])
          used = @windows["*|#{cur}|#{hour}"].to_i
          allowed = [allowed, ph - used].min
        end
        if (max = c.issue["max_supply"])
          allowed = [allowed, max - supply(cur)["circulating"]].min
        end
        [allowed, 0].max
      end

      def note_issued(source, cur, amount)
        hour = (now / 3600).floor
        # Only this hour's and the last are ever read: older ones go as
        # soon as the hour turns (every unit copies this hash).
        if @windows_hour != hour
          @windows.delete_if { |k, _| k.split("|").last.to_i < hour - 1 }
          @windows_hour = hour
        end
        ["#{source}|#{cur}|#{hour}", "*|#{cur}|#{hour}"].each { |k| @windows[k] = @windows[k].to_i + amount }
      end

      # -- reports ------------------------------------------------------------------

      def supply(cur)
        cur = cur.to_s
        issued = -balance(ISSUER, cur)
        destroyed = balance(SINK, cur)
        reserved = 0
        stored = 0
        @accounts.each_value do |a|
          reserved += a["held"][cur].to_i
          case a["kind"]
          when "escrow" then reserved += a["bal"][cur].to_i
          when "personal", "joint", "business", "merchant", "treasury" then stored += a["bal"][cur].to_i
          end
        end
        { "issued" => issued, "destroyed" => destroyed, "circulating" => issued - destroyed, "physical" => balance(CASH, cur),
          "stored" => stored, "reserved" => reserved,
          "transactions" => @volume.dig(cur, "tx").to_i, "volume" => @volume.dig(cur, "moved").to_i }
      end

      def currencies_in_use
        out = {}
        @accounts.each_value { |a| a["bal"].each_key { |c| out[c] = true } }
        out.keys.sort
      end

      # Checks every invariant; returns a list of problems (empty: sound).
      def audit
        problems = []
        sums = Hash.new(0)
        held_total = Hash.new(0)
        @accounts.each do |id, a|
          a["bal"].each do |c, n|
            sums[c] += n
            problems << "#{id}: #{c} balance #{n} below zero" if n.negative? && id != ISSUER
            problems << "#{id}: #{c} balance #{n} above the maximum" if n > MAX_AMOUNT
          end
          from_holds = Hash.new(0)
          a["holds"].each_value { |h| from_holds[h["cur"]] += h["amount"].to_i }
          (from_holds.keys | a["held"].keys).each do |c|
            problems << "#{id}: #{c} held #{a['held'][c].to_i} but holds total #{from_holds[c]}" if a["held"][c].to_i != from_holds[c]
            problems << "#{id}: #{c} held #{a['held'][c].to_i} above balance #{a['bal'][c].to_i}" if a["held"][c].to_i > a["bal"][c].to_i
            held_total[c] += a["held"][c].to_i
          end
        end
        sums.each { |c, s| problems << "#{c}: balances sum to #{s}, not 0 (money created or lost outside the ledger)" unless s.zero? }
        @current.each do |tx|
          s = Hash.new(0)
          Array(tx["legs"]).each { |_, c, d| s[c] += d }
          bad = s.reject { |_, x| x.zero? }
          problems << "#{tx['id']}: unbalanced (#{bad})" unless bad.empty?
        end
        problems
      end

      # -- persistence --------------------------------------------------------------

      def shard_of(id) = Zlib.crc32(id.to_s) % SHARDS
      SHARD_PATHS = Array.new(SHARDS) { |n| format("#{ACCOUNT_DIR}/%02x.json", n).freeze }.freeze
      def shard_path(n) = SHARD_PATHS[n]

      # Account ids by shard, kept until the set of accounts changes (saving
      # a shard doesn't hash every account again).
      def shard_ids(n)
        @shard_ids ||= @accounts.keys.group_by { |id| shard_of(id) }
        @shard_ids[n] || []
      end

      def accounts_changed! = @shard_ids = nil
      def segment_path(n) = format("#{HISTORY_DIR}/seg-%08d.json", n)
      def archive_path(n) = format("#{ARCHIVE_DIR}/seg-%08d.json", n)

      def dirty(id)
        n = shard_of(id)
        world.queue_write(shard_path(n), -> { shard_doc(n) })
      end

      def shard_doc(n)
        { "format" => FORMAT, "accounts" => shard_ids(n).filter_map { |id| (a = @accounts[id]) && [id, a] }.to_h }
      end

      def dirty_meta = world.queue_write(META, -> { meta_doc })

      def meta_doc
        { "format" => FORMAT, "seq" => @seq, "segment" => @segment, "volume" => @volume, "windows" => @windows,
          "currencies" => currencies_in_use.to_h { |c| [c, supply(c)] } }
      end

      # Everything, now (a full save, e.g. before a copyover or shutdown).
      def save_all!
        SHARDS.times { |n| world.queue_write(shard_path(n), -> { shard_doc(n) }) }
        dirty_meta
        queue_segment
      end

      private

      def normalize_legs(legs)
        merged = {}
        Array(legs).each do |id, c, d|
          raise ValidationError, "bad transaction leg #{[id, c, d].inspect}" unless id && c && d.is_a?(Integer)
          raise ValidationError, "amount too large" if d.abs > MAX_AMOUNT

          k = [id.to_s, c.to_s]
          merged[k] = merged[k].to_i + d
        end
        merged.reject { |_, d| d.zero? }.map { |(id, c), d| [id, c, d] }
      end

      def check_holds(holds)
        out = {}
        (holds || {}).each do |id, hids|
          a = account!(id)
          Array(hids).each do |hid|
            raise ValidationError, "hold #{hid} on #{id} is gone (cancelled or used)" unless a["holds"].key?(hid.to_s)

            (out[id.to_s] ||= []) << hid.to_s
          end
        end
        out
      end

      def check_legs(legs, consumed, force)
        freed = Hash.new(0)
        consumed.each do |id, hids|
          hids.each { |hid| h = @accounts[id]["holds"][hid]; freed[[id, h["cur"]]] += h["amount"] }
        end
        legs.each do |id, c, d|
          a = @accounts[id]
          cur = @system.currency(c)
          if a.nil?
            raise ValidationError, "No account #{id}." unless auto_openable?(id)

            raise ValidationError, "Not enough money." if d.negative?
            next
          end
          if a["frozen"] && !force && (d.negative? || a["frozen"]["credits"] == false)
            raise ValidationError, "#{a['name'] || 'That account'} is frozen#{": #{a['frozen']['reason']}" unless a['frozen']['reason'].to_s.empty?}."
          end
          next if id == ISSUER

          n = a["bal"][c].to_i + d
          if d.negative?
            avail = a["bal"][c].to_i - a["held"][c].to_i + freed[[id, c]]
            raise ValidationError, "Not enough money (#{@system.fmt(c, [avail, 0].max)} available, #{@system.fmt(c, -d)} needed)." if avail + d < 0
          end
          raise ValidationError, "That would be more #{cur.plural} than #{a['name'] || id} may hold." if n > cur.max_balance && !SYSTEM.include?(id)
        end
      end

      def auto_openable?(id) = id.start_with?("w:", "t:", "sys:")

      def auto_open(id)
        kind = if id.start_with?("w:") then "wallet"
               elsif id.start_with?("t:") then "treasury"
               else "system"
               end
        owner = id.start_with?("w:") ? id.delete_prefix("w:") : nil
        open(id, kind: kind, owner: owner, name: id.start_with?("t:") ? id.delete_prefix("t:").tr("_", " ") : nil)
      end

      # Keeps a copy of an account before its first change in a unit.
      def touch(a)
        return unless @unit

        copy = nil
        frames.each do |f|
          next if f[:new].include?(a["id"]) || f[:saved].key?(a["id"])

          f[:saved][a["id"]] = (copy ||= Ledger.dcopy(a)) # (copies are only read back: one serves every frame)
        end
      end

      # A deep copy of JSON-shaped data (accounts are): five times faster
      # than Marshal for a typical account, and every unit copies a few.
      def self.dcopy(v)
        case v
        when Hash then v.to_h { |k, x| [k, dcopy(x)] }
        when Array then v.empty? || !(v.first.is_a?(Hash) || v.first.is_a?(Array)) ? v.dup : v.map { |x| dcopy(x) }
        else v
        end
      end

      # Puts `copy` (a deep copy made earlier) back into `target` in place:
      # nested hashes that exist in both keep their identity (a loan record
      # held by a caller is restored, not replaced by a copy).
      def self.restore_into(target, copy)
        target.each_key.to_a.each { |k| target.delete(k) unless copy.key?(k) }
        copy.each do |k, v|
          if v.is_a?(Hash) && target[k].is_a?(Hash) && !target[k].equal?(v)
            restore_into(target[k], v)
          else
            target[k] = v
          end
        end
        target
      end

      def begin_change = nil

      # `fresh`: a savepoint's copies may be the outer unit's too, so it
      # puts back copies of them (the outer unit's must stay as they were).
      def rollback(u, fresh: false)
        u[:saved].each do |id, copy|
          copy = Ledger.dcopy(copy) if fresh
          unless @accounts.key?(id) # (closed in the unit: back in the indexes)
            accounts_changed!
            (@by_owner[copy["owner"]] ||= []) << id if copy["owner"] && !@by_owner[copy["owner"]].to_a.include?(id)
          end
          @accounts[id] = copy
          dirty(id)
        end
        u[:new].each do |id|
          a = @accounts.delete(id)
          accounts_changed!
          if a && a["owner"]
            @by_owner[a["owner"]].delete(id)
            @by_owner.delete(a["owner"]) if @by_owner[a["owner"]].empty?
          end
          dirty(id)
        end
        if u[:segment] == @segment
          @current.slice!(u[:current]..)
        else
          @segment = u[:segment] # (a segment sealed inside the unit: rare; the sealed copy is rewritten)
          @current = Array((read(segment_path(@segment)) || {})["tx"]).first(u[:current])
        end
        u[:ops].each { |op| @ops.delete(op) }
        @seq = u[:seq]
        @volume = u[:volume]
        @windows = u[:windows]
        queue_segment
        dirty_meta
        @stats[:rollbacks] += 1
      end

      def note_op(op, txid, seg)
        @ops[op] = txid
        (@op_segments[seg] ||= []) << op
        frames.each { |f| f[:ops] << op } if @unit
        old = seg - policy("idempotency_segments").to_i - 1
        @op_segments.keys.each do |s|
          next unless s < old

          @op_segments.delete(s).each { |o| @ops.delete(o) }
        end
      end

      def sums_moved(legs)
        legs.each do |id, c, d|
          next unless d.positive? && !SYSTEM.include?(id)

          v = (@volume[c] ||= { "tx" => 0, "moved" => 0 })
          v["moved"] = [v["moved"] + d, MAX_AMOUNT * 1000].min
        end
        legs.map { |_, c, _| c }.uniq.each { |c| (@volume[c] ||= { "tx" => 0, "moved" => 0 })["tx"] += 1 }
      end

      def append(tx)
        @current << tx
        if @current.size >= policy("history_segment").to_i
          seal!
        else
          queue_segment
        end
      end

      def queue_segment
        list = @current
        n = @segment
        world.queue_write(segment_path(n), -> { { "format" => FORMAT, "segment" => n, "tx" => list } })
      end

      # The open segment is full: it is written once more as it stands and a
      # new one begins. Segments beyond the live window go to the archive.
      def seal!
        sealed = @current
        n = @segment
        # (written with the next snapshot, like everything else; held until
        # then as its JSON, a fraction of the memory of the objects)
        world.queue_write(segment_path(n), JSON.generate({ "format" => FORMAT, "segment" => n, "tx" => sealed }))
        @seg_cache[n] = sealed
        @segment += 1
        @current = []
        queue_segment
        old = n - policy("history_segments").to_i
        if old >= 0
          doc = read(segment_path(old))
          if doc
            world.queue_write(archive_path(old), doc)
            world.queue_write(segment_path(old), :delete)
          end
          keep = policy("archive_segments").to_i
          world.queue_write(archive_path(old - keep), :delete) if keep.positive? && old - keep >= 0 && store.exist?(archive_path(old - keep))
        end
        @seg_cache.delete(@seg_cache.keys.min) while @seg_cache.size > 8
      end

      def segment_tx(n)
        return @current if n == @segment
        return @seg_cache[n] if @seg_cache.key?(n)

        doc = read(segment_path(n)) || read(archive_path(n))
        list = Array(doc && doc["tx"])
        @seg_cache[n] = list
        @seg_cache.delete(@seg_cache.keys.min) while @seg_cache.size > 8
        list
      end
    end
  end
end
