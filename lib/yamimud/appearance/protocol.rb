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
      def gmcp_ref(observer, e)
        key = persona_for(observer, e).key
        level = perception(observer, e)
        base = if level == :full && recognized?(observer, e)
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
          next unless perceives?(observer, a)

          vague = perception(observer, a) == :vague
          { "ref" => gmcp_ref(observer, a), "name" => plain(display_name(a, observer)),
            "short" => plain(Grammar.with_article(short(a, observer, vague: vague))), "known" => !vague && recognized?(observer, a) }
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

      def send_occupants(char)
        s = char.respond_to?(:session) && char.session or return
        return unless active?

        s.gmcp("Room.Occupants", occupants_payload(char))
      end

      def send_self(char)
        s = char.respond_to?(:session) && char.session or return
        return unless active?

        s.gmcp("Char.Appearance", self_payload(char))
      end

      def send_look(char, target, text)
        s = char.respond_to?(:session) && char.session or return
        return unless active? && (target.is_a?(Actor) || target.is_a?(Vehicle))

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
