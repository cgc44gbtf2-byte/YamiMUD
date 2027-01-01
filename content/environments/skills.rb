# frozen_string_literal: true

# Proficiencies that water, air and space have in common. Nobody needs a class
# for them: they are learned from a trainer, a book, or by doing.
SHARED_SKILLS = {
  navigation: ["Navigation", "You find your way over long distances.", { intelligence: 0.3, perception: 0.1 }, [{ on: :explore, xp: 1 }]],
  environmental_survival: ["Environmental Survival", "You know how to stand cold, heat, bad air and strange places.", { durability: 0.2, intelligence: 0.15 },
                           [{ on: :custom, event: :exposure_ended, xp: 3, cooldown: 30 }]],
  sensor_operation: ["Sensor Operation", "You read the sensors of a vessel and find what others miss.", { perception: 0.25, intelligence: 0.15 }, []],
  ship_weapons_operation: ["Ship Weapons Operation", "You aim and fire the weapons of ships and vehicles.", { perception: 0.2, reflexes: 0.15 }, []],
  life_support_engineering: ["Life Support Engineering", "You keep air, warmth and gravity aboard a vessel going.", { intelligence: 0.3 }, []],
  hull_engineering: ["Hull Engineering", "You mend hulls and close breaches.", { intelligence: 0.2, strength: 0.1 }, [{ on: :custom, event: :breach_patched, xp: 15 }]]
}.freeze

SHARED_SKILLS.each_with_index do |(id, (name, text, scaling, practice)), i|
  next if id == :navigation && pack?(:skills) # (that pack has it)

  rpg_skill id, name: name, category: :environment, description: text, order: i do
    scaling(**scaling)
    methods %w[trainer practice training book scroll quest achievement instructor exploration]
    auto true unless practice.empty?
    practice.each { |r| practice(**r) }
  end
end
