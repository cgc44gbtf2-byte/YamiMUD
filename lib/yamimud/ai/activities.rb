# frozen_string_literal: true

module YamiMUD
  module AI
    # What an NPC can decide to do. Each activity scores itself for the
    # current situation (0 = impossible), names where it happens, and
    # performs on arrival, returning how long (game minutes) the NPC stays
    # busy. `finish` runs when that time is up (before the next decision).
    #
    # Content packs add activities with the same shape:
    #
    #   activity :fish do
    #     score { |ctx| ctx.trait(:patience) * 0.8 }
    #     target { |ctx| ctx.known_room("place:pier") }
    #     perform { |ctx| ctx.emote("casts a line."); 90 }   # game minutes
    #     finish { |ctx, hours| ctx.satisfy(:purpose, 10 * hours) }
    #   end
    class Activity
      attr_reader :id

      def initialize(id) = (@id = id.to_s)
      def score(_ctx) = 0.0
      def target(_ctx) = nil
      def perform(_ctx) = 30
      def finish(_ctx, _game_hours) = nil
    end

    # An activity defined by a content pack (hooks get the Context).
    class ContentActivity < Activity
      def initialize(defn)
        super(defn.id)
        @defn = defn
      end

      def score(ctx) = (@defn.hook?(:score) ? @defn.call(:score, ctx) : (@defn[:base_score] || 0.1)).to_f
      def target(ctx) = @defn.hook?(:target) ? @defn.call(:target, ctx) : nil
      def perform(ctx) = @defn.hook?(:perform) ? @defn.call(:perform, ctx) : (@defn[:duration] || 30)
      def finish(ctx, hours) = @defn.hook?(:finish) ? @defn.call(:finish, ctx, hours) : nil
    end

    module Activities
      # Low needs matter more than linearly: 0 when satisfied, 1 when empty.
      def self.lack(ctx, need) = ((100.0 - ctx.need(need)) / 100.0)**2

      class Sleep < Activity
        def score(ctx)
          return 0.0 if ctx.need(:energy) > 85 && !ctx.scheduled?(id)

          Activities.lack(ctx, :energy) * 2.0 * (ctx.phase == "night" ? 1.6 : 0.6)
        end

        def target(ctx) = ctx.mind.home
        def perform(ctx)
          ctx.npc.set_flag("sleeping")
          ctx.emote("settles down to sleep.")
          (((100 - ctx.need(:energy)) / 25.0) * 60).clamp(30, 600)
        end

        def finish(ctx, hours)
          ctx.npc.clear_flag("sleeping")
          ctx.satisfy(:energy, 25 * hours)
        end
      end

      class Eat < Activity
        def score(ctx)
          return 0.0 if ctx.need(:hunger) > 80
          return 0.0 unless ctx.food_in_hand || ctx.mind.home || ctx.food_shop

          Activities.lack(ctx, :hunger) * 2.2
        end

        def target(ctx)
          return nil if ctx.food_in_hand

          ctx.food_shop&.dig(1) || ctx.mind.home
        end

        def perform(ctx)
          if (item = ctx.food_in_hand || ctx.buy_food)
            ctx.emote("eats #{item.name}.")
            ctx.world.destroy(item)
            ctx.satisfy(:hunger, 70)
          elsif ctx.room_id == ctx.mind.home
            ctx.satisfy(:hunger, 50) # a meal at home
          end
          30
        end
      end

      class Work < Activity
        def score(ctx)
          return 0.0 unless ctx.mind.work || ctx.occupation
          return 0.0 if ctx.need(:energy) < 15

          on = ctx.work_hours?
          ctx.trait(:diligence) * (on ? 1.3 : 0.12) * (0.5 + ((100 - ctx.need(:purpose)) / 100.0))
        end

        def target(ctx) = ctx.mind.work
        def perform(ctx)
          ctx.occupation_hook(:work)
          120
        end

        def finish(ctx, hours)
          ctx.satisfy(:purpose, 20 * hours)
          wage = ctx.spec["wage"] || ctx.occupation&.[](:wage)
          if wage.to_f.positive?
            ctx.engine.economy.issue(to: ctx.npc, cur: ctx.currency, amount: (wage.to_f * hours).round, source: "wage", type: "wage")
          end
        end
      end

      class Travel < Activity
        # Heading home at the end of the day.
        def score(ctx)
          home = ctx.mind.home
          return 0.0 if home.nil? || ctx.room_id == home

          %w[dusk night].include?(ctx.phase) ? 0.35 + (ctx.trait(:caution) * 0.2) : 0.03
        end

        def target(ctx) = ctx.mind.home
        def perform(_ctx) = 15
      end

      class Trade < Activity
        def score(ctx)
          return 0.0 if ctx.sellables.empty? || ctx.selling_shop.nil?

          0.4 + (ctx.trait(:greed) * 0.8)
        end

        def target(ctx) = ctx.selling_shop&.dig(1)

        def perform(ctx)
          sold = ctx.sell_all
          ctx.emote("sells #{sold} item#{'s' if sold != 1}.") if sold.positive?
          20
        end
      end

      class Socialize < Activity
        def score(ctx)
          return 0.0 if ctx.need(:social) > 90

          ctx.trait(:sociability) * Activities.lack(ctx, :social) * 1.6 + (ctx.company.empty? ? 0 : 0.05)
        end

        def target(ctx)
          return nil unless ctx.company.empty?

          ctx.friend_room || ctx.mind.market
        end

        def perform(ctx)
          partners = ctx.company.first(3)
          partners.each { |other| ctx.chat_with(other) }
          ctx.satisfy(:social, partners.empty? ? 5 : 15 + (10 * partners.size))
          30
        end
      end

      class Investigate < Activity
        def score(ctx)
          m = ctx.curious_about
          return 0.0 unless m

          ctx.trait(:curiosity) * (m["v"].to_f / 10.0) * 1.5 * (ctx.danger_at(m["r"]).positive? ? ctx.trait(:courage) : 1.0)
        end

        def target(ctx) = ctx.curious_about&.dig("r")

        def perform(ctx)
          m = ctx.curious_about
          ctx.mind.state["mem"].delete(m) if m
          ctx.perceive_room
          ctx.satisfy(:curiosity, 35)
          ctx.emote("looks around carefully.")
          15
        end
      end

      class Gather < Activity
        def score(ctx)
          return 0.0 if Array(ctx.spec["gather"]).empty? || ctx.npc.items.size >= 10 || ctx.gather_node.nil?

          ((ctx.trait(:diligence) * 0.5) + (ctx.trait(:greed) * 0.5)) * (0.4 + ((100 - ctx.need(:purpose)) / 150.0))
        end

        def target(ctx) = ctx.gather_node&.dig(1)

        def perform(ctx)
          got = ctx.harvest_here
          ctx.satisfy(:purpose, got ? 15 : 0)
          got ? 30 : 5
        end
      end

      class Flee < Activity
        def score(ctx)
          level = ctx.danger_at(ctx.room_id)
          return 0.0 if level.zero? && ctx.need(:safety) > 60

          ((level * 1.5) + Activities.lack(ctx, :safety)) * (1.2 - (ctx.trait(:courage) * 0.7)) * 2
        end

        def target(ctx) = ctx.safe_room

        def perform(ctx)
          if (from = ctx.mind.state.delete("fled"))
            ctx.mind.learn!("danger:#{from}", room: from, now: ctx.now)
            ctx.mind.remember("fled", from, now: ctx.now, room: from, salience: 8)
          end
          ctx.satisfy(:safety, 50)
          10
        end
      end

      class Wander < Activity
        def score(ctx) = 0.06 + (ctx.trait(:curiosity) * Activities.lack(ctx, :curiosity) * 0.5)
        def target(ctx) = ctx.random_neighbour

        def perform(ctx)
          ctx.perceive_room
          ctx.satisfy(:curiosity, 10)
          10
        end
      end

      BUILTIN = {
        "sleep" => Sleep, "eat" => Eat, "work" => Work, "travel" => Travel, "trade" => Trade,
        "socialize" => Socialize, "investigate" => Investigate, "gather" => Gather, "flee" => Flee, "wander" => Wander
      }.transform_values { |k| k.new(k.name.split("::").last.downcase) }.freeze
    end
  end
end
