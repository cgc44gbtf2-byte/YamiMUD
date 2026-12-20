# frozen_string_literal: true

module YamiMUD
  module Gameplay
    # The engine's shops, factions and quests (engine.gameplay). Indexes are
    # rebuilt lazily after definitions change; per-command work is a hash
    # lookup. Disabled with world.gameplay: false (records then stay plain
    # data for content packs, as before 0.8).
    class System
      attr_reader :engine, :commerce, :factions, :quests, :economy, :dialogue

      def initialize(engine)
        @engine = engine
        @commerce = Commerce.new(self)
        @factions = Factions.new(self)
        @quests = Quests.new(self)
        @economy = Economy.new(self)
        @dialogue = Dialogue.new(self)
        @index = nil
        index # builds the indexes and schedules restocking
        engine.events.unsubscribe_owner(:gameplay)
        engine.events.subscribe(:actor_entered, owner: :gameplay) do |ev|
          actor = ev[:actor]
          next unless actor.is_a?(Character) && !actor.quest_log["active"].empty?

          @quests.note(actor, "visit", ev[:room].id)
        end
        # (1.0.11) characters holding opposing branches are reconciled when they come in
        engine.events.subscribe(:character_login, owner: :gameplay) do |ev|
          actor = ev[:character]
          @quests.reconcile_branches!(actor) if actor.is_a?(Character) && !quests_by_branch.empty?
        end
      end

      def default_currency = @engine.economy.default_currency

      # Shops in a room of an economic region (or of one inside it).
      def shops_in_region(region)
        defs = @engine.economy.defs
        index.all("shop").select do |s|
          room = s["room"] && @engine.world.room(s["room"])
          room && defs.region_chain(defs.region_of(room)).include?(region)
        end
      end

      def records_changed!
        @index = nil
        index
      end

      def index
        @index ||= begin
          idx = RecordIndex.new(@engine.world)
          @shops_by_room = Hash.new { |h, k| h[k] = [] }
          @shops_by_keeper = Hash.new { |h, k| h[k] = [] }
          @quests_by_giver = Hash.new { |h, k| h[k] = [] }
          @quests_by_branch = Hash.new { |h, k| h[k] = [] }
          idx.all("shop").each do |s|
            s["room"] ? @shops_by_room[s["room"]] << s : (@shops_by_keeper[s["keeper"]] << s if s["keeper"])
          end
          idx.all("quest").each do |q|
            @quests_by_giver[q["giver"]] << q if q["giver"]
            @quests_by_branch[q["branch"].to_s] << q unless q["branch"].to_s.empty?
          end
          [@shops_by_room, @shops_by_keeper, @quests_by_giver, @quests_by_branch].each { |h| h.default_proc = nil }
          @index = idx
          @economy&.schedule_all(idx.all("shop"))
          idx
        end
      end

      def shops_by_room = index && @shops_by_room
      def shops_by_keeper = index && @shops_by_keeper
      def quests_by_giver = index && @quests_by_giver
      def quests_by_branch = index && @quests_by_branch

      def stop = @engine.events.unsubscribe_owner(:gameplay)
    end
  end
end
