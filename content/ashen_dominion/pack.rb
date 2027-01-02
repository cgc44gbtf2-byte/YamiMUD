# frozen_string_literal: true

# Ashen Dominion (docs/games/ASHEN_DOMINION.md): a science-fantasy survival
# MMORPG on a desert world, built entirely as content on the YamiMUD
# engine. Load it after all 24 bundled packs (config/ashen_dominion.yml).
#
#   data/*.yml   every gameplay definition and tunable number
#   lib/*.rb     how those definitions become the engine's content
#   world/*.json the seven areas (generated from data/world.yml by
#                contrib/ashen_dominion/build_world.rb)

include_file "lib/technique_gen.rb"
include_file "lib/core.rb"
include_file "lib/skills.rb"
include_file "lib/techniques.rb"
include_file "lib/passives.rb"
include_file "lib/creation.rb"
include_file "lib/survival.rb"
include_file "lib/equipment.rb"
include_file "lib/sets.rb"
include_file "lib/pve.rb"
include_file "lib/economy.rb"
include_file "lib/vehicles.rb"
include_file "lib/companion_techniques.rb"
include_file "lib/companions.rb"
include_file "lib/companion_paths.rb"
include_file "lib/companion_passives.rb"
include_file "lib/synchronized.rb"
include_file "lib/extraction.rb"
include_file "lib/factions.rb"
include_file "lib/construction.rb"
include_file "lib/achievements.rb"
include_file "lib/settlements.rb"
include_file "lib/frontier.rb"
include_file "lib/encounters.rb"
include_file "lib/campaigns.rb"
include_file "lib/chargen.rb"
include_file "lib/presentation.rb"
include_file "lib/looks.rb"
include_file "lib/balance.rb"
include_file "lib/staff.rb"
include_file "lib/aliases.rb"
include_file "lib/automation.rb"
include_file "lib/rounds.rb"        # (1.0.35) round-based combat: how long things take
include_file "lib/auras.rb"         # (1.0.38) clad in ice, fire, lightning...
include_file "lib/reference.rb"     # (1.0.36) words for the help pages
include_file "lib/score.rb"         # (1.0.19) its sections of the score sheet
# (1.0.26) new player assistance (data/assistance.yml, guide.yml, newcomers.yml)
include_file "lib/assistance.rb"    # levels and hints
include_file "lib/routes.rb"        # directions
include_file "lib/training.rb"      # training grounds
include_file "lib/growth.rb"        # (1.0.32) statistics grow with use
include_file "lib/recommend.rb"     # recommendations, quests worth taking
include_file "lib/guide.rb"         # the beginner guide
include_file "lib/newcomers.rb"     # protection, guides, channel, mentors
include_file "lib/aftermath.rb"     # after a defeat, after an absence
include_file "lib/atlas.rb"         # (1.2.0) maps, marks and the capital's map (data/atlas.yml)
include_file "lib/triggers.rb"      # (1.3.0) things that happen by themselves (data/triggers.yml)
include_file "lib/web.rb"           # (1.2.0) the web client: look, words, buttons
