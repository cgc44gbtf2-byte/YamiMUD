# frozen_string_literal: true

module YamiMUD
  module Presentation
    # The engine's own help (1.0.0): topics for every category, and the
    # examples, related entries and argument notes that commands' own
    # metadata doesn't carry. Genre-neutral: they describe what the engine
    # does, not a game. A topic of an optional system (system:) shows only
    # when it is on. Packs' help_topic and the Studio's records replace any
    # of these by id.
    module HelpTopics
      TOPICS = {
        "getting_started" => {
          title: "Getting started", aliases: %w[newplayer new_player basics first_steps], category: "getting_started",
          summary: "Your first minutes: looking around, moving, talking and finding help.",
          text: <<~TEXT,
            Everything you do is a command: type it and press Enter. Commands can be shortened while they stay unambiguous, so 'l' is look and 'inv' is inventory.

            Look around with 'look', and at something with 'look <thing>'. 'exits' lists the ways out; walk by typing a direction such as 'north' or 'n'. 'map' draws what is around you.

            'inventory' shows what you carry; 'get', 'drop' and 'give' move things. 'say' talks to the room, 'tell' to one person, 'chat' to everyone.

            When you want to know something, 'help search <words>' finds it, and 'help <category>' lists a whole subject, such as 'help combat' or 'help communication'.
          TEXT
          examples: ["look", "north", "help search map", "help communication"],
          related: %w[preferences prompt accessibility exploration communication], keywords: %w[newbie beginner start tutorial]
        },
        "character_creation" => {
          title: "Creating a character", aliases: %w[chargen creation new_character], category: "character_creation",
          summary: "How characters are made: your account, your name and what this game asks of you.",
          text: <<~TEXT,
            Your account holds your characters. After logging in, choose 'new' at the menu and pick a name: it must be unused, letters only, and is how others will know you.

            Every game decides what else a new character chooses. Some ask nothing more, others walk you through steps such as a look, an origin or starting abilities, one question at a time. You can go back a step while you are still choosing.

            You can have several characters on one account. Each keeps its own belongings, progress and preferences.
          TEXT
          related: %w[getting_started preferences statistics appearance_basics], keywords: %w[name account character new]
        },
        "preferences" => {
          title: "Preferences", aliases: %w[prefs settings options config], category: "getting_started",
          summary: "Make the game look and read the way you like.",
          syntax: ["prefs", "prefs <name> <value>", "prefs reset <name>"],
          arguments: { "<name>" => "a preference, as listed by 'prefs'", "<value>" => "one of the values it lists" },
          text: <<~TEXT,
            'prefs' shows every preference with its current value and the choices it has. They are saved with your character. 'display' shows the same choices with a sample, and changes them in plain words ('display theme modern_dark', 'display mode compact', 'display unicode off', 'display reset').

              theme         colours and layout: classic (also called default), modern_dark, minimal, high_contrast, monochrome, muted, plain (and any this game adds)
              width         'auto' follows your client's window; or a number of columns
              detail        compact, standard or detailed output from commands
              prompt        the prompt preset (see 'help prompt')
              combat        minimal (compact), standard, detailed or technical combat messages
              hud           off, compact (a status line above your prompt) or full (see 'hud')
              map           a small map under the room when you look or arrive
              room          classic room lines, or sections grouped by kind
              gap           a blank line between output and your prompt (on, or off)
              bars          progress bars: theme, blocks, shades, dots, ascii or brackets
              slots         equipment shows filled slots, or all of them
              notices       how success, warnings and errors are marked: theme, symbols, words or brackets
              charset       unicode or ascii lines, bars and symbols (auto: what your client supports)
              page          lines per page of long output; 0 shows everything at once
              screenreader  output without frames and bars, read aloud well (auto: your client says)
              autolook      see the room when you arrive
              brief         arriving shows a room without its description ('look' still shows it all)
          TEXT
          examples: ["display", "display theme modern_dark", "display hud compact", "prefs width 100", "prefs combat technical", "prefs reset theme"],
          related: %w[prompt accessibility color theme display hud], keywords: %w[theme width colour color compact verbose display hud map]
        },
        "prompt" => {
          title: "Your prompt", aliases: %w[prompts], category: "getting_started",
          summary: "The line before your cursor: presets, and building your own.",
          syntax: ["prompt", "prompt <preset>", "prompt custom <template>", "prompt preview <template>"],
          arguments: { "<preset>" => "off, classic, minimal, standard, detailed or custom", "<template>" => "text with %{tokens}" },
          text: <<~TEXT,
            The prompt shows what you choose to keep an eye on. Presets: minimal (your resources), standard (also your fight and your mount or vehicle), detailed (also your weapon, states, companions, time and weather), classic (the server's own) and off. 'prompt preview <template>' shows a template without keeping it.

            A custom prompt is text with tokens, each filled in for you. Resources are the ones this game defines, by their ids or abbreviations:

              %{resources}        the resources this game shows
              %{res:ID} %{max:ID} value and maximum of one
              %{pct:ID} %{bar:ID} its percentage, or a bar
              %{combat} %{target} your fight, your target's state
              %{move} %{weapon} %{effects} %{companion}
              %{mount} %{env} %{room} %{exits} %{territory}

            A section shows only when its token has something to show: %{?combat}[%{combat} %{target}]%{/}. Colour tags such as {{red} and theme colours such as {{@warn} work here too; players without colour see plain text.
          TEXT
          examples: ["prompt standard", "prompt custom %{resources} %{?combat}<%{target}>%{/} > ", "prompt preview %{bar:health} > "],
          related: %w[preferences statistics], keywords: %w[status bar vitals hp]
        },
        "accessibility" => {
          title: "Accessibility", aliases: %w[screenreader screen_reader blind low_vision], category: "getting_started",
          summary: "Screen readers, contrast, text size and plain text.",
          text: <<~TEXT,
            Screen readers: 'prefs screenreader on' (or a client that says so) turns frames, bars and symbols into words: a bar reads as "45 of 100 (45%)", tables as name: value lines, and headings as plain titles.

            Contrast: 'prefs theme high_contrast' uses bold, bright colours; 'prefs theme plain' none at all. 'color off' turns colour off entirely.

            Plain characters: 'prefs charset ascii' draws with -, #, + and x instead of lines and symbols.

            Long output: 'prefs page 30' shows 30 lines at a time; 'more' shows the next page.
          TEXT
          examples: ["prefs screenreader on", "prefs theme high_contrast", "prefs charset ascii", "prefs page 30"],
          related: %w[preferences prompt color], keywords: %w[contrast reader blind ascii colour]
        },
        "statistics" => {
          title: "Statistics and resources", aliases: %w[stats_topic attributes vitals_topic], category: "statistics", system: :rpg,
          summary: "What your character is made of, and what you spend and recover.",
          text: <<~TEXT,
            Statistics describe your character; this game decides which there are and what they do. Resources are what you spend and recover over time, such as health or energy: each game names its own.

            'score' shows a summary of your character, 'stats' your statistics in detail and 'resources' your resources with how fast they recover. Your prompt can show resources as you play ('help prompt').
          TEXT
          examples: %w[score stats resources],
          related: %w[score stats resources prompt], keywords: %w[health energy level attributes]
        },
        "abilities" => {
          title: "Skills and abilities", aliases: %w[skills powers], category: "abilities",
          summary: "What your character can learn and do, as this game defines it.",
          text: <<~TEXT,
            Each game defines its own skills, abilities and how they are learned: the engine has no fixed list. Commands for them appear under 'help abilities' when the game adds some, and 'help search <ability>' finds a particular one.

            Many abilities cost resources (see 'help statistics') and some only work in a fight (see 'help combat').
          TEXT
          related: %w[statistics combat], keywords: %w[spell power technique learn]
        },
        "combat_basics" => {
          title: "Fighting", aliases: %w[fighting fight], category: "combat", system: :combat,
          summary: "Starting, following and leaving a fight.",
          text: <<~TEXT,
            'consider <someone>' tells you how a fight with them might go. 'attack <someone>' starts one. Your actions take time; you act as fast as your character allows, and the game tells you what happens as it does.

            'flee' tries to get away. Some places don't allow fighting at all.

            Messages: your attacks, attacks on you, other fighters and your companions are told apart by colour and wording. 'prefs combat minimal' shows one short line per exchange; 'prefs combat detailed' adds your chances and the damage before armour; 'prefs combat technical' adds the body part, armour and damage by type.
          TEXT
          examples: ["consider guard", "attack guard", "flee", "prefs combat compact"],
          related: %w[attack flee consider preferences], keywords: %w[kill attack battle damage]
        },
        "equipment_basics" => {
          title: "Equipment", aliases: %w[gear items], category: "equipment", system: :gear,
          summary: "Carrying, wearing and wielding things.",
          text: <<~TEXT,
            'inventory' lists what you carry, 'equipment' what you wear and wield. 'wear <item>' puts something on (or in your hand), 'remove <item>' takes it off. 'look <item>' or 'examine <item>' tells you about it.

            Some things wear out and can be repaired; some belong together and are stronger as a set.
          TEXT
          examples: ["inventory", "equipment", "wear sword", "remove helmet"],
          related: %w[inventory equipment wear remove crafting_basics], keywords: %w[wear wield armour armor weapon]
        },
        "ascension_basics" => {
          title: "Ascension", aliases: %w[ascending specializations_basics], category: "equipment", system: :gear,
          summary: "Ascending equipment, its specializations, and undoing it.",
          text: <<~TEXT,
            Where the game allows it, a piece of equipment can ascend through tiers. 'ascension' lists what you carry and how far each has come; 'ascension <item>' its capacities (how many attributes, specializations, gems and more it can hold) and 'ascension preview <item>' what the next tier takes and gives.

            'ascend <item>' shows the cost, and 'ascend <item> confirm' does it. 'specialize <item> <specialization>' gives an ascended piece a specialization (again to improve it; 'specializations <item>' lists those that suit it). 'revert <item>' undoes a tier, after showing what is kept, removed and given back.
          TEXT
          examples: ["ascension", "ascension preview sword", "ascend sword", "specializations sword", "revert preview sword"],
          related: %w[ascension ascend specialize revert equipment_basics], keywords: %w[ascend ascension specialize specialization revert tier]
        },
        "crafting_basics" => {
          title: "Crafting", aliases: %w[making], category: "crafting", system: :gear,
          summary: "Making things from what you gather.",
          text: <<~TEXT,
            'recipes' lists what you know how to make, and 'recipes <name>' what one needs. 'craft <recipe>' makes it, if you have the materials and are at the right place. Crafting takes time; you can keep playing while it runs.
          TEXT
          examples: ["recipes", "recipes rope", "craft rope"],
          related: %w[recipes craft equipment_basics], keywords: %w[make build forge brew recipe]
        },
        "economy_basics" => {
          title: "Money and trade", aliases: %w[money trading shops], category: "economy", system: :economy,
          summary: "Money, shops, banks and trading with other players.",
          text: <<~TEXT,
            Shops list their wares with 'list'; 'buy <item>' and 'sell <item>' trade with them. 'trade <player>' offers a safe exchange with another player: nothing changes hands until both agree. 'bank' looks after your savings where there is a bank.
          TEXT
          examples: %w[list buy sell bank],
          related: %w[list buy sell trade bank], keywords: %w[money gold coins shop bank]
        },
        "companions_basics" => {
          title: "Companions and summons", aliases: %w[pets summons], category: "companions", system: :companions,
          summary: "Creatures and allies that follow you.",
          text: <<~TEXT,
            'companion' lists yours and how they are. They follow you, may fight beside you and can be told what to do: 'companion <name> <order>'. Some are summoned for a while and leave again; others stay with you and grow.

            'help search companion' lists everything you can do with them.
          TEXT
          examples: ["companion", "help search companion"],
          related: %w[companion], keywords: %w[pet summon familiar ally]
        },
        "vehicles_basics" => {
          title: "Mounts and vehicles", aliases: %w[riding mounts], category: "vehicles", system: :vehicles,
          summary: "Riding, boarding and driving.",
          text: <<~TEXT,
            'mount <animal>' rides it and 'dismount' gets off. 'board <vehicle>' goes aboard and 'pilot' takes the controls. Vehicles and mounts have their own resources (fuel, stamina, hull...), which 'prompt' can show while you ride: %{mount}.
          TEXT
          examples: ["mount horse", "board jeep", "pilot"],
          related: %w[mount board pilot dismount prompt], keywords: %w[ride horse car ship drive]
        },
        "appearance_basics" => {
          title: "Appearance", aliases: %w[looks], category: "appearance", system: :appearance,
          summary: "How you look, and how others see you.",
          text: <<~TEXT,
            Others see a description of you, not your name, until you introduce yourself ('introduce'). 'appearance' shows how you look; what you wear can hide parts of it. Light, distance and disguises change what anyone can see.
          TEXT
          examples: ["appearance", "introduce"],
          related: %w[appearance introduce roleplay], keywords: %w[description disguise introduce]
        },
        "exploration" => {
          title: "Exploring the world", aliases: %w[moving movement travel], category: "exploration",
          summary: "Getting around and finding things.",
          text: <<~TEXT,
            Walk with directions (north, south, east, west, up, down and the diagonals, or n, s, e, w, u, d, ne...). 'exits' lists the ways out; 'go <exit>' takes a named one. Doors: 'open', 'close', 'lock', 'unlock'. 'search' may reveal hidden ways.

            'map' shows the area around you. 'prefs brief on' shortens rooms you walk into; 'look' always shows everything. Some ground is slow or needs something to cross.
          TEXT
          examples: ["exits", "map", "go archway", "prefs brief on"],
          related: %w[look exits map go search], keywords: %w[walk move door map direction]
        },
        "territory_basics" => {
          title: "Territories", aliases: %w[territories land claims sovereignty], category: "exploration",
          summary: "Who holds the land, what they allow, and claiming your own.",
          text: <<~TEXT,
            Parts of the world may be held: a region by a faction, a town inside it, a homestead inside that. The line under a room's title says which territory you are in and who holds it; 'territory' shows every territory here and what you may not do in it.

            A territory's holder decides who may come in, pass through, take resources, hunt, build, trade, fight or use abilities there, and may charge an entry fee, royalties or a trade tax. The world's own rules always come first, and a territory inside another can only be stricter. 'territory permissions' lists what you may do here; a holder may give you a permit ('territory invite').

            Land that is unclaimed can be claimed ('territory claim'), bought if it is for sale, or founded where a kind of territory allows it ('territory found <type> <name>'), then grown room by room ('territory expand'). Holding land costs upkeep, paid from its treasury: unpaid, it loses influence, its rules are suspended, and in the end it is abandoned.
          TEXT
          examples: ["territory", "territory inspect", "territory claim", "territory found settlement Brookend", "territory permissions"],
          related: %w[territory exploration economy_basics], keywords: %w[claim land kingdom settlement faction territory]
        },
        "warfare_basics" => {
          title: "Factions and war", aliases: %w[warfare war wars factions diplomacy sieges], category: "combat",
          summary: "Joining a faction, diplomacy, and fighting wars over territory.",
          text: <<~TEXT,
            Factions are organisations: some belong to the world and have their own soldiers, others are founded by players. 'faction list' shows them, 'faction join <name>' asks to join one (an open faction takes you at once), 'faction create <name>' founds your own. Ranks decide who may invite, recruit, promote, speak for the faction in diplomacy, declare war, or take from its treasury. Nobody can hand out a rank or a permission above their own.

            Factions stand with each other as allied, friendly, neutral, rival or hostile, or bound by a ceasefire or a non-aggression pact. Making things better takes both sides ('diplomacy propose <faction> <state>', then 'diplomacy accept'); one side alone can make things worse. Alliances open trade and passage through each other's land.

            A war is declared ('war declare <faction>'), prepared for, and fought over territories. Walking into enemy land takes nothing: its objectives (capture points, watchposts, gates, strongholds, depots) must be taken and held, by being there, working them ('war capture'), breaking a structure ('war siege'), beating its garrison, or delivering supplies. Hold every objective of a territory long enough and it changes hands. Everything you do counts towards your contribution - fighting, defending, healing, repairing, delivering, scouting - and rewards go to those who took real part. Safe rooms stay safe, and new factions and absent defenders are protected.
          TEXT
          examples: ["faction", "faction join ashford league", "diplomacy", "war", "war objectives", "war capture", "war contribution"],
          related: %w[faction diplomacy war territory_basics combat], keywords: %w[faction war siege capture diplomacy alliance ceasefire]
        },
        "construction_basics" => {
          title: "Building", aliases: %w[construction building_things base_building structures blueprints], category: "economy",
          summary: "Planning, building and looking after structures of your own.",
          text: <<~TEXT,
            Where the land allows it, you can build: homes, shops, workshops, stores, walls, bridges. 'build blueprints' lists what can be built, and 'build inspect <blueprint>' shows what one takes and whether you could build it where you stand. Land is zoned: a lot takes houses, a market row takes shops. On a property, its owners decide.

            'build plan <blueprint> <direction>' plans a project there; nothing is paid until you 'build start' it. A project is built in stages. Each stage needs its materials and money ('build contribute' hands in what you carry that it needs), then its work ('build work', sometimes with a tool, or 'build hire <worker>'), then sometimes time. 'build status' shows what is still needed. Others can help once you 'build allow' them, and a cancelled project gives back what its unfinished stage holds ('build reclaim' if you were away).

            What stands is yours: its rooms can be named and described, locked and given keys, and opened to guests, tenants or co-owners ('build permissions'). Structures wear, and can be repaired, reinforced, upgraded to something better without being rebuilt, or taken down for some of their materials. Some do things: a workshop is a place to craft, a storehouse stores, a garden grows. Leave one alone for too long and it is abandoned, for someone else to claim.
          TEXT
          examples: ["build", "build blueprints", "build inspect shelter", "build plan shelter north", "build contribute", "build work", "structures"],
          related: %w[build structures property_basics territory_basics], keywords: %w[build construction blueprint structure house base upgrade repair]
        },
        "achievement_basics" => {
          title: "Achievements and titles", aliases: %w[achievement_help titles_help rankings records_help leaderboard_help hall_of_fame], category: "statistics",
          summary: "Achievements, the titles they give, your records, the leaderboards and the hall of fame.",
          text: <<~TEXT,
            The world keeps count of what you do. 'records' shows it: for all time, this week, this month and, while a season runs, this season. 'achievements' shows what there is to earn and how far along you are ('achievements progress', 'achievements completed', or a category's name); 'achievement <name>' shows what one asks and what it gives. Some keep their details back until you earn them, and a few are not listed at all until then. Rewards are given once.

            A title is worn with your name: 'titles' lists those you hold, 'title equip <name>' wears one and 'title unequip' takes it off. A title is a name, not a power, unless it says it has effects. Some are offices that last as long as the rank does, some run out, and some can be passed on ('title give <player> <name>').

            'leaderboards' lists the standings and where you are on each; 'leaderboard <name> [page]' shows one. 'leaderboards privacy on' keeps you off them. 'halloffame' remembers who did what first, who holds a record and who held it before, each season's best, and those who are gone.
          TEXT
          examples: ["achievements", "achievements progress", "achievement first victory", "titles", "title equip proven", "records", "leaderboards", "halloffame"],
          related: %w[achievements titles records leaderboards halloffame], keywords: %w[achievement title record leaderboard ranking season hall fame trophy]
        },
        "property_basics" => {
          title: "Property", aliases: %w[properties housing homes real_estate estates], category: "economy",
          summary: "Owning, renting and keeping a house, a shop, a workshop or land.",
          text: <<~TEXT,
            Buildings and land can be owned: alone, in shares, or by a faction, an organisation or a business. The line under a room's title says whose it is and whether it is for sale; 'property' shows what you may do where you stand.

            Buy what is for sale where it stands or through an estate agent ('property buy'), sell it ('property sell <p> for <price>'), offer it to someone ('property offer'), or put it up for auction ('property auction', 'property bid'). Owners lease it out ('property lease <p> to <who> for <rent>'); tenants accept ('property rent') and pay each period from their purse. Owners and tenants invite guests, make keys and set codes, and decide what each role may do ('property permissions').

            Furnish it with what you carry ('property furnish'), remodel and extend it ('property remodel', 'property expand'), and improve it a tier at a time ('property upgrade'). Taxes and upkeep are paid from its account ('property finances <p> deposit <amount>'). If you lose a property, whatever you left there is held for you: 'property reclaim' brings it back.
          TEXT
          examples: ["property", "property list sale", "property buy", "property lease rose to Aria for 20", "property invite Aria to rose", "property furnish bed"],
          related: %w[property economy_basics territory_basics], keywords: %w[house home shop rent lease buy sell own]
        },
        "communication" => {
          title: "Talking to others", aliases: %w[talking chatting], category: "communication",
          summary: "Saying, telling and channels.",
          text: <<~TEXT,
            'say <text>' (or ') talks to everyone in the room. 'tell <player> <text>' talks to one person anywhere. 'chat <text>' talks on the public channel; 'channels' lists the others you can use. 'who' shows who is online.
          TEXT
          examples: ["say hello", "tell Aria see you soon", "chat anyone around?", "who"],
          related: %w[say tell chat channels who roleplay], keywords: %w[talk speak message channel]
        },
        "roleplay" => {
          title: "Roleplay", aliases: %w[rp], category: "roleplay",
          summary: "Acting in character.",
          text: <<~TEXT,
            'emote <action>' (or :) shows an action: 'emote smiles' shows "Aria smiles." to the room. Speak in character with 'say'; keep out-of-character talk to the channels this game sets aside for it.

            Where appearance is used, people know each other only once introduced: 'introduce' tells the room your name.
          TEXT
          examples: ["emote waves", ":nods slowly"],
          related: %w[emote say appearance_basics], keywords: %w[emote act character]
        },
        "building_basics" => {
          title: "Building", aliases: %w[builder building_guide], category: "building", permission: "build",
          summary: "Building areas: in the game and in the Studio.",
          text: <<~TEXT,
            Builders work in areas they are listed on. In the game: 'dig' makes rooms, 'redit' edits the room you're in, 'medit' and 'oedit' edit NPC and object prototypes, 'reset' manages what appears. Changes go to a draft first; 'draft' shows it, publishing makes it live.

            The World Building Studio is a browser editor for the same work, with maps, previews and the Presentation section for help, themes and messages.

            Packs can be checked without a server: bin/yamimud --check-content.
          TEXT
          examples: ["dig north Hall", "redit set name Old Hall", "draft"],
          related: %w[dig redit medit oedit reset draft], keywords: %w[build area room studio draft]
        },
        "administration_basics" => {
          title: "Administration", aliases: %w[admin_guide staff], category: "administration", permission: "admin",
          summary: "Running the game: players, saves, restarts.",
          text: <<~TEXT,
            'users' lists accounts; 'setrole' changes a role. 'saveall' saves now and 'backup' takes a backup. 'copyover' restarts with new code without disconnecting anyone; 'shutdown' stops the server.

            Getting about (1.0.14): 'goto' takes you to a room by id or name, a player, an NPC or an object ('goto npc sentry', 'goto 2.sentry'); 'where' shows where everyone online is, or where anything of a name is; 'rooms <words>' searches rooms. Rooms have no numbers: a list numbers what it found, and 'goto #2' goes to the second. 'restore <player|here|all>' refills and heals; 'combatadmin peace' ends a fight. A game may add its own staff tools (Ashen Dominion: 'max' and 'profset').

            The operators' guide (docs/OPERATIONS.md) covers backups, restores and upgrades.
          TEXT
          examples: ["users", "backup", "copyover"],
          related: %w[users setrole saveall backup copyover shutdown goto where rooms restore deployment_basics], keywords: %w[staff admin backup restart goto teleport]
        },
        "deployment_basics" => {
          title: "Deploying updates", aliases: %w[deployment deploy updates], category: "administration", permission: "admin",
          summary: "Updating the server from GitHub: fetch, validate, apply, verification and rollback.",
          text: <<~TEXT,
            'update fetch' and 'update validate' run in the background; 'update ops' shows their progress and 'update cancel-op' stops one (with every process it started). Validation tests the staged release on a verified copy of a consistent snapshot of the data, without credentials, sandboxed when the host allows ('update status' shows the isolation actually in force), and must pass before anything is applied. Skipping tests needs a recorded reason: 'update validate --skip-tests --exception <reason>'.

            'update apply' (or 'update hotboot') deploys exactly the tree that was validated; '--approve <digest>' approves that tree and no other, and content pin changes need it too ('--approve-content-pins --approve <digest>'). The tree is hashed again and a verified backup is made in the background; then the release is activated and verified for the whole window before it counts. Until then its previous content and pins are kept: a crash, a failed copyover or a failed verification puts them back. A failure rolls back when the policy allows and the data is compatible; otherwise the server waits for an administrator.

            Migrations (a data schema change) need '--approve-migration' and the deployment supervisor: the game announces maintenance and stops, then the supervisor backs up the final data (verified), migrates offline, checks the data and starts the release before players return. Every step is recorded; an interrupted migration is resumed or stops for an administrator. Rollback never downgrades data and nothing restores a backup automatically.

            Under the Landlock sandbox, deployments need the server to run under bin/yamimud-supervisor, which also watches every start (heartbeats, hangs, unresponsive loops, restart loops). 'update status' lists anything waiting for recovery or for an administrator. The full guide is docs/DEPLOYMENT.md.
          TEXT
          examples: ["update status", "update fetch", "update ops", "update validate", "update apply --approve <digest>", "update rollback"],
          related: %w[update copyover backup], keywords: %w[deploy update release rollback github supervisor migration]
        }
      }.freeze

      # What commands' own metadata lacks: examples, related entries,
      # argument notes, requirements.
      COMMANDS = {
        "look" => { examples: ["look", "look guard", "look in chest"], related: %w[exits map examine], arguments: { "<target>" => "something or someone here" } },
        "say" => { examples: ["say hello there"], related: %w[tell chat emote] },
        "tell" => { examples: ["tell Aria meet me at the gate"], related: %w[say reply chat] },
        "who" => { related: %w[tell chat] },
        "help" => { examples: ["help", "help combat", "help search equipment", "help companion", "help topics", "help newplayer"],
                    related: %w[getting_started preferences], arguments: { "<topic>" => "a topic, command or category", "<words>" => "words to look for" } },
        "inventory" => { examples: %w[inventory], related: %w[equipment get drop give] },
        "equipment" => { examples: %w[equipment], related: %w[inventory wear remove] },
        "wear" => { examples: ["wear cloak", "wear sword", "wear ring on left_finger"], related: %w[remove equipment] },
        "remove" => { examples: ["remove cloak"], related: %w[wear equipment] },
        "get" => { examples: ["get coin", "get all", "get sword from chest"], related: %w[drop put inventory] },
        "drop" => { examples: ["drop torch"], related: %w[get give] },
        "give" => { examples: ["give bread to Aria", "give 3 arrows to Bran"], related: %w[get drop trade] },
        "attack" => { examples: ["attack wolf"], related: %w[consider flee combat_basics], requirements: "a fight is allowed here" },
        "flee" => { related: %w[attack combat_basics] },
        "consider" => { examples: ["consider wolf"], related: %w[attack] },
        "stats" => { examples: ["stats", "stats strength"], related: %w[score resources statistics] },
        "resources" => { examples: %w[resources], related: %w[score stats prompt] },
        "score" => { examples: %w[score], related: %w[stats resources equipment prefs] },
        "prefs" => { examples: ["prefs", "prefs theme muted", "prefs width 100", "prefs reset width"], related: %w[preferences prompt theme accessibility] },
        "prompt" => { examples: ["prompt", "prompt minimal", "prompt custom %{resources} > "], related: %w[preferences prefs] },
        "theme" => { examples: ["theme", "theme high_contrast"], related: %w[prefs color accessibility] },
        "map" => { examples: %w[map], related: %w[exits look exploration] },
        "property" => { examples: ["property", "property list mine", "property inspect rose", "property buy", "property sell rose for 500",
                                   "property auction rose from 300", "property bid rose 350", "property lease rose to Aria for 20", "property rent rose",
                                   "property invite Aria to rose", "property key rose", "property code rose set 4711", "property furnish bed",
                                   "property remodel rename_room The Parlour", "property expand east Pantry", "property upgrade rose", "property finances rose",
                                   "property reclaim"],
                        related: %w[property_basics economy_basics] },
        "territory" => { examples: ["territory", "territory list mine", "territory inspect highwater", "territory claim", "territory expand brookend",
                                    "territory policy brookend entry members", "territory invite Aria entry to brookend", "territory transfer brookend to Aria for 50",
                                    "territory treasury brookend deposit 20", "territory relation brookend faction:wardens allied"],
                         related: %w[territory_basics exploration] },
        "exits" => { related: %w[look map go] },
        "craft" => { examples: ["craft rope"], related: %w[recipes crafting_basics] },
        "recipes" => { examples: ["recipes", "recipes rope"], related: %w[craft crafting_basics] },
        "buy" => { examples: ["buy lantern"], related: %w[list sell economy_basics], requirements: "a shop here" },
        "sell" => { examples: ["sell pelt"], related: %w[list buy economy_basics], requirements: "a shop here" },
        "list" => { related: %w[buy sell], requirements: "a shop here" },
        "companion" => { examples: ["companion", "companion wolf follow"], related: %w[companions_basics] },
        "mount" => { examples: ["mount horse"], related: %w[dismount vehicles_basics] },
        "board" => { examples: ["board jeep"], related: %w[pilot vehicles_basics] },
        "emote" => { examples: ["emote laughs", ":shrugs"], related: %w[say roleplay] },
        "more" => { related: %w[preferences accessibility] },
        "quit" => { related: %w[save] },
        "color" => { examples: ["color off", "color 256"], related: %w[theme prefs accessibility] },
        "update" => { examples: ["update check", "update status", "update fetch", "update fetch v1.2.0 --sha256 <hex>", "update ops", "update cancel-op <op>",
                                 "update validate", "update validate --skip-tests --exception <reason>", "update diff", "update apply --approve <digest>",
                                 "update hotboot", "update schedule 60", "update cancel", "update rollback", "update history", "update reset-attempts", "update config"],
                      related: %w[deployment_basics copyover backup saveall] }
      }.freeze

      def self.all = TOPICS
      def self.command_meta(name) = COMMANDS[name.to_s] || {}
    end
  end
end
