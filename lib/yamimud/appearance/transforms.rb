# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Transformations (mixed into Appearance::System): vampirism,
    # lycanthropy, shapeshifting, mutation, cybernetic conversion,
    # polymorphs. Each is an overlay on the entity's own appearance
    # (entity data "tf"), applied in priority order; removing one restores
    # what was underneath, because nothing underneath was changed.
    #
    # Only appearance changes here. A vampire's statistics, abilities and
    # weaknesses belong to the systems that own them (statistics, combat,
    # quests), which can listen for transformation_applied/removed.
    #
    # Conflicts (a transformation's "group"): "replace" ends the others of
    # its group, "refuse" is refused while one is in force, "stack" keeps
    # them all. The same transformation again renews it.
    module Transforms
      def transform(e, id, duration: nil, source: nil, by: nil, permanent: nil)
        d = @defs.transformation(id) || @defs.find(:transformation, id) or raise ValidationError, "There is no such transformation."
        current = transformations(e)
        ended = []
        if d["group"]
          rivals = current.select { |x, od| od["group"] == d["group"] && od.id != d.id }
          unless rivals.empty?
            case d["conflict"]
            when "refuse" then raise ValidationError, "That can't take hold while #{rivals.first[1].name.downcase} does."
            when "replace" then ended = rivals.map(&:first)
            end
          end
        end
        perm = permanent.nil? ? d["permanent"] == true : permanent
        dur = perm ? nil : (duration || d["duration"])
        inst = "t#{(@seq += 1).to_s(36)}#{(wall_now * 1000).to_i.to_s(36)[-4..]}"
        change(e, event: nil) do |data|
          list = (data["tf"] ||= [])
          list.reject! { |x| x["tf"] == d.id || ended.any? { |o| o["id"] == x["id"] } }
          list << { "id" => inst, "tf" => d.id, "at" => wall_now.round(1), "until" => dur ? (wall_now + dur.to_f).round(1) : nil,
                    "src" => source&.to_s }.compact
        end
        ended.each do |x|
          emit(:transformation_removed, entity: e, transformation: x["tf"], reason: :replaced, by: by)
        end
        changed_features(e, d["features"], by: by)
        schedule_expiry(e, wall_now + dur.to_f) if dur
        tell(e, d["message_on"]) if d["message_on"]
        emit(:transformation_applied, entity: e, transformation: d.id, source: source, by: by, until: dur ? wall_now + dur.to_f : nil)
        inst
      end

      # Ends one transformation (by id) or all of them.
      def untransform(e, id = nil, by: nil, reason: :removed)
        list = data_of(e)["tf"]
        return [] unless list.is_a?(Array) && !list.empty?

        gone = list.select { |x| id.nil? || x["tf"] == id.to_s }
        return [] if gone.empty?

        change(e, event: nil) do |data|
          data["tf"] -= gone
          data.delete("tf") if data["tf"].empty?
        end
        gone.each { |x| transformation_ended(e, x, reason: reason, by: by) }
        gone.map { |x| x["tf"] }
      end

      def transformation_ended(e, x, reason:, by: nil)
        d = @defs.transformation(x["tf"])
        tell(e, d["message_off"]) if d && d["message_off"]
        changed_features(e, d && d["features"], by: by)
        emit(:transformation_removed, entity: e, transformation: x["tf"], reason: reason, by: by)
      end

      def changed_features(e, features, by: nil)
        (features || {}).each { |part, f| emit(:body_feature_changed, entity: e, part: part, feature: f, by: by) }
      end

      # Something with an expiry ran out (found by live_list, on a timer or
      # whenever the entity is looked at): say so once.
      def expired(e, key, x)
        case key
        when "tf"
          transformation_ended(e, x, reason: :expired)
          fx_check(e) if effects_on? && (e.is_a?(Actor) || e.is_a?(Vehicle)) # (an effect it turned on turns off, announced once)
        when "dg" then emit(:disguise_removed, entity: e, disguise: x["dg"], reason: :expired)
        when "mods"
          d = @defs.modification(x["mod"])
          tell(e, "{dim}Your #{d ? d.name.downcase : 'change'} wears off.{x}")
          emit(:appearance_changed, entity: e, reason: :expired, modification: x["mod"])
        end
      end

      # A timer for when the next overlay runs out, so it ends on time even
      # if nobody looks (it would end the moment anyone did, regardless).
      def schedule_expiry(e, at)
        delay = [at.to_f - wall_now, 0.1].max
        @engine.scheduler.after(delay + 0.05, owner: :appearance, name: "appearance expiry") do
          next unless e.world

          %w[tf dg mods].each { |k| live_list(e, k) }
        end
      end

      # After a restart: timers for every overlay still running.
      def schedule_all_expiries
        return unless world

        world.each_entity do |e|
          next unless e.appearance_data?

          at = next_expiry(e) or next
          schedule_expiry(e, at)
        end
      end
    end
  end
end
