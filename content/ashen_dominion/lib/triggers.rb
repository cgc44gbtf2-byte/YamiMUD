# frozen_string_literal: true

# (1.3.0) Conditions with a name, triggers and timers (data/triggers.yml):
# the Sealed Works under the Survey Station, and the alarms of settlements
# and outposts. What they may say and do is the engine's fixed list
# (docs/TRIGGERS.md); nothing of it is Ruby.
module ADTriggers
  DATA = ADLib.load("triggers").freeze
end

%w[condition trigger timer].each do |kind|
  ADTriggers::DATA["#{kind}s"].each do |id, fields|
    define(kind.to_sym, id.to_sym) { fields.each { |k, v| set k, v } }
  end
end
