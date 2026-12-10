# frozen_string_literal: true

module YamiMUD
  module Economy
    # Items held in escrow, and what players have to collect
    # (engine.economy.vault).
    #
    # An item in escrow (a marketplace listing, a contract, goods waiting
    # for their buyer) is moved into a room of the "escrow" area (no exits,
    # no way in) and reserved there ("rsv": "vt-<ref>"), so no player and no
    # other system can move, use or destroy it: only the vault releases it.
    # The vault's record of whose it is and why is saved with the snapshot
    # (data/economy/vault.json), in the same transaction as the items
    # themselves and the ledger, so escrow survives crashes and copyovers.
    #
    # Collections: what a player has coming at a place (a marketplace, a
    # shop, the contract board) while away or when the place delivers that
    # way: items in escrow (ref "c:<place>:<character id>") and money in a
    # ledger account of the same id. 'collect' hands them over wherever the
    # place can be reached; places that deliver automatically do so as soon
    # as the player is in the world.
    class Vault
      AREA = "escrow"
      FILE = "economy/vault.json"

      attr_reader :records

      def initialize(system)
        @s = system
        @records = {} # item id => { "ref", "owner", "at", "note" }
        @loaded = false
      end

      def world = @s.world
      def gear = @s.gear

      def load!
        return if @loaded

        doc = world.pending_document(FILE)
        doc = nil if doc == :deleted
        doc ||= @s.engine.store.read_json(FILE) || {}
        @records = (doc["items"] || {}).select { |_, v| v.is_a?(Hash) }
        @loaded = true
      end

      def save! = world.queue_write(FILE, -> { { "format" => 1, "items" => @records } })

      def room(key = "store")
        id = "#{AREA}:#{key}"
        r = world.room(id)
        return r if r

        area = world.areas[AREA] || world.create_area(AREA, "Escrow")
        area.flags << "system" if area.flags.respond_to?(:<<) && !area.flags.include?("system")
        r = world.create_room(area, key, "Escrow (#{key})", description: "Goods held in escrow.")
        r.set_flag("vault")
        r.set_attr("indoors", true)
        r
      end

      def rsv(ref) = "vt-#{ref}"

      # Puts an item in escrow for `ref`, on behalf of `owner` (a character id).
      def put(item, ref:, owner: nil, note: nil)
        raise ValidationError, "#{item.name} is already in use." if Gear::ItemData.reserved(item)
        raise ValidationError, "You must remove #{item.name} first." if Gear::ItemData.worn?(item)
        raise ValidationError, "Empty #{item.name} first." if item.respond_to?(:contents) && !item.contents.empty?

        from = item.location
        @s.on_rollback do # (the unit failed: back where it was)
          next unless item.world && @records.delete(item.id)

          Gear::ItemData.change(item) { |g| g.delete("rsv") }
          world.transfer(item, from, reason: :admin) if from&.world || from.is_a?(Room)
          save!
        end
        world.transfer(item, room, reason: :admin)
        Gear::ItemData.change(item) { |g| g["rsv"] = rsv(ref) }
        @records[item.id] = { "ref" => ref.to_s, "owner" => owner, "at" => @s.wall_now.round, "note" => note }.compact
        save!
        item
      end

      # An item made straight into escrow (a shop's special order).
      def put_spawned(item, ref:, owner: nil)
        @s.on_rollback { @records.delete(item.id) && save! }
        Gear::ItemData.change(item) { |g| g["rsv"] = rsv(ref) }
        @records[item.id] = { "ref" => ref.to_s, "owner" => owner, "at" => @s.wall_now.round }.compact
        save!
        item
      end

      def held?(item) = @records.key?(item.id)

      # Splits `n` off an escrowed stack (a partial sale): the part comes
      # out unreserved and unrecorded, ready to release; the rest stays.
      def split(item, n)
        mark = Gear::ItemData.reserved(item)
        Gear::ItemData.change(item) { |g| g.delete("rsv") }
        part = gear.split_stack(item, n)
        Gear::ItemData.change(part) { |g| g.delete("rsv") }
        if @s.in_unit?
          # The part joins no stack until the unit succeeds (taken out to a
          # holder of the same goods, it would merge away, and a failed unit
          # could no longer put it back).
          part.instance_variable_set(:@merge_later, true)
          @s.after_commit do
            part.remove_instance_variable(:@merge_later) if part.instance_variable_defined?(:@merge_later)
            holder = part.location
            gear.merge_stack(holder, part) if part.world && holder.respond_to?(:items) && gear.enabled? && gear.gear?(part) && gear.view(part).stackable
          end
        end
        @s.on_rollback do # (the unit failed: the part joins its stack in escrow again)
          part.remove_instance_variable(:@merge_later) if part.instance_variable_defined?(:@merge_later)
          next unless part.world && item.world

          q = Gear::ItemData.qty(part)
          world.destroy(part)
          gear.change_item(item) { |g| g["n"] = Gear::ItemData.qty(item) + q }
        end
        part
      ensure
        Gear::ItemData.change(item) { |g| g["rsv"] = mark } if mark
      end
      def ref_of(item) = @records.dig(item.id, "ref")

      # The live items held for `ref`.
      def items(ref)
        ref = ref.to_s
        @records.filter_map { |id, r| r["ref"] == ref ? world.find(id) : nil }
      end

      # Re-files an item under another ref (goods sold: now the buyer's to collect).
      def refile(item, ref, owner: nil)
        r = @records[item.id] or raise ValidationError, "#{item.name} isn't in escrow."
        before = r.dup
        @s.on_rollback do
          @records[item.id] = before
          Gear::ItemData.change(item) { |g| g["rsv"] = rsv(before["ref"]) } if item.world
          save!
        end
        r["ref"] = ref.to_s
        r["owner"] = owner if owner
        Gear::ItemData.change(item) { |g| g["rsv"] = rsv(ref) }
        save!
      end

      # Releases an item from escrow to `to` (an actor or a room).
      def release(item, to)
        record = @records.delete(item.id)
        mark = Gear::ItemData.reserved(item)
        Gear::ItemData.change(item) { |g| g.delete("rsv") }
        stackable = to.respond_to?(:items) && gear.enabled? && gear.gear?(item) && gear.view(item).stackable
        if @s.in_unit?
          # Joined to a stack only once the unit succeeds; if it fails, back into escrow.
          item.instance_variable_set(:@merge_later, true) if stackable
          @s.on_rollback do
            item.remove_instance_variable(:@merge_later) if item.instance_variable_defined?(:@merge_later)
            next unless item.world && record

            world.transfer(item, room, reason: :admin)
            Gear::ItemData.change(item) { |g| g["rsv"] = mark } if mark
            @records[item.id] = record
            save!
          end
          @s.unit_merge(to, item) if stackable
        end
        world.transfer(item, to, reason: :admin) # (out of a unit, the gear hook joins it to a stack there)
        gear.merge_stack(to, item) if item.world && stackable && !@s.in_unit?
        save!
        item
      end

      # -- collections -------------------------------------------------------------------------------

      def collection_ref(place, char_id) = "c:#{place}:#{char_id}"

      def collection_account(place, char_id)
        id = collection_ref(place, char_id)
        @s.ledger.open(id, kind: "escrow", owner: char_id, name: "to collect at #{place}") unless @s.ledger.exist?(id)
        id
      end

      # Something is due to a character at a place: delivered now when the
      # place delivers automatically and they are in the world, else kept
      # for them to collect. `items` are already in escrow; `money` is
      # [[from (holder), cur, amount, meta]].
      def deliver(place, char_id, items: [], money: [], auto: false, note: nil)
        char = auto && @s.online(char_id)
        ref = collection_ref(place, char_id)
        money.each do |from, cur, amount, meta|
          next unless amount.positive?

          to = char || collection_account(place, char_id)
          @s.pay(from: from, to: to, cur: cur, amount: amount, type: "settlement", fee: false, meta: (meta || {}).merge("place" => place))
        end
        items.each { |i| char ? release(i, char) : refile(i, ref, owner: char_id) }
        return char if char || (items.empty? && money.all? { |_, _, n, _| n.zero? })

        text = "#{note || 'Something'} is waiting for you to collect (#{place_name(place)})."
        if (online = @s.online(char_id))
          @s.tell_char(online, "{yellow}#{text}{x}")
          @s.notice(online, text)
        else
          @s.ledger.notify(@s.wallet_id_for(char_id), text)
        end
        nil
      end

      def place_name(place)
        kind, id = place.to_s.split(":", 2)
        case kind
        when "market" then @s.defs.market(id)&.name || @s.markets.market(place)&.name || id
        when "shop" then @s.engine.gameplay&.index&.get("shop", id)&.name || id
        when "contract" then "the contract board"
        when "dest" then @s.world.room(id)&.name || id
        when "business" then @s.businesses.get(id)&.[]("name") || id
        else place
        end
      end

      # Every place a character has something waiting: { place => { items:, money: } }.
      def pending(char)
        out = Hash.new { |h, k| h[k] = { items: [], money: {} } }
        prefix = "c:"
        suffix = ":#{char.id}"
        @records.each do |id, r|
          ref = r["ref"]
          next unless ref.start_with?(prefix) && ref.end_with?(suffix)

          item = world.find(id) or next
          out[ref[2...-suffix.size]][:items] << item
        end
        @s.ledger.owned_by(char.id).each do |a|
          next unless a["id"].start_with?(prefix) && a["id"].end_with?(suffix) && a["kind"] == "escrow"

          a["bal"].each { |cur, n| out[a["id"][2...-suffix.size]][:money][cur] = n if n.positive? }
        end
        out.reject { |_, v| v[:items].empty? && v[:money].empty? }
      end

      # Hands over what's waiting at the places `reachable` allows. Returns
      # [[place, items, money]].
      def collect!(char, &reachable)
        got = []
        pending(char).each do |place, what|
          next if reachable && !reachable.call(place)

          what[:items].each { |i| release(i, char) }
          acct = collection_ref(place, char.id)
          what[:money].each do |cur, n|
            @s.pay(from: acct, to: char, cur: cur, amount: n, type: "settlement", fee: false, meta: { "place" => place, "collected" => true })
          end
          @s.ledger.close(acct) if @s.ledger.exist?(acct) && @s.ledger.balances(acct).values.all?(&:zero?)
          got << [place, what[:items], what[:money]]
        end
        got
      end

      # Escrowed items whose purpose is gone (no listing, contract or
      # collection refers to them): reported by 'ledger orphans'.
      def orphans
        @records.filter_map do |id, r|
          item = world.find(id)
          next "#{id}: in escrow for #{r['ref']} but no longer exists" unless item
          next if r["ref"].start_with?("c:")
          next if @s.escrow_live?(r["ref"])

          "#{item.name} (#{id}): in escrow for #{r['ref']}, which is gone"
        end
      end
    end
  end
end
