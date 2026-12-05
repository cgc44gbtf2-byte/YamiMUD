# frozen_string_literal: true

module YamiMUD
  class World
    # What needs saving: dirty characters, area states and rooms. Hard
    # changes need durable acknowledgement; soft ones (actor movement) ride
    # along with the next snapshot. `mutations` counts hard changes.
    module DirtyTracking
      # Count of hard changes ever made (used to detect changes per unit of work).
      attr_reader :mutations

      # Records a definition change made outside mark_dirty (builder edits)
      # so the editor's confirmation waits for the snapshot.
      def note_change!
        @hard_dirty = true
        @mutations += 1
      end

      def dirty_area_count = @areas.each_value.count(&:dirty) + (geography.dirty ? 1 : 0)

      def mark_state_dirty!
        @state_dirty = true
        @areas.each_key { |k| @dirty_states << k }
      end

      def state_dirty? = @state_dirty || !@dirty_states.empty?

      # Marks the owner(s) that persist `entity` as changed. `soft` changes
      # (actors changing rooms) are saved with the next snapshot but do not
      # require durable acknowledgement; everything else is "hard".
      # soft:    the change need not be durably acknowledged (actor movement).
      # counted: false for a forced save of unchanged state (quit, save), which
      #          is its own acknowledgement and must not hold the player's output.
      # moved: the entity only changed place (its own JSON is unchanged).
      def mark_dirty(entity, soft: false, counted: true, moved: false)
        unless soft
          @hard_dirty = true
          @mutations += 1 if counted
        end
        node = entity
        while node
          drop_fragment(node) unless (moved && node.equal?(entity)) || node.is_a?(Room) || node.is_a?(Character)
          case node
          when Character
            @dirty_characters << node if node.world.equal?(self)
            return
          when Room
            if node.equal?(entity)
              node.area&.room_changed(node) # room definition
            elsif node.area
              @dirty_states << node.area.key
              @dirty_rooms << node.id
              @state_dirty = true
            end
            return
          when Mobile
            return if node.flag?("ephemeral") # opted out of persistence
          end
          node = node.location
        end
      end

      def dirty? = !@dirty_characters.empty? || !@dirty_states.empty? || @areas.each_value.any?(&:dirty) ||
                   geography.dirty || !pending_writes.empty?

      # Changes that need durable acknowledgement since the last snapshot.
      def hard_dirty? = !!@hard_dirty
      def dirty_characters = @dirty_characters.to_a
      def dirty_states = @dirty_states.to_a
    end
  end
end
