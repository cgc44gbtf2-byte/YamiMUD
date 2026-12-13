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
               security/guard event_bus scheduler jobs permissions ownership],
  "storage" => %w[storage/atomic_file storage/journal storage/transaction storage/fallback_journal storage/store
                  storage/writer storage/migrator storage/fsck storage/maintenance_lock storage/backup_manager],
  "security" => %w[security/hash_pool security/rate_limiter security/bootstrap security/landlock],
  "world" => %w[world/directions world/container world/purse world/entity world/reward_ledger world/exit world/room world/item world/mobile world/vehicle
                world/character world/prototype world/area world/targeting
                world/attributes world/records world/geography
                world/dirty_tracking world/persistence world/inheritance world/spatial world/movement world/publishing world/world],
  "accounts" => %w[accounts/password accounts/account accounts/account_manager accounts/player_store],
  "net" => %w[net/telnet net/protocols/msdp net/protocols/mssp net/protocols/client net/tls net/websocket
              net/tls_front net/metrics_http net/selector net/activity net/connection_output net/connection net/server],
  "building" => %w[building/geography_drafts building/workspace building/validator building/forms mapping generation],
  "environment" => %w[environment world_events routines],
  "gameplay" => %w[gameplay/rules gameplay/records_index gameplay/economy gameplay/commerce gameplay/factions gameplay/quests gameplay/dialogue gameplay/system],
  "ai" => %w[ai/spec ai/mind ai/activities ai/context ai/brain],
  "interact" => %w[interact/specs interact/system interact/dynamics],
  "rpg" => %w[rpg/definitions rpg/modifier rpg/calculator rpg/registry rpg/resource_block rpg/stat_block rpg/resource_ops rpg/transaction rpg/resource_service rpg/library rpg/offline
               rpg/dsl],
  "gear" => %w[gear/schema gear/registry gear/item_schema gear/conditions gear/dsl gear/item_data gear/formula gear/advancement
               gear/resonance gear/ranks gear/view gear/equipment gear/inventory gear/crafting gear/workshop gear/loot gear/market gear/uniques
               gear/system],
  "combat" => %w[combat/schema combat/registry combat/dsl combat/formulas combat/context combat/engagement combat/engagements
                 combat/actions combat/weapons combat/resolution combat/ranged combat/projectiles combat/area combat/body
                 combat/states combat/defeat combat/rules combat/ai combat/tactics combat/presentation combat/system
                 combat/simulation],
  "vehicles" => %w[vehicles/schema vehicles/registry vehicles/dsl vehicles/occupancy vehicles/ownership vehicles/components
                   vehicles/power vehicles/movement vehicles/interiors vehicles/sensors vehicles/combat_link vehicles/mounted vehicles/behavior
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
  "presentation" => %w[presentation/theme presentation/prefs presentation/format presentation/messages
                       presentation/help_topics presentation/help presentation/prompt presentation/html presentation/sample presentation/system],
  "content" => %w[content/definition content/registry content/pack_context content/pinning content/loader content/checker
                  content/script_api content/behavior_runner],
  "commands" => %w[commands/command commands/context commands/views commands/dispatcher commands/channels
                   commands/builtin/general commands/builtin/interface commands/builtin/movement commands/builtin/objects
                   commands/builtin/communication commands/builtin/staff_access commands/builtin/building commands/builtin/admin
                   commands/builtin/world_building commands/builtin/mapping commands/builtin/gameplay
                   commands/builtin/interaction commands/builtin/statistics
                   commands/builtin/resources commands/builtin/equipment commands/builtin/advancement commands/builtin/effects commands/builtin/combat commands/builtin/vehicles commands/builtin/economy commands/builtin/economy_services commands/builtin/economy_logistics
                   commands/builtin/appearance commands/builtin/companions commands/builtin/party],
  "session" => %w[session/handlers session/handlers/form_editor session/handlers/conversation session/session],
  "studio" => %w[studio/sessions studio/history studio/preview studio/endpoints/world studio/endpoints/content
                  studio/endpoints/live studio/endpoints/drafts studio/endpoints/stats studio/endpoints/resources studio/endpoints/gear studio/endpoints/combat studio/endpoints/vehicles studio/endpoints/economy studio/endpoints/appearance studio/endpoints/companions studio/endpoints/parties studio/endpoints/presentation studio/api studio/http],
  "engine" => %w[engine/lifecycle engine/game_loop engine/sessions engine/persistence engine/auth
                 engine/rate_limit_state engine/networking engine/tls_front_support engine/copyover
                 engine/copyover_support engine/protocol_support engine/instrumentation engine/world_systems engine],
  # Last: wraps engine operations defined above with timeout safe points.
  "hardening" => %w[security/critical_sections]
}.freeze

LAYERS.each_value { |files| files.each { |file| require_relative "yamimud/#{file}" } }
