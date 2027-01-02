# frozen_string_literal: true

module YamiMUD
  module Environs
    # What places do to people (mixed into System).
    #
    # Nobody is looked at who is not affected. Whether an exposure applies is
    # asked when something changes: someone enters a room, puts something on or
    # off, the weather or a vehicle's state changes. Only then, and only while
    # one applies or is still wearing off, a character has one task, at
    # environments.interval seconds.
    #
    # An exposure has a level: the seconds one has been exposed (after `delay`),
    # or, with `accumulate`, an amount that grows with its strength and fades
    # again (radiation, poison in the lungs). The highest stage the level has
    # reached is in force: its message, weaker statistics, a combat state,
    # resources spent every so many seconds. `uses` is spent first: one holds
    # one's breath, and the level grows once that is gone.
    #
    # How far it may go is the smaller of the exposure's own severity and the
    # game's: warn (words), penalty (statistics, stamina, breath), damage (the
    # vital resource, never the last point of it), death (combat's own defeat
    # and death rules).
    module Exposure
      Track = Struct.new(:actor, :since, :stage, :beat, :last, :task, :states, :told, keyword_init: true)
      MAX_FACTOR = 10.0

      def severity_of(x)
        a = Schema::SEVERITIES.index(x["severity"] || "damage")
        b = Schema::SEVERITIES.index(config("severity", "death").to_s) || 3
        [a, b].min
      end

      # The exposures a room can have at all, by what never changes there: an
      # ordinary room has none, and that is all that is ever asked about it.
      def candidates(place)
        return @defs.exposures if place.cell # (a compartment changes)

        @candidates[place.room.id] ||= begin
          still = still(place.room)
          moody = world.environment && !still["indoors"] && !still.sealed && world.environment.simulated?(place.room)
          @defs.exposures.select do |x|
            next false unless x["system"].nil? || on?(x["system"])

            fixed = (x["when"] || {}).reject { |k, _| %w[breathing thin inhaled].include?(k) || (moody && %w[temperature wind waves].include?(k)) }
            next false unless conditions_met?(fixed, still)
            next false if (x.data.dig("when", "breathing") == false || x.data.dig("when", "thin")) && always_air?(still)

            m = x["measure"]
            m.nil? || (moody && %w[temperature wind waves].include?(m["attribute"])) || excess(m, still, 0.0).positive?
          end
        end
      end

      def always_air?(place)
        what, share = breath_of(place)
        what == "air" && share * 100 >= policy("oxygen_thin").to_f
      end

      # How far a value is past the limit (protection moves the limit).
      def excess(m, place, protection)
        v = measure(place, m["attribute"]).to_f
        m["below"] ? (m["below"].to_f - protection) - v : v - (m["above"].to_f + protection)
      end

      # How strongly it works on `e` in this place: 0 not at all, 1 as written.
      def strength(e, x, place, breath = nil)
        return 0.0 if x["system"] && !on?(x["system"])

        o = outfit(e)
        return 0.0 if o.immune.include?(x.id)

        breath ||= breathing(e, place)
        return 0.0 if x["when"] && !conditions_met?(x["when"], place, breathing: breath[0])

        f = 1.0
        if (m = x["measure"])
          over = excess(m, place, o.protects[x["protect"]].to_f)
          return 0.0 unless over.positive?

          f = m["per"] ? (over / m["per"].to_f).clamp(0.1, (m["max"] || MAX_FACTOR).to_f) : 1.0
        elsif x["protect"] && o.protects[x["protect"]].positive?
          return 0.0
        end
        f * (1.0 - o.blocks[x["protect"] || x.id])
      end

      def exposures_on(e, place = place_of(e))
        return [] unless place

        list = candidates(place)
        return [] if list.empty?

        breath = breathing(e, place)
        list.filter_map { |x| (f = strength(e, x, place, breath)).positive? ? [x, f] : nil }
      end

      # -- who is being looked after -----------------------------------------------------------------------

      def exposed?(e) = @tracks.key?(e)
      def levels(e) = (l = mine(e)["levels"]).is_a?(Hash) ? l : {}
      def level(e, id) = levels(e)[id.to_s].to_f

      # Present: a player who is here (a link-dead or offline one only with
      # environments.offline), or an NPC these rules are for.
      def present?(e)
        return false unless e.world && e.room && subject?(e)
        return false if e.combat_data? && e.combat_data["def"]

        !e.is_a?(Character) || !e.session.nil? || config("offline", false) == true
      end

      # Something changed for `e`: look whether anything applies now.
      def changed(e)
        return unless active? && e

        outfit_changed(e)
        look(e)
      end

      def look(e)
        return unless active?
        return forget(e) unless present?(e)

        place = place_of(e)
        if place && (!exposures_on(e, place).empty? || fading?(e) || moved_by?(e, place) || breathless?(e, place))
          track = @tracks[e]
          return if track

          @tracks[e] = track = Track.new(actor: e, since: {}, stage: {}, beat: {}, last: clock, states: {}, told: {})
          track.task = @engine.scheduler.every(interval, initial_delay: stagger(interval), owner: e, name: "environment #{e.id}") { YamiMUD.best_effort("environment of #{e.name}") { tick(e) } }
          # (what a place does is felt at once; what it costs comes with time)
          YamiMUD.best_effort("environment of #{e.name}") { tick(e, 0.0) }
        elsif @tracks.key?(e)
          tick(e, 0.0)
        end
        mark(e)
      end

      # They breathe from a tank here: it empties though nothing hurts.
      def breathless?(e, place) = breathing(e, place)[0] == :supply && @defs.exposures.any? { |x| x.data.dig("when", "breathing") == false }
      def fading?(e) = levels(e).any? { |id, v| v.to_f.positive? && (x = @defs.exposure(id)) && x.data.dig("accumulate", "fade").to_f.positive? }

      def interval = [config("interval", 2.0).to_f, 0.25].max

      # Many who fall into the water at the same moment are not all looked
      # after at the same moment: when the first look comes, spread over the
      # interval. (What it does goes by the time that has passed.)
      def stagger(seconds)
        @turn = (@turn + 0.618034) % 1.0
        [seconds * @turn, 0.05].max
      end

      def forget(e)
        t = @tracks.delete(e) or return
        t.task&.cancel!
        t.stage.keys.each { |id| leave_stage(e, t, id, quiet: true) }
        release_hold(e)
        mark(e)
      end

      # -- a moment in a place ------------------------------------------------------------------------------

      def tick(e, given = nil)
        t = @tracks[e] or return
        return forget(e) unless present?(e)

        now = clock
        dt = given || (now - t.last).clamp(0.0, interval * 3)
        t.last = now
        place = place_of(e) or return forget(e)
        breath = breathing(e, place)
        if breath[0] == :supply && dt.positive?
          left = use_air(breath[2], dt)
          warn_air(e, t, breath[2], left)
        end
        list = exposures_on(e, place)
        store = levels(e).dup
        list.each { |x, f| advance(e, t, x, f, dt, store) }
        gone = t.since.keys - list.map { |x, _| x.id }
        gone.each { |id| recede(e, t, id, dt, store) }
        (store.keys - list.map { |x, _| x.id } - gone).each { |id| recede(e, t, id, dt, store) }
        save_levels(e, store)
        return unless @tracks[e].equal?(t) && e.world && present?(e)

        move_by_itself(e, place, dt)
        mark(e)
        return if !list.empty? || breath[0] == :supply || fading?(e) || moved_by?(e, place_of(e))

        forget(e)
      end

      def save_levels(e, store)
        store.reject! { |_, v| v.to_f < 0.05 }
        return if store == levels(e)

        change_mine(e) { |h| store.empty? ? h.delete("levels") : h["levels"] = store.transform_values { |v| v.round(2) } }
      end

      def advance(e, t, x, f, dt, store)
        first = !t.since.key?(x.id)
        t.since[x.id] = clock if first
        t.told.delete("e:#{x.id}") if first
        say(e, x["message"], t, "m:#{x.id}") if first && x["message"]
        publish(:exposure_started, entity: e, exposure: x.id, strength: f.round(2)) if first
        return if clock - t.since[x.id] < x["delay"].to_f

        if dt.positive? && x["uses"] && severity_of(x).positive? && (held = hold(e, x["uses"], f * dt))
          return if held == :enough
        end
        if (a = x["accumulate"])
          store[x.id] = [store[x.id].to_f + (a["rate"] || 1).to_f * f * dt, (a["max"] || 100).to_f].min
          lv = store[x.id]
        else
          t.beat["t:#{x.id}"] = t.beat["t:#{x.id}"].to_f + dt
          lv = t.beat["t:#{x.id}"]
        end
        stage(e, t, x, lv, f, dt)
      end

      # Spends what is spent first (breath). :enough while there was enough.
      def hold(e, uses, seconds)
        rpg = @engine.rpg
        block = rpg.resources? && rpg.block(e) or return nil
        enough = true
        any = false
        uses.each do |res, per|
          next unless block.has_resource?(res)

          any = true
          suspend(e, block, res)
          need = per.to_f * seconds
          got = rpg.consume(e, res, need, partial: true, reason: :environment)
          enough = false if got.to_f < need - 0.001 || rpg.resource_value(e, res).to_f <= 0.001
        end
        any ? (enough ? :enough : :spent) : nil
      end

      # What is being spent does not come back meanwhile, in the moments
      # between two looks either.
      def suspend(e, block, res)
        id = "env_hold_#{res}"
        return if block.modifiers.any? { |m| m.id == id }

        @engine.rpg.apply_modifier(e, nil, reason: :environment, soft: true, id: id, stat: res, target: "regen", op: "override", value: 0, source: "env_hold", persistence: "transient")
      end

      def release_hold(e)
        rpg = @engine.rpg
        return unless e.world && rpg.enabled? && (b = rpg.block(e)) && b.modifiers.any? { |m| m.source == "env_hold" }

        rpg.remove_modifiers(e, source: "env_hold")
      end

      def recede(e, t, id, dt, store)
        x = @defs.exposure(id)
        release_hold(e) if x && x["uses"] && t.since.keys.none? { |o| o != id && @defs.exposure(o)&.[]("uses") }
        if t.since.delete(id)
          say(e, x["ends"], t, "e:#{id}") if x && x["ends"] && t.stage.key?(id)
          t.beat.delete("t:#{id}")
          t.told.delete("m:#{id}")
          publish(:exposure_ended, entity: e, exposure: id)
        end
        fade = x&.data&.dig("accumulate", "fade").to_f
        store[id] = [store[id].to_f - (fade * dt), 0.0].max if store.key?(id) && fade.positive?
        store.delete(id) if x.nil?
        if x && store[id].to_f.positive?
          stage(e, t, x, store[id], 1.0, dt)
        else
          leave_stage(e, t, id)
        end
      end

      def stage(e, t, x, level, f, dt)
        list = Array(x["stages"])
        i = list.rindex { |s| level >= s["at"].to_f }
        return leave_stage(e, t, x.id) if i.nil?

        s = list[i]
        if t.stage[x.id] != i
          up = t.stage[x.id].nil? || i > t.stage[x.id]
          leave_stage(e, t, x.id, quiet: true)
          enter_stage(e, t, x, i, s, up)
        end
        run_stage(e, t, x, s, f, dt)
      end

      def enter_stage(e, t, x, i, s, up)
        t.stage[x.id] = i
        t.beat["s:#{x.id}"] = 0.0
        if up
          say(e, s["message"], t, nil)
          e.room&.broadcast(s["notice"].gsub("$n", e.pn), except: e) if s["notice"]
        end
        publish(:exposure_stage, entity: e, exposure: x.id, stage: i, name: s["name"], level: level(e, x.id))
        return if severity_of(x).zero?

        e.set_flag(s["flag"]) if s["flag"]
        mods(e, x, s)
      end

      def mods(e, x, s)
        rpg = @engine.rpg
        return unless rpg.enabled? && rpg.block(e)

        Array(s["mods"]).each_with_index do |m, i|
          spec = m.transform_keys(&:to_s)
          spec["stat"] = spec.delete("resource") if spec["resource"]
          spec.merge!("source" => "env:#{x.id}", "id" => "env_#{x.id}_#{i}", "persistence" => "transient")
          rpg.apply_modifier(e, nil, reason: :environment, soft: true, **spec.transform_keys(&:to_sym))
        rescue ValidationError => err
          Log.warn("exposure #{x.id}: #{err.message}")
        end
      end

      def leave_stage(e, t, id, quiet: false)
        i = t.stage.delete(id) or return
        x = @defs.exposure(id)
        s = x && Array(x["stages"])[i]
        e.clear_flag(s["flag"]) if s && s["flag"]
        rpg = @engine.rpg
        YamiMUD.best_effort("environment: end of #{id}") { rpg.remove_modifiers(e, source: "env:#{id}") } if e.world && rpg.enabled? && rpg.block(e)
        publish(:exposure_stage, entity: e, exposure: id, stage: nil) unless quiet
      end

      # What a stage takes, every so many seconds.
      def run_stage(e, t, x, s, f, dt)
        how_far = severity_of(x)
        return if how_far.zero? || dt.zero?

        key = "s:#{x.id}"
        t.beat[key] = t.beat[key].to_f + dt
        every = [(s["every"] || 4).to_f, 0.25].max
        n = (t.beat[key] / every).floor
        if n.positive?
          t.beat[key] -= n * every
          say(e, s["message"], t, nil) if s["message"] && s["consume"] && (t.told["r:#{x.id}"] = t.told["r:#{x.id}"].to_i + 1) % 5 == 0
          take(e, x, s, f * n, how_far)
        end
        return unless s["state"] && how_far.positive? && e.world && @engine.combat.enabled?

        @engine.combat.set_state(e, s["state"], source: "env:#{x.id}", duration: (interval * 2) + 0.5) unless @engine.combat.has_state?(e, s["state"])
      end

      def take(e, x, s, times, how_far)
        rpg = @engine.rpg
        return unless rpg.resources? && rpg.block(e)

        vital = @engine.combat.enabled? ? @engine.combat.vital_id(e) : policy("vital")
        s["restore"]&.each { |res, n| rpg.restore(e, res, n * times, reason: :environment) if rpg.block(e).has_resource?(res) }
        (s["consume"] || {}).each do |res, n|
          next unless rpg.block(e).has_resource?(res)

          amount = n.to_f * times
          if res == vital
            next if how_far < 2

            amount = [amount, rpg.resource_value(e, res).to_f - 1.0].min if how_far < 3
            next unless amount.positive?

            amount = environment_damage(e, x, amount)
          end
          rpg.consume(e, res, amount, partial: true, reason: :environment)
          next unless res == vital

          publish(:environment_damage, entity: e, exposure: x.id, amount: amount)
          fall_to(e, x) if how_far == 3
        end
      end

      # A pack's say in it: on(:environment_hurting) { |ev| ev[:amount] ... }
      def environment_damage(e, x, amount)
        return amount unless events.subscribed?(:environment_hurting)

        box = { entity: e, exposure: x.id, amount: amount }
        ev = events.publish(:environment_hurting, box)
        ev.cancelled? ? 0.0 : [ev[:amount].to_f, 0.0].max
      end

      # Out of health: combat's rules decide what that means.
      def fall_to(e, x)
        rpg = @engine.rpg
        c = @engine.combat
        return unless c.enabled? && rpg.resource_value(e, c.vital_id(e)).to_f <= 0

        publish(:environment_defeat, entity: e, exposure: x.id)
        clear_exposures(e)
        c.check_defeat(e, by: nil, act: nil)
      end

      # Radiation washed out, a cure: `id` or everything.
      def clear_exposures(e, id = nil)
        change_mine(e) { |h| id && h["levels"] ? h["levels"].delete(id.to_s) : h.delete("levels") } if mine(e)["levels"]
        release_hold(e) unless id
        t = @tracks[e] or return true
        (id ? [id.to_s] : t.stage.keys).each { |k| leave_stage(e, t, k, quiet: true) }
        id ? t.since.delete(id.to_s) : t.since.clear
        t.beat.clear unless id
        true
      end

      def warn_air(e, t, item, left)
        cap = air_capacity(item)
        mark_at = left <= 0 ? 0 : [0.1, 0.25, 0.5].find { |q| left <= cap * q }
        return if mark_at.nil? || t.told["air"] == [item.id, mark_at]

        t.told["air"] = [item.id, mark_at]
        say(e, mark_at.zero? ? "{red}#{item.name.sub(/\A./, &:upcase)} is empty!{x}" : "#{item.name.sub(/\A./, &:upcase)} has air for #{Mapping.seconds(left)} left.", t, nil)
      end

      # key: said once while it lasts.
      def say(e, text, t = nil, key = nil)
        return if text.to_s.empty? || !e.respond_to?(:send_text)
        return if key && t && t.told[key]

        t.told[key] = true if key && t
        Presentation::Categories.about("survival") { e.send_text(text.include?("{") ? text : "{yellow}#{text}{x}") }
      end
    end
  end
end
