# frozen_string_literal: true

# YamiMUD - a modular, content-agnostic MUD engine written in pure Ruby.
#
# The engine keeps the live world in memory and persists to flat JSON files
# through a write-ahead journal. Gameplay content (races, classes, skills,
# behaviours, quests, ...) lives in trusted content packs written in a Ruby DSL
# and never inside the engine itself.

require "json"
require "yaml"
require "set"
require "socket"
require "securerandom"
require "fileutils"
require "openssl"
require "zlib"
require "logger"
require "time"
require "etc"
require "uri"
require "digest"

module YamiMUD
  ROOT = File.expand_path("..", __dir__)
end

# Load order matters only where a file reopens or includes something defined
# earlier (modules before the classes that include them).
LAYERS = {
  "core" => %w[version errors log faults metrics completions id config ansi props
               optional_gem localization security/guard event_bus scheduler jobs permissions ownership],
  "storage" => %w[storage/atomic_file storage/journal storage/transaction storage/fallback_journal storage/store
                  storage/writer storage/migrator storage/fsck storage/maintenance_lock storage/backup_manager],
  "security" => %w[security/hash_pool security/rate_limiter security/bootstrap security/landlock],
  "world" => %w[world/directions world/container world/purse world/entity world/reward_ledger world/exit world/room world/item world/mobile world/vehicle
                world/character world/prototype world/area world/targeting
                world/attributes world/records world/geography
                world/dirty_tracking world/persistence world/earlier_saves world/inheritance world/spatial world/movement world/publishing world/world world/seed_expansion world/expansion_runner],
  "accounts" => %w[accounts/password accounts/account accounts/account_manager accounts/player_store],
  # (1.3.0) conditions first: records, exits and everything after them read them
  "conditions" => %w[conditions/expression conditions/kinds conditions/system],
  "net" => %w[net/telnet net/protocols/msdp net/protocols/mssp net/protocols/gmcp_packages net/protocols/client net/gmcp_watch net/tls webui/assets net/websocket
              net/tls_front net/metrics_http net/selector net/activity net/connection_output net/connection net/server],
  "building" => %w[building/geography_drafts building/workspace building/validator building/forms building/portable mapping mapping/schema mapping/registry mapping/dsl mapping/layout mapping/renderer mapping/checks environs/schema environs/registry environs/dsl generation],
  "environment" => %w[environment world_events routines],
  "gameplay" => %w[gameplay/rules gameplay/records_index gameplay/economy gameplay/commerce gameplay/factions gameplay/quests gameplay/dialogue gameplay/system],
  "ai" => %w[ai/spec ai/mind ai/activities ai/context ai/brain],
  "interact" => %w[interact/specs interact/system interact/dynamics],
  "triggers" => %w[triggers/events triggers/actions triggers/tracing triggers/system triggers/checks timers/system],
  "rpg" => %w[rpg/definitions rpg/skills rpg/modifier rpg/calculator rpg/registry rpg/resource_block rpg/stat_block rpg/resource_ops rpg/transaction rpg/resource_service rpg/skill_service rpg/library rpg/offline
               rpg/dsl],
  "gear" => %w[gear/schema gear/registry gear/item_schema gear/conditions gear/dsl gear/item_data gear/formula gear/advancement
               gear/resonance gear/ranks gear/operations gear/ascension gear/view gear/equipment gear/inventory gear/crafting gear/workshop gear/loot gear/market gear/uniques
               gear/system],
  # (1.0.12: combat_text and narration first: the combat feed is built on them)
  "combat" => %w[presentation/combat_text presentation/narration
                 combat/schema combat/registry combat/dsl combat/formulas combat/context combat/engagement combat/engagements
                 combat/actions combat/weapons combat/resolution combat/ranged combat/projectiles combat/area combat/body
                 combat/states combat/defeat combat/rules combat/ai combat/tactics combat/rounds combat/basic_attacks combat/presentation combat/feed combat/summary combat/system combat/shortcuts combat/autotech combat/autotech_rules
                 combat/simulation],
  "vehicles" => %w[vehicles/schema vehicles/registry vehicles/dsl vehicles/occupancy vehicles/ownership vehicles/components
                   vehicles/power vehicles/shields vehicles/movement vehicles/interiors vehicles/sensors vehicles/combat_link vehicles/mounted vehicles/behavior
                   vehicles/autonomy vehicles/construction vehicles/presentation vehicles/designer vehicles/system],
  "economy" => %w[economy/schema economy/currency economy/registry economy/dsl economy/ledger economy/banking economy/taxes economy/price_index economy/pricing economy/trading economy/vault economy/markets economy/businesses economy/contracts economy/production economy/logistics economy/tolls economy/audit economy/system],
  "appearance" => %w[appearance/schema appearance/registry appearance/dsl appearance/grammar appearance/profile
                     appearance/coverage appearance/visibility appearance/physical appearance/identity appearance/renderer
                     appearance/disguise appearance/transforms appearance/modifications appearance/protocol appearance/effects
                     appearance/system],
  "companions" => %w[companions/schema companions/registry companions/dsl companions/core companions/ownership
                     companions/acquisition companions/care companions/bonding companions/progression companions/evolution
                     companions/behavior companions/summoning companions/synchronization companions/recovery
                     companions/storage companions/protocol companions/combat_link companions/system],
  "parties" => %w[parties/schema parties/registry parties/dsl parties/party parties/core parties/management parties/comms
                  parties/movement parties/rewards parties/loot parties/instances parties/protocol parties/combat_link parties/system],
  "notes" => %w[notes/schema notes/registry notes/dsl notes/note notes/store notes/access notes/posting notes/reading notes/journals
                notes/documents notes/drafts notes/notify notes/views notes/system],
  "extraction" => %w[extraction/schema extraction/registry extraction/dsl extraction/state extraction/store extraction/regen
                     extraction/access extraction/discovery extraction/extracting extraction/machines extraction/views extraction/system],
  "territory" => %w[territory/schema territory/registry territory/dsl territory/holding territory/store territory/relations
                    territory/access territory/claims territory/upkeep territory/integration territory/views territory/system],
  "property" => %w[property/schema property/registry property/dsl property/estate property/store property/access property/market
                   property/leasing property/furnishing property/remodel property/upkeep property/integration property/views property/transactions property/system],
  "warfare" => %w[warfare/schema warfare/registry warfare/dsl warfare/store warfare/organizations warfare/diplomacy warfare/wars
                   warfare/objectives warfare/contribution warfare/logistics warfare/forces warfare/outcomes warfare/integration
                   warfare/views warfare/system],
  "construction" => %w[construction/schema construction/registry construction/dsl construction/store construction/sites
                        construction/access construction/rooms construction/projects construction/structures construction/functions
                        construction/integration construction/views construction/system],
  "achievements" => %w[achievements/schema achievements/registry achievements/dsl achievements/store achievements/tracking
                        achievements/progress achievements/settlement achievements/titles achievements/boards achievements/hall achievements/integration
                        achievements/views achievements/system],
  "presentation" => %w[presentation/theme presentation/categories presentation/brand presentation/policies presentation/prefs presentation/format presentation/messages
                       presentation/help_topics presentation/help_details presentation/reference presentation/technique_page presentation/help presentation/prompt presentation/hud presentation/html presentation/sample presentation/sources presentation/score presentation/score_sections presentation/system],
  "deployment" => %w[deployment/config_helpers deployment/manifest deployment/layout deployment/launch_guard deployment/classifier deployment/journal
                     deployment/content_state deployment/content_undo deployment/snapshot deployment/migration
                     deployment/notifications deployment/zip_reader deployment/archive deployment/github_client deployment/sandbox
                     deployment/activator deployment/validator deployment/pipeline deployment/preparation deployment/health
                     deployment/operations deployment/worker_main deployment/supervisor deployment/system deployment/recovery],
  "content" => %w[content/definition content/names content/registry content/pack_context content/pinning content/loader content/transaction content/checker
                  content/script_api content/behavior_runner],
  "mapping" => %w[mapping/spaces mapping/knowledge mapping/personal mapping/markers mapping/transport mapping/overlays mapping/routes mapping/travel
                  mapping/places mapping/protocol mapping/text mapping/system],
  "environs" => %w[environs/places environs/body environs/capabilities environs/exposure environs/motion environs/vessels environs/support environs/drives
                   environs/combat_link environs/links environs/views environs/apart environs/system
                   environs/checks environs/preview],
  "diagnostics" => %w[diagnostics/network diagnostics/leaks diagnostics/system],
  "webui" => %w[webui/theme webui/reference webui/room_view webui/item_view webui/map_view webui/state_view webui/system],
  "commands" => %w[commands/command commands/context commands/views commands/suggestions commands/dispatcher commands/channels
                   commands/builtin/general commands/builtin/interface commands/builtin/movement commands/builtin/objects
                   commands/builtin/communication commands/builtin/staff_access commands/builtin/building commands/builtin/staff_tools commands/builtin/admin commands/builtin/diagnostics
                   commands/builtin/deployment
                   commands/builtin/world_building commands/builtin/triggers commands/builtin/portable commands/builtin/mapping commands/builtin/environs commands/builtin/gameplay
                   commands/builtin/interaction commands/builtin/statistics commands/builtin/skills
                   commands/builtin/resources commands/builtin/equipment commands/builtin/advancement commands/builtin/ascension commands/builtin/effects commands/builtin/combat commands/builtin/shortcuts commands/builtin/autotech commands/builtin/score commands/builtin/vehicles commands/builtin/economy commands/builtin/economy_services commands/builtin/economy_logistics
                   commands/builtin/appearance commands/builtin/companions commands/builtin/party commands/builtin/notes commands/builtin/extraction commands/builtin/territory commands/builtin/property commands/builtin/warfare commands/builtin/construction commands/builtin/achievements],
  "session" => %w[session/handlers session/handlers/form_editor session/handlers/conversation session/handlers/note_editor session/session],
  "studio" => %w[studio/sessions studio/history studio/preview studio/endpoints/world studio/endpoints/mapping studio/endpoints/content
                  studio/endpoints/live studio/endpoints/drafts studio/endpoints/stats studio/endpoints/resources studio/endpoints/gear studio/endpoints/combat studio/endpoints/vehicles studio/endpoints/environs studio/endpoints/economy studio/endpoints/appearance studio/endpoints/companions studio/endpoints/parties studio/endpoints/notes studio/endpoints/extraction studio/endpoints/territory studio/endpoints/property studio/endpoints/warfare studio/endpoints/construction studio/endpoints/achievements studio/endpoints/presentation studio/endpoints/deployment studio/endpoints/triggers studio/endpoints/diagnostics studio/api studio/http],
  "engine" => %w[engine/lifecycle engine/game_loop engine/sessions engine/persistence engine/auth
                 engine/rate_limit_state engine/networking engine/tls_front_support engine/copyover
                 engine/copyover_support engine/protocol_support engine/instrumentation engine/world_systems engine],
  # Last: wraps engine operations defined above with timeout safe points.
  "hardening" => %w[security/critical_sections]
}.freeze

LAYERS.each_value { |files| files.each { |file| require_relative "yamimud/#{file}" } }
