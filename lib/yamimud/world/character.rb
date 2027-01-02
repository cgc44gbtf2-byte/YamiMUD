# frozen_string_literal: true

module YamiMUD
  # A player character. Owned by an account, persisted to players/<name>.json
  # together with its inventory. The engine attaches no statistics; content
  # packs keep theirs in `props`.
  class Character < Entity
    include ContainerBehavior
    include Actor
    include Purse

    NAME_PATTERN = /\A[A-Za-z]{3,16}\z/

    attr_accessor :account_name, :room_id, :session, :created_at, :linkdead_task, :reply_to, :leaving
    tracked_attr :last_login

    def settings = @settings.dup.freeze

    def self.kind = "character"

    def self.valid_name?(name) = NAME_PATTERN.match?(name.to_s)

    def self.from_h(h)
      char = new(**base_args(h), account_name: h.fetch("account_name"), room_id: h["room_id"],
                                 settings: h["settings"] || {}, created_at: h["created_at"],
                                 last_login: h["last_login"])
      Array(h["contents"]).each { |ch| char.load_child(Item.from_h(ch)) }
      char.load_exploration(h["explored"], h["discovered"])
      char.load_gameplay(h)
      char.load_stats(h)
      char.load_craft(h)
      char.load_combat(h)
      char.load_aboard(h)
      char.load_appearance(h)
      char
    end

    # -- money, reputation and quests (see Gameplay) -------------------------
    # Plain counters and progress; what they mean is up to the game.

    REPUTATION_LIMIT = 1000

    def reputation = (@reputation ||= {})
    # {"active" => {quest => {"done" => [objective, ...], "since" => iso}},
    #  "completed" => {quest => times}}
    def quest_log = (@quest_log ||= { "active" => {}, "completed" => {} })
    # Dialogue history: {dialogue id => {"seen" => [nodes], "n" => times, "last" => iso, "once" => [...]}}
    def conversations = (@conversations ||= {})

    def load_gameplay(h)
      load_wallet(h["wallet"])
      @reputation = (h["reputation"] || {}).to_h { |k, v| [k.to_s, v.to_i.clamp(-REPUTATION_LIMIT, REPUTATION_LIMIT)] }
      q = h["quests"].is_a?(Hash) ? h["quests"] : {}
      @conversations = h["conversations"].is_a?(Hash) ? h["conversations"] : {}
      @quest_log = { "active" => (q["active"].is_a?(Hash) ? q["active"] : {}),
                     "completed" => (q["completed"].is_a?(Hash) ? q["completed"] : {}).transform_values(&:to_i) }
      @quest_log["last"] = q["last"].select { |_, v| v.is_a?(String) } if q["last"].is_a?(Hash) # (1.0.10: repeatable quests' reset periods)
      @quest_log["branches"] = q["branches"].select { |_, v| v.is_a?(Hash) } if q["branches"].is_a?(Hash) # (1.0.11: branch choices)
      @quest_log["suspended"] = q["suspended"] if q["suspended"].is_a?(Hash) # (1.0.11: reconciled conflicting quests)
    end

    def standing(faction) = reputation[faction.to_s].to_i

    def adjust_reputation(faction, amount)
      faction = faction.to_s
      now = (standing(faction) + amount.to_i).clamp(-REPUTATION_LIMIT, REPUTATION_LIMIT)
      now.zero? ? reputation.delete(faction) : reputation[faction] = now
      world&.mark_dirty(self)
      now
    end

    # Puts every standing back as it was (a change that failed half way).
    def restore_reputation(was)
      @reputation = was.dup
      world&.mark_dirty(self)
    end

    def quests_changed! = world&.mark_dirty(self)

    # Exploration history (rooms visited) and discovered secret exits
    # ("room_id>direction"), saved with the character. Used by maps and by
    # secret exits.
    def explored = (@explored ||= Set.new)
    def discovered = (@discovered ||= Set.new)
    def explored?(room_id) = explored.include?(room_id)
    def discovered?(room_id, direction) = discovered.include?("#{room_id}>#{direction}")

    def load_exploration(rooms, exits)
      @explored = Set.new(Array(rooms).map(&:to_s))
      @discovered = Set.new(Array(exits).map(&:to_s))
    end

    def explore!(room_id)
      return false if explored.include?(room_id)

      explored << room_id
      @first_seen = room_id
      world&.mark_dirty(self, soft: true)
      true
    end

    # Is this the room they were last in for the first time? (asked once)
    def first_time?(room_id)
      return false unless @first_seen == room_id

      @first_seen = nil
      true
    end

    def discover!(room_id, direction)
      key = "#{room_id}>#{direction}"
      return false if discovered.include?(key)

      discovered << key
      world&.mark_dirty(self)
      true
    end

    def initialize(account_name:, room_id: nil, settings: {}, created_at: nil, last_login: nil, **kw)
      kw[:keywords] ||= [kw[:name].to_s.downcase]
      super(**kw)
      @account_name = account_name
      @room_id = room_id
      @settings = (settings || {}).to_h { |k, v| [k.to_s, Props.stored(v)] }
      @created_at = created_at || Time.now.utc.iso8601
      @last_login = last_login
    end

    def can_hold?(entity) = entity.is_a?(Item)
    def online? = !session.nil?
    def linkdead? = session.nil? && !world.nil?
    def send_text(message)
      return (@deferred_text << message) && nil if @deferred_text
      s = session or return
      message = world.appearance.resolve(message, self) if message.is_a?(String) && message.include?(Appearance::MARK_OPEN) && world&.appearance
      s.send_line(message)
    end

    # What they are told inside the block is of one kind (Session#tagged).
    def tagged(tag, &) = session.respond_to?(:tagged) ? session.tagged(tag, &) : yield

    # Does their client sort lines by what they are about?
    def line_labels? = session.respond_to?(:line_labels?) && session.line_labels?

    # Are they playing in the web client (WebUI::System)?
    def web_client? = session.respond_to?(:web_ui) && !session.web_ui.nil?

    # Text sent to this character inside the block is held back
    # and returned, in order, instead of being shown (a game shows it
    # later, after something more important). Nested calls share the hold.
    def deferring_text
      if @deferred_text
        yield
        return []
      end
      @deferred_text = []
      ok = false
      begin
        yield
        ok = true
      ensure
        held = @deferred_text
        @deferred_text = nil
        held.each { |m| send_text(m) } unless ok # (nothing is lost if the block fails)
      end
      held
    end

    def setting(key, default = nil)
      v = @settings[key.to_s]
      v.nil? ? default : v
    end

    def set_setting(key, value)
      @settings[key.to_s] = Props.stored(value)
      touch!
    end

    def to_h
      super.merge("account_name" => account_name, "room_id" => room&.id || room_id, "settings" => @settings,
                  "created_at" => created_at, "last_login" => last_login, "contents" => items_to_h,
                  "explored" => explored.to_a.sort, "discovered" => discovered.to_a.sort)
        .merge(gameplay_h)
    end

    def gameplay_h
      h = {}
      h["wallet"] = legacy_wallet if legacy_wallet && !legacy_wallet.empty? # (not yet in a ledger)
      h["reputation"] = reputation unless reputation.empty?
      h["quests"] = quest_log unless quest_log["active"].empty? && quest_log["completed"].empty? && quest_log["branches"].to_h.empty?
      h["conversations"] = conversations unless conversations.empty?
      h["crafting"] = craft_h if craft_data?
      h["combat"] = combat_h if combat_data?
      h["aboard"] = aboard if aboard
      h["appearance"] = appearance_h if appearance_data?
      h
    end
  end
end
