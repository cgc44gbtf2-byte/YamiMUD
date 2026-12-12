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
            'prefs' shows every preference with its current value and the choices it has. They are saved with your character.

              theme         colours: default, muted, high_contrast, plain (and any this game adds)
              width         'auto' follows your client's window; or a number of columns
              detail        compact, standard or detailed output from commands
              prompt        the prompt preset (see 'help prompt')
              combat        compact, standard or detailed combat messages
              charset       unicode or ascii lines, bars and symbols (auto: what your client supports)
              page          lines per page of long output; 0 shows everything at once
              screenreader  output without frames and bars, read aloud well (auto: your client says)
              autolook      see the room when you arrive
              brief         arriving shows a room without its description ('look' still shows it all)
          TEXT
          examples: ["prefs", "prefs theme high_contrast", "prefs width 100", "prefs combat compact", "prefs reset theme"],
          related: %w[prompt accessibility color theme], keywords: %w[theme width colour color compact verbose]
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
              %{mount} %{env} %{room} %{exits}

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

            Messages: your attacks, attacks on you, other fighters and your companions are told apart by colour and wording. 'prefs combat compact' shows one short line per exchange; 'prefs combat detailed' adds the numbers.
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

            The operators' guide (docs/OPERATIONS.md) covers backups, restores and upgrades.
          TEXT
          examples: ["users", "backup", "copyover"],
          related: %w[users setrole saveall backup copyover shutdown], keywords: %w[staff admin backup restart]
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
        "color" => { examples: ["color off", "color 256"], related: %w[theme prefs accessibility] }
      }.freeze

      def self.all = TOPICS
      def self.command_meta(name) = COMMANDS[name.to_s] || {}
    end
  end
end
