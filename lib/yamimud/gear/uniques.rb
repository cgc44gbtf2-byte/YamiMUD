# frozen_string_literal: true

module YamiMUD
  module Gear
    # World-unique items (`unique: "world"`): a persistent registry of every
    # instance that exists anywhere, including the inventories of players
    # who are not in the game, embedded components and socketed
    # attachments. It is saved in its own file (gear/unique.json), written
    # in the same tick as the change, so it is durable before the item
    # itself is: a crash can at worst leave a claim for an item that was
    # lost (staff: `gear unique <proto> release`), never two items.
    #
    # Every creation path goes through World#spawn, whose spawn guard asks
    # the registry first, so resets, quests, dialogue, shops, crafting,
    # loot, scripts and staff all obey it.
    module Uniques
      UNIQUE_FILE = "gear/unique.json"

      def unique_world?(proto_ref)
        proto = proto_ref.is_a?(Prototype) ? proto_ref : world.prototype(proto_ref)
        proto&.data&.dig("gear", "unique") == "world"
      end

      # {proto id => [item ids]}
      def uniques
        load_uniques unless @uniques
        @uniques
      end

      def unique_exists?(proto) = !uniques.fetch(proto.to_s, EMPTY_LIST).empty?
      EMPTY_LIST = [].freeze

      def unique_holders(proto) = uniques.fetch(proto.to_s, EMPTY_LIST).dup

      # World#spawn_guard: refuses a second instance of a world-unique item.
      def spawn_guard(proto, qty)
        return unless proto && unique_world?(proto)

        name = proto.data["name"] || proto.id
        raise ValidationError, "#{name} is one of a kind and already exists." if unique_exists?(proto.id)
        raise ValidationError, "#{name} is one of a kind." if qty.to_i > 1
      end

      def claim_unique(item)
        return unless item.is_a?(Item) && item.proto_id && unique_world?(item.proto_id)

        list = (uniques[item.proto_id] ||= [])
        return if list.include?(item.id)

        list << item.id
        save_uniques
      end

      def release_unique(proto, id)
        list = uniques[proto.to_s] or return
        return unless list.delete(id)

        uniques.delete(proto.to_s) if list.empty?
        save_uniques
      end

      # Staff: forget every claim on a prototype (a lost item).
      def release_all_uniques(proto)
        had = uniques.delete(proto.to_s)
        save_uniques if had
        had || []
      end

      # An item, or a whole subtree, left the world for good: every
      # world-unique item in it (also inside containers, sockets and
      # components) is released. `@keep_unique` marks a destroy that only
      # embeds the item in another (attach, components).
      def entity_gone(entity)
        return if @keep_unique&.equal?(entity)

        each_unique_in(entity) { |proto, id| release_unique(proto, id) }
      end

      def each_unique_in(entity, &blk)
        if entity.is_a?(Item)
          yield entity.proto_id, entity.id if entity.proto_id && unique_world?(entity.proto_id)
          each_embedded(entity.gear, &blk) if entity.gear
        end
        entity.contents.each { |c| each_unique_in(c, &blk) } if entity.respond_to?(:contents)
      end

      def each_embedded(g, &blk)
        Array(g["sock"]).each { |s| each_unique_hash(s["item"], &blk) if s.is_a?(Hash) }
        (g["comp"] || {}).each_value { |h| each_unique_hash(h, &blk) }
      end

      def each_unique_hash(h, &blk)
        return unless h.is_a?(Hash)

        yield h["proto_id"], h["id"] if h["proto_id"] && unique_world?(h["proto_id"])
        each_embedded(h["gear"], &blk) if h["gear"].is_a?(Hash)
        Array(h["contents"]).each { |c| each_unique_hash(c, &blk) }
      end

      # Destroys an item that becomes part of another (its unique claim stays).
      def embed(item)
        h = item.to_h.except("location")
        @keep_unique = item
        world.destroy(item)
        h
      ensure
        @keep_unique = nil
      end

      # Makes an item again from its embedded copy, under a new id; the
      # claim follows it.
      def materialize(h, into:)
        i = Item.from_h(h.merge("id" => YamiMUD::ID.generate("i")))
        world.register(i)
        i.move_to(into)
        world.mark_dirty(i)
        if i.proto_id && unique_world?(i.proto_id)
          list = (uniques[i.proto_id] ||= [])
          list.delete(h["id"])
          list << i.id
          save_uniques
        end
        i
      end

      # -- persistence -------------------------------------------------------------------

      def load_uniques
        doc = @engine.store.read_json(UNIQUE_FILE) || {}
        @uniques = (doc["items"] || {}).select { |k, v| k.is_a?(String) && v.is_a?(Array) }.transform_values { |v| v.map(&:to_s).uniq }
        @unique_scanned = Array(doc["scanned"]).map(&:to_s)
        scan_new_uniques
      end

      # World-unique prototypes the registry has not seen yet (a new pack, a
      # prototype just made unique): one pass over the world and every
      # player's save file finds their existing instances.
      def scan_new_uniques
        protos = []
        world.areas.each_value { |a| a.prototypes.each_value { |p| protos << p.id if unique_world?(p) } }
        fresh = protos - @unique_scanned
        @unique_scanned = protos
        return save_uniques if fresh.empty? && !@uniques.empty?
        return if fresh.empty?

        want = fresh.to_h { |p| [p, true] }
        found = Hash.new { |h, k| h[k] = [] }
        world.each_entity do |e|
          next unless e.is_a?(Item)

          found[e.proto_id] << e.id if want[e.proto_id]
          each_embedded(e.gear) { |p, id| found[p] << id if want[p] } if e.gear
        end
        @engine.store.list(PlayerStore::DIR).each do |file|
          doc = @engine.store.read_json(file) or next
          Array(doc["contents"]).each { |h| each_unique_hash(h) { |p, id| found[p] << id if want[p] } }
        rescue StandardError => e
          Log.warn("gear: unique scan of #{file}: #{e.message}")
        end
        found.each { |p, ids| @uniques[p] = (Array(@uniques[p]) + ids).uniq }
        Log.info("gear: #{fresh.size} world-unique prototype(s) scanned, #{found.values.sum(&:size)} instance(s) found") unless found.empty?
        save_uniques
      end

      # Written at once (claims are rare), so a claim is durable before the
      # item it covers is saved.
      def save_uniques
        doc = { "format" => 1, "scanned" => @unique_scanned || [], "items" => Gear.deep_copy(@uniques || {}) }
        @engine.store.transaction_async(label: "unique items") { |tx| tx.write_json(UNIQUE_FILE, doc) }
      end
    end
  end
end
