# frozen_string_literal: true

module YamiMUD
  module Appearance
    # GMCP for clients (mixed into Appearance::System). Everything is built
    # for the receiving player, from the same functions as the text they
    # read, so a client learns exactly what its player can see:
    #
    #   Char.Appearance   your own appearance as others see it
    #   Room.Occupants    who you perceive here: [{ref, name, short, known}]
    #   Char.Look         what you looked at: {ref, name, short, description,
    #                     equipment}
    #
    # "ref" is opaque and per observer and persona (a disguise has its own),
    # so a client can tell people apart without ever learning an internal
    # id, and two players' clients can't compare notes through it. Hidden
    # equipment, concealed features, undetected disguises, invisible people
    # and staff information are never in these messages.
    module Protocol
      # Stable only for someone the observer sees fully and knows (by a name
      # they were told, or one that shows): a client can follow them. Anyone
      # else gets a reference for this sighting and this level of sight: a
      # stranger met again, a shape in the dark, the same person before and
      # after their name is learned, all look unrelated, because the player
      # couldn't relate them either.
      # (level and known may be passed by a caller that has them: the same
      # answer without working them out again)
      def gmcp_ref(observer, e, level: nil, known: nil)
        key = persona_for(observer, e).key
        level ||= perception(observer, e)
        known = level == :full && recognized?(observer, e) if known.nil?
        base = if level == :full && known
                 "k|#{key}"
               else
                 "s|#{key}|#{level}|#{sighting(observer)}|#{sighting(e)}"
               end
        Digest::SHA256.hexdigest("#{@secret}|#{observer.id}|#{base}")[0, 16]
      end

      # Counts an entity's arrivals (a new sighting each time it, or its
      # observer, comes into a room).
      def sighting(e) = e.instance_variable_get(:@appearance_sighting) || 0
      def sighted!(e) = e.instance_variable_set(:@appearance_sighting, sighting(e) + 1)

      def plain(text) = ANSI.strip(text.to_s)

      def occupants_payload(observer)
        room = observer.room or return []
        room.actors.filter_map do |a|
          next if a.equal?(observer)

          # (0.28.0) perception and recognition worked out once per entry
          level = perception(observer, a)
          next if level == :none

          vague = level == :vague
          known = !vague && recognized?(observer, a)
          { "ref" => gmcp_ref(observer, a, level: level, known: level == :full && known), "name" => plain(display_name(a, observer)),
            "short" => plain(Grammar.with_article(short(a, observer, vague: vague))), "known" => known }
        end
      end

      # Built at the observer's level of perception, field by field, from
      # the same functions as the text (nil: they can't perceive it at all).
      def look_payload(observer, target, text)
        level = perception(observer, target)
        return nil if level == :none

        out = { "ref" => gmcp_ref(observer, target), "name" => plain(display_name(target, observer)),
                "short" => plain(Grammar.with_article(short(target, observer, vague: level == :vague))), "description" => plain(text) }
        if level == :full
          cov = cached_coverage(target)
          out["equipment"] = cov.items.select(&:visible).map { |w| plain(worn_text(w.item, w.look)) }
        end
        # (what this observer perceives of its effects, from the same
        # filter as the text: nothing hidden, covered or out of sight)
        fx = effects_on? ? effects_payload(target, observer, level) : []
        out["effects"] = fx unless fx.empty? || fx_mode(observer) == "off"
        sc = level == :full && effects_on? ? scores_payload(target, observer) : {}
        out["effect_scores"] = sc unless sc.empty? # (their own mount's, companion's or vehicle's only)
        out
      end

      def self_payload(char)
        look = cached_look(char)
        { "short" => plain(Grammar.with_article(short(char))), "description" => plain(describe(char, char).to_s.sub(/\A.*\n/, "")),
          "disguised" => disguised?(char), "disguises" => look.disguises.map { |i| i[:def].name },
          "transformations" => look.transforms.map { |_, d| d.name }, "known" => identities(char).size }
      end

      # Throttled per player (0.28.0): a list goes at once if the player
      # hasn't had one for `appearance.occupants_interval` seconds (default
      # 0.5); changes inside the interval are merged into one list sent when
      # it ends. Each list is built for its viewer, so in a crowded room
      # every arrival used to cost every watcher a full list: O(n²) work and
      # bytes per arrival, enough to overflow Mudlet users' output buffers
      # at a busy gathering. Now at most two lists per player per interval,
      # and the interval grows with the room past 20 occupants (a list of
      # 400 every 10 s, not every 0.5 s): a list's size times how often it
      # goes stays constant per player, however big the crowd.
      def register_gmcp
        %w[Room.Occupants Char.Appearance Char.Look].each { |n| @engine.register_gmcp_package(n, owner: :appearance) { active? } }
      end

      def send_occupants(char, now: false)
        s = char.respond_to?(:session) && char.session or return
        return unless active? && Session.wants_gmcp?(s, "Room.Occupants")

        t = @engine.scheduler.now
        last = (@occupants_sent ||= {})[char]
        every = occupants_interval * [1.0, (char.room&.contents&.size || 0) / 20.0].max
        if now || every <= 0 || last.nil? || t - last >= every
          (@occupants_due ||= {}).delete(char)
          @occupants_sent[char] = t
          s.gmcp("Room.Occupants", occupants_payload(char))
        else
          (@occupants_due ||= {})[char] = true
          @occupants_flush ||= @engine.scheduler.after([last + every - t, 0.01].max, name: "appearance occupants") { flush_occupants }
        end
      end

      def occupants_interval = (@engine.config["appearance.occupants_interval"] || 0.5).to_f

      FLUSH_CHUNK = 50

      # Sends what is due, at most FLUSH_CHUNK lists per run, then gives the
      # loop back (player input runs in between) and goes on next
      # iteration: with a thousand GMCP players one flush was tens of
      # milliseconds in one piece.
      def flush_occupants
        @occupants_flush = nil
        due = @occupants_due || {}
        @occupants_sent&.delete_if { |c, _| c.world.nil? || c.session.nil? } if due.size <= FLUSH_CHUNK # (gone: forgotten)
        batch = due.keys.first(FLUSH_CHUNK)
        batch.each { |c| due.delete(c) }
        batch.each { |c| send_occupants(c, now: true) if c.world && c.session }
        return if due.empty?

        @occupants_flush ||= @engine.scheduler.after(0, name: "appearance occupants") { flush_occupants }
      end

      def send_self(char)
        s = char.respond_to?(:session) && char.session or return
        return unless active? && Session.wants_gmcp?(s, "Char.Appearance")

        s.gmcp("Char.Appearance", self_payload(char))
      end

      def send_look(char, target, text)
        s = char.respond_to?(:session) && char.session or return
        return unless active? && (target.is_a?(Actor) || target.is_a?(Vehicle)) && Session.wants_gmcp?(s, "Char.Look")

        data = look_payload(char, target, text) or return
        s.gmcp("Char.Look", data)
      end

      # Everyone who can see `e` gets a fresh occupant list (it arrived,
      # left, or changed how it looks).
      def refresh_watchers(room)
        return unless active? && room

        room.characters.each { |c| send_occupants(c) if c.session }
      end
    end
  end
end
