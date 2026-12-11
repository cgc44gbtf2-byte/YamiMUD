# frozen_string_literal: true

# Equipment and entity appearance effects (docs/EFFECTS.md), mixed into
# Appearance::System as one module, Appearance::Effects, kept in a file per
# responsibility:
#
#   definitions    constants, the in-force record, validation
#   conditions     condition evaluation
#   sources        what is in force for an item and for an entity (and caches)
#   entities       entity roles, attachment points, states, intensity (0.25.0)
#   stacking       priority and conflict resolution
#   scoring        appearance scores
#   visibility     the observer resolver
#   text           rendering, display modes
#   protocol       GMCP
#   activation     snapshots, events, announcements, triggers
#   motion         movement and action flourishes (0.25.0)
#   changes        own effect state, temporary entries, timers (persistence)
#   customization  customization, unlocks, preferences
%w[definitions conditions sources entities stacking scoring visibility text protocol activation motion changes customization].each do |f|
  require_relative "effects/#{f}"
end
