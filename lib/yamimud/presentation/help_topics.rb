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

            Walk by typing a direction: north, south, east, west, up, down, or just n, s, e, w, u, d.
          TEXT
          commands: [["score", "your character on one sheet"], ["look", "the room you are in"], ["look <thing>", "something or someone here"], ["exits", "the ways out"],
                     ["map", "what is around you"], ["inventory", "what you carry"], ["say <text>", "talk to the room"],
                     ["tell <player> <text>", "talk to one person, anywhere"], ["help search <words>", "find any help"]],
          examples: [["look", "where am I?"], ["n", "walk north"], ["say hello", "greet the room"], ["help search map", "help about maps"],
                     ["help communication", "every way to talk"]],
          related: %w[preferences prompt accessibility exploration communication], keywords: %w[newbie beginner start tutorial]
        },
        "character_creation" => {
          title: "Creating a character", aliases: %w[chargen creation new_character], category: "character_creation",
          summary: "How characters are made: your account, your name and what this game asks of you.",
          text: <<~TEXT,
            Your account holds your characters. After logging in, choose 'new' at the menu and pick a name: it must be unused, letters only, and is how others will know you.

            Every game decides what else a new character chooses: some ask nothing more, others walk you through steps such as a look, an origin or starting abilities, one question at a time. You can go back a step while you are still choosing.

            You can have several characters on one account; each keeps its own belongings, progress and preferences.
          TEXT
          related: %w[getting_started preferences statistics appearance_basics], keywords: %w[name account character new]
        },
        "preferences" => {
          title: "Preferences", aliases: %w[prefs settings options config], category: "getting_started",
          summary: "Make the game look and read the way you like.",
          syntax: ["prefs", "prefs <name> <value>", "prefs reset <name>"],
          text: <<~TEXT,
            'prefs' shows every preference, its value and its choices; they are saved with your character. 'display' shows the same choices with a sample and changes them in plain words.

              theme         colors and layout: yamimud, classic, modern_dark, minimal, high_contrast, monochrome, muted, plain (and any this game adds)
              width         'auto' follows your window, or a number of columns
              detail        compact, standard or detailed output from commands
              prompt        the prompt preset ('help prompt')
              combat        minimal, standard, detailed or technical combat messages
              hud           off, compact (a status line above your prompt) or full
              map           a small map under the room when you look or arrive
              room          classic room lines, or sections grouped by kind
              gap           a blank line between output and your prompt
              bars          progress bars: theme, blocks, shades, dots, ascii or brackets
              slots         equipment shows filled slots, or all of them
              notices       how success, warnings and errors are marked: theme, symbols, words or brackets
              charset       unicode or ascii lines, bars and symbols (auto: what your client supports)
              page          lines per page of long output; 0 shows it all at once
              screenreader  no frames or bars, read aloud well (auto: your client says)
              autolook      see the room when you arrive
              brief         arriving shows a room without its description
          TEXT
          examples: [["display", "every choice, with a sample"], ["display theme modern_dark", "a dark theme"], ["display hud compact", "a status line"],
                     ["prefs width 100", "100 columns"], ["prefs combat technical", "every number in a fight"], ["prefs reset theme", "back to the default"]],
          related: %w[prompt accessibility color theme display hud], keywords: %w[theme width color color compact verbose display hud map]
        },
        "prompt" => {
          title: "Your prompt", aliases: %w[prompts], category: "getting_started",
          summary: "The line before your cursor: presets, and building your own.",
          syntax: ["prompt", "prompt <preset>", "prompt custom <template>", "prompt preview <template>"],
          text: <<~TEXT,
            Presets: minimal (your resources), standard (also your fight and your mount or vehicle), detailed (also your weapon, states, companions, time and weather), classic (the server's own) and off.

            A custom prompt is text with tokens, each filled in for you. Resources are this game's own, by id or abbreviation:

              %{resources}          the resources this game shows
              %{res:ID} %{max:ID}   value and maximum of one
              %{pct:ID} %{bar:ID}   its percentage, or a bar
              %{combat} %{target}   your fight, your target's state
              %{move} %{weapon}     how you move, what you wield
              %{effects}            states on you
              %{companion}          your companion
              %{mount} %{env}       your mount or vehicle, the weather
              %{room} %{exits}      where you are and the ways out
              %{territory}          whose land this is

            A section shows only when its token has something to show: %{?combat}[%{combat}]%{/}. Color tags such as {{red} and theme colors such as {{@warn} work too; players without color see plain text.
          TEXT
          examples: [["prompt standard", "a sensible preset"], ["prompt preview %{bar:health} > ", "try one without keeping it"],
                     ["prompt custom %{resources} %{?combat}<%{target}>%{/} > ", "resources, and your target in a fight"]],
          related: %w[preferences statistics], keywords: %w[status bar vitals hp]
        },
        "accessibility" => {
          title: "Accessibility", aliases: %w[screenreader screen_reader blind low_vision], category: "getting_started",
          summary: "Screen readers, contrast, text size and plain text.",
          text: <<~TEXT,
            With a screen reader on, frames, bars and symbols become words: a bar reads as "45 of 100 (45%)", tables as name: value lines, headings as plain titles. A client that says it is a screen reader turns this on by itself.
          TEXT
          commands: [["prefs screenreader on", "words instead of frames, bars and symbols"], ["prefs theme high_contrast", "bold, bright colors"],
                     ["prefs theme plain", "no colors at all ('color off' turns color off entirely)"], ["prefs charset ascii", "-, #, + and x instead of lines and symbols"],
                     ["prefs page 30", "30 lines at a time ('more' for the next page)"]],
          examples: [["prefs screenreader on", "for a screen reader"], ["prefs theme high_contrast", "easier to read"]],
          related: %w[preferences prompt color], keywords: %w[contrast reader blind ascii color]
        },
        "statistics" => {
          title: "Statistics and resources", aliases: %w[stats_topic attributes vitals_topic], category: "statistics", system: :rpg,
          summary: "What your character is made of, and what you spend and recover.",
          text: <<~TEXT,
            Statistics describe your character; this game decides which there are and what they do. Resources are what you spend and recover over time, such as health or energy: each game names its own. Your prompt can show them as you play ('help prompt').
          TEXT
          commands: [["score", "your character on one sheet ('score stats' for statistics in full)"], ["stats", "your statistics in detail"], ["resources", "your resources and how fast they recover"]],
          examples: [["score", "who you are, at a glance"], ["resources", "how fast you recover"]],
          related: %w[score stats resources prompt], keywords: %w[health energy level attributes]
        },
        "abilities" => {
          title: "Skills and abilities", aliases: %w[skills powers], category: "abilities",
          summary: "What your character can learn and do, as this game defines it.",
          text: <<~TEXT,
            Each game defines its own skills, abilities and how they are learned: the engine has no fixed list. Many cost resources ('help statistics') and some only work in a fight ('help combat').
          TEXT
          commands: [["skills", "your skills, rank and progress"], ["skill <name>", "one skill in full"],
                     ["techniques", "what you can do: shortcut, cost, cooldown, ready now"], ["techniques <name>", "one technique in full"],
                     ["train", "with a trainer: what they teach"], ["learn <technique>", "learn one open to you"]],
          examples: [["skills", "how far along you are"], ["techniques", "what you can use now"]],
          related: %w[statistics combat], keywords: %w[spell power technique learn]
        },
        "combat_basics" => {
          title: "Fighting", aliases: %w[fighting fight], category: "combat", system: :combat,
          summary: "Starting, following and leaving a fight.",
          text: <<~TEXT,
            Your actions take time: you act as fast as your character allows, and the game tells you what happens as it does. Some places don't allow fighting at all.

            Your attacks, attacks on you, other fighters and your companions are told apart by color and wording. 'prefs combat' chooses how much you see: minimal (a short line per exchange), detailed (your chances, damage before armor) or technical (body part, armor, damage by type).
          TEXT
          commands: [["consider <someone>", "how a fight with them might go"], ["attack <someone>", "start a fight (also 'kill')"],
                     ["flee", "try to get away"], ["prefs combat <level>", "how much of a fight you see"]],
          examples: [["consider guard", "before you start"], ["attack guard", "start the fight"], ["flee", "when it goes badly"],
                     ["prefs combat minimal", "short combat messages"]],
          related: %w[attack flee consider preferences], keywords: %w[kill attack battle damage]
        },
        "equipment_basics" => {
          title: "Equipment", aliases: %w[gear items], category: "equipment", system: :gear,
          summary: "Carrying, wearing and wielding things.",
          text: <<~TEXT,
            Some things wear out and can be repaired; some belong together and are stronger as a set.
          TEXT
          commands: [["inventory", "what you carry"], ["equipment", "what you wear and wield"], ["wear <item>", "put it on, or in your hand"],
                     ["remove <item>", "take it off"], ["examine <item>", "what it is (also 'look <item>')"]],
          examples: [["wear sword", "wield a sword"], ["remove helmet", "take a helmet off"]],
          related: %w[inventory equipment wear remove crafting_basics], keywords: %w[wear wield armor armor weapon]
        },
        "ascension_basics" => {
          title: "Ascension", aliases: %w[ascending specializations_basics], category: "equipment", system: :gear,
          summary: "Ascending equipment, its specializations, and undoing it.",
          text: <<~TEXT,
            Where the game allows it, a piece of equipment can ascend through tiers, each holding more attributes, specializations, gems and more. An ascended piece can take a specialization. A tier can be undone: you are shown what is kept, removed and given back first.
          TEXT
          commands: [["ascension", "what you carry and how far each has come"], ["ascension <item>", "its capacities"],
                     ["ascension preview <item>", "what the next tier takes and gives"], ["ascend <item>", "the cost ('ascend <item> confirm' does it)"],
                     ["specializations <item>", "those that suit it"], ["specialize <item> <specialization>", "give it one"],
                     ["revert <item>", "undo a tier"]],
          examples: [["ascension preview sword", "what it would take"], ["ascend sword confirm", "do it"], ["revert preview sword", "what undoing gives back"]],
          related: %w[ascension ascend specialize revert equipment_basics], keywords: %w[ascend ascension specialize specialization revert tier]
        },
        "crafting_basics" => {
          title: "Crafting", aliases: %w[making], category: "crafting", system: :gear,
          summary: "Making things from what you gather.",
          text: <<~TEXT,
            You need the materials and the right place. Crafting takes time; you can keep playing while it runs.
          TEXT
          commands: [["recipes", "what you know how to make"], ["recipes <name>", "what one needs"], ["craft <recipe>", "make it"]],
          examples: [["recipes rope", "what rope takes"], ["craft rope", "make it"]],
          related: %w[recipes craft equipment_basics], keywords: %w[make build forge brew recipe]
        },
        "economy_basics" => {
          title: "Money and trade", aliases: %w[money trading shops], category: "economy", system: :economy,
          summary: "Money, shops, banks and trading with other players.",
          text: <<~TEXT,
            A trade with another player is safe: nothing changes hands until both agree.
          TEXT
          commands: [["list", "in a shop: its wares"], ["buy <item>", "buy one"], ["sell <item>", "sell one"],
                     ["trade <player>", "offer a safe exchange"], ["bank", "your savings, where there is a bank"]],
          examples: [["list", "what this shop sells"], ["buy rope", "buy some rope"], ["trade Aria", "swap with Aria"]],
          related: %w[list buy sell trade bank], keywords: %w[money gold coins shop bank]
        },
        "companions_basics" => {
          title: "Companions and summons", aliases: %w[pets summons], category: "companions", system: :companions,
          summary: "Creatures and allies that follow you.",
          text: <<~TEXT,
            Companions follow you, may fight beside you and can be told what to do. Some are summoned for a while and leave again; others stay with you and grow.
          TEXT
          commands: [["companion", "yours, and how they are"], ["companion <name> <order>", "tell one what to do"],
                     ["help search companion", "everything you can do with them"]],
          examples: [["companion", "how they are"]],
          related: %w[companion], keywords: %w[pet summon familiar ally]
        },
        "vehicles_basics" => {
          title: "Mounts and vehicles", aliases: %w[riding mounts], category: "vehicles", system: :vehicles,
          summary: "Riding, boarding and driving.",
          text: <<~TEXT,
            Vehicles and mounts have their own resources (fuel, stamina, hull...); your prompt can show them while you ride (%{mount}).
          TEXT
          commands: [["mount <animal>", "ride it"], ["dismount", "get off"], ["board <vehicle>", "go aboard"], ["pilot", "take the controls"]],
          examples: [["mount horse", "ride the horse"], ["board jeep", "get in the jeep"], ["pilot", "and drive it"]],
          related: %w[mount board pilot dismount prompt], keywords: %w[ride horse car ship drive]
        },
        "appearance_basics" => {
          title: "Appearance", aliases: %w[looks], category: "appearance", system: :appearance,
          summary: "How you look, and how others see you.",
          text: <<~TEXT,
            Others see a description of you, not your name, until you introduce yourself. What you wear can hide parts of you; light, distance and disguises change what anyone can see.
          TEXT
          commands: [["appearance", "how you look"], ["introduce", "tell the room your name"]],
          examples: [["appearance", "how others see you"], ["introduce", "let them know you"]],
          related: %w[appearance introduce roleplay], keywords: %w[description disguise introduce]
        },
        "exploration" => {
          title: "Exploring the world", aliases: %w[moving movement], category: "exploration",
          summary: "Getting around and finding things.",
          text: <<~TEXT,
            Walk with directions: north, south, east, west, up, down and the diagonals, or n, s, e, w, u, d, ne and so on. Some ground is slow or needs something to cross. 'prefs brief on' shortens rooms you walk into; 'look' always shows everything.
          TEXT
          commands: [["exits", "the ways out"], ["go <exit>", "take a named exit"], ["map", "the area around you"],
                     ["open | close <door>", "doors (also 'lock' and 'unlock')"], ["search", "look for hidden ways"]],
          examples: [["exits", "where can I go?"], ["go archway", "through the archway"], ["map", "where am I?"]],
          related: %w[look exits map go search maps navigation], keywords: %w[walk move door map direction]
        },
        "maps" => {
          title: "Reading the map", aliases: %w[mapping minimap automap cartography], category: "exploration",
          summary: "What the map shows, what its signs mean, and why some places are missing.",
          text: <<~TEXT,
            The map draws itself while you walk. Each room you enter is added, with its exits, and stays on your map after you leave the game. Every character has a map of their own.

            Rooms you have not entered are not on the map. An exit that leads to one ends in a question mark, which tells you that there is more to explore there. Secret exits are drawn once you have found them. A room you only passed through in the dark is called "A dark place" until you see it with a light.

            Some known places are drawn faintly or marked as closed. You know where they are, but you may not enter them now, for example because of the territory's rules. Rooms inside private property leave your map when you lose the right to enter, and come back with it.

            'map text' describes the map in words, one line for each room. Use it with a screen reader or if the drawing is hard to read. 'map compact' and 'map expanded' change the size of the drawing.
          TEXT
          commands: [["map", "the rooms around you"], ["map 8", "the same, 8 rooms in every direction"], ["map area", "the whole area you are in"],
                     ["map world", "the areas you know and how they are connected"], ["map floor +1", "the floor above you"], ["map layer <name>", "one layer, such as underground"],
                     ["map text", "the map in words"], ["map legend", "every sign on the map"], ["map find <words>", "known places by name or kind"]],
          examples: [["map find bank", "where is a bank I know?"], ["map floor -1", "what is below me?"], ["map area tidegate", "the map of another area"]],
          related: %w[map navigation map_places map_levels transport web_map exploration], keywords: %w[map legend symbols fog discovered unexplored secret dark floor cartography]
        },
        "navigation" => {
          title: "Routes and automatic travel", aliases: %w[routes route_modes autotravel traveling automatic_travel gps], category: "exploration",
          summary: "Finding the way to a place you know, and walking there without typing every direction.",
          syntax: ["route <place> [short|safe|fast|economical] [pay] [avoid <what>...]", "travel <place> [short|safe|fast|economical] [pay] [avoid <what>...]",
                   "travel pause | resume | stop | status", "route save <name> <place>", "route list", "route forget <name>"],
          text: <<~TEXT,
            'route' shows the way to a place, and 'travel' walks it. Both use only rooms on your map and exits you know of. A place can be a room's name, one of your markers or bookmarks, an area, or a kind of place such as "bank". If several fit, the nearest one is used.

              short        the fewest rooms (this is used if you name none)
              fast         the least time: slow terrain is avoided if another way is quicker
              safe         keeps away from hostile creatures, hazards and fighting areas you know of
              economical   the lowest tolls and fares, then the least time

            'avoid' leaves out what you name: a terrain, a hazard or 'hostile'. Example: travel harbor avoid swamp hostile.

            While you travel, every step is an ordinary move. You walk at the usual speed, spend stamina as usual and never skip a room. You stop, and are told why, when a fight starts, when you are stunned, when a door is locked, when you may not enter a room, or when you type a direction yourself. The way ahead is checked before every step. If it has changed, another one is looked for. In a vehicle the autopilot does the same.

            Tolls and fares are never paid without your permission. Add 'pay' to allow them; you never pay more than the route said at the start, and no route costs more than the money you carry. A ferry or train is part of a route only if you meet its conditions. If you do not, you are shown another way, or told why there is none.

            Your journey pauses when you lose your connection or the game restarts. Nothing moves you until you type 'travel resume'.
          TEXT
          commands: [["route <place>", "show the way without going"], ["travel <place>", "go there"], ["travel status", "how far it is"], ["travel pause", "stop for a moment"],
                     ["travel resume", "continue"], ["travel stop", "end the journey"], ["route save <name> <place>", "keep a route under a name"]],
          examples: [["route bank", "the way to the nearest bank you know"], ["travel harbor safe", "a way around known dangers"], ["travel island pay", "allow the ferry fare"],
                     ["route save home cottage", "then 'travel home' at any time"]],
          related: %w[route travel map maps map_places transport vehicles_basics], keywords: %w[route path way walk travel autopilot destination toll avoid safe fast speedwalk]
        },
        "map_places" => {
          title: "Markers, bookmarks and notes", aliases: %w[markers bookmarks map_notes waypoints map_markers], category: "exploration",
          summary: "Marking places on your own map and finding them again.",
          text: <<~TEXT,
            The map marks useful places by itself once you have been there: shops, banks, trainers, stations, landmarks and others. A lair's marker says where the lair is. It does not say whether its owner is there or alive.

            You can add your own. A marker has a name you choose and can be used with 'travel'. A bookmark is a quick list of places you visit often. A note is a text you attach to a place. Only you can see your markers, bookmarks and notes.

            They are saved with your character, not in your browser or client, so you have them wherever you log in.

            You can show a marker to your party with 'map share <marker>' and end that with 'map unshare <marker>'. Party members see it only if the place is on their own map. 'map share off' hides where you are from your party.
          TEXT
          commands: [["map markers", "the marked places near you"], ["map markers all", "every marked place you know"], ["map mark <name>", "mark the place you are at"],
                     ["map unmark <name>", "remove one of your markers"], ["map bookmark <place>", "add a bookmark"], ["map bookmarks", "your markers, bookmarks and notes"],
                     ["map note here <text>", "write a note about this place"], ["map note here clear", "remove the note"],
                     ["map share <marker>", "let your party see it"], ["map unshare <marker>", "keep it to yourself again"], ["map share on | off", "may your party see where you are?"]],
          examples: [["map mark old camp", "mark this place as Old camp"], ["travel old camp", "go back to it"], ["map note here bring a rope", "remember what you need"]],
          related: %w[map maps navigation], keywords: %w[marker mark bookmark note waypoint landmark place shop bank]
        },
        "map_levels" => {
          title: "Floors, layers and regions", aliases: %w[map_layers map_spaces regions floors world_map hierarchy], category: "exploration",
          summary: "How the world is divided, from the area you are in up to the whole world.",
          text: <<~TEXT,
            Rooms belong to an area, such as a town or a forest. Areas belong to regions, regions to continents, and so on, as far as the game divides its world. 'map world' lists the parts you know. It never names a part you have not been to.

            A floor is a height inside an area: the cellar, the street, the upper rooms. 'map floor +1' looks one floor up. A layer says what kind of place a room is: surface, underground, building, underwater and others. A room can be low without being underground, so floors and layers are separate.

            Some places have a map space of their own, such as tunnels under a town or a place reached by a portal. Their rooms are drawn on a separate map, because they do not lie beside the rooms above them.
          TEXT
          commands: [["map world", "the areas and regions you know"], ["map floor <number>", "one floor of this area"], ["map floor +1", "the floor above you"], ["map layer <name>", "the rooms of one layer"]],
          examples: [["map layer underground", "the tunnels you know here"], ["map floor 0", "the ground floor"]],
          related: %w[map maps navigation], keywords: %w[world continent region area zone floor layer level underground underwater space]
        },
        "transport" => {
          title: "Ferries and other transport", aliases: %w[transportation ferry ferries timetable lifts trains], category: "exploration",
          summary: "Services that carry you between two places: what they cost and when they leave.",
          text: <<~TEXT,
            A transport service connects two places, for example a ferry between two piers. You use it like an exit: type its name in the room where it stops. The game may have ferries, trains, lifts, portals or other kinds.

            Some services take only travelers on foot, others also mounts or vehicles. Some ask for more, for example a pass that you must carry. Some services leave at fixed times. If you type the exit too early, you are told how long the wait is. Some have a limited number of seats, and some ask for a fare, which is taken when you board.

            'map transport' lists the services you know, with their stops, fares and next departures. You know a service once you have seen one of its stops. 'route' and 'travel' use them too: waiting time is counted, the fare is paid only if you add 'pay', and a service that would not take you is left out.
          TEXT
          commands: [["map transport", "the services you know"], ["route <place>", "the way there, services included"], ["travel <place> pay", "go there and pay fares and tolls"]],
          examples: [["map transport", "when does the ferry leave?"], ["travel island pay", "take the ferry and pay for it"]],
          related: %w[map navigation economy_basics vehicles_basics], keywords: %w[ferry train lift portal fare schedule departure station pier transport]
        },
        "web_map" => {
          title: "The map in the web client", aliases: %w[atlas webmap map_window], category: "exploration",
          summary: "Using the small map and the full map in your browser.",
          text: <<~TEXT,
            The Map panel shows the rooms around you. Press Alt+M or the map's large-view button to open the full map, and Alt+M or Escape to close it. Both show the same places as the 'map' command, never more.

            In the full map, drag to move it and use the mouse wheel or the keys + and - to zoom. On a touch screen, drag with one finger and pinch with two. "Center on me" returns to your position. Choose at the top whether you see the rooms around you, this area, the region, the whole world, transport or territories. Floors, layers and map spaces have lists of their own when there is more than one.

            Select a room to see its name, its markers and the way to it. The button beside it starts 'travel'. The search field finds rooms, markers and areas you know. You can mark a place, bookmark it or write a note without typing a command.
          TEXT
          commands: [["map", "the same map as text"], ["map find <words>", "the same search"], ["travel <place>", "what the travel button does"]],
          examples: [["map find bank", "the same search as in the full map"], ["map text", "the map in words"]],
          related: %w[map maps navigation map_places], keywords: %w[browser client atlas zoom drag touch panel fullscreen]
        },
        "territory_basics" => {
          title: "Territories", aliases: %w[territories land claims sovereignty], category: "exploration",
          summary: "Who holds the land, what they allow, and claiming your own.",
          text: <<~TEXT,
            Parts of the world may be held: a region by a faction, a town inside it, a homestead inside that. The line under a room's title says whose territory you are in.

            A holder decides who may come in, pass through, take resources, hunt, build, trade, fight or use abilities there, and may charge an entry fee, royalties or a trade tax. The world's own rules come first, and a territory inside another can only be stricter.

            Unclaimed land can be claimed, bought if for sale, or founded where a kind of territory allows it, then grown room by room. Holding land costs upkeep from its treasury: unpaid, it loses influence, its rules are suspended, and in the end it is abandoned.
          TEXT
          commands: [["territory", "every territory here, and what you may not do in it"], ["territory permissions", "what you may do here"],
                     ["territory claim", "claim unclaimed land"], ["territory found <type> <name>", "found one where allowed"],
                     ["territory expand", "grow it by a room"], ["territory invite <player>", "give someone a permit"]],
          examples: [["territory", "whose land is this?"], ["territory found settlement Brookend", "found a settlement"]],
          related: %w[territory exploration economy_basics], keywords: %w[claim land kingdom settlement faction territory]
        },
        "warfare_basics" => {
          title: "Factions and war", aliases: %w[warfare war wars factions diplomacy sieges], category: "combat",
          summary: "Joining a faction, diplomacy, and fighting wars over territory.",
          text: <<~TEXT,
            Factions are organizations: some belong to the world and have their own soldiers, others are founded by players. Ranks decide who may invite, promote, speak in diplomacy, declare war or take from the treasury; nobody can hand out a rank above their own.

            Factions stand as allied, friendly, neutral, rival or hostile, or bound by a ceasefire or pact. Making things better takes both sides; one side alone can make them worse. Alliances open trade and passage.

            Wars are fought over territories. Walking into enemy land takes nothing: its objectives (capture points, watchposts, gates, strongholds, depots) must be taken and held. Hold every objective of a territory long enough and it changes hands. Fighting, defending, healing, repairing, delivering and scouting all count towards your contribution, and rewards go to those who took real part. Safe rooms stay safe, and new factions and absent defenders are protected.
          TEXT
          commands: [["faction list", "every faction"], ["faction join <name>", "join (an open faction takes you at once)"],
                     ["faction create <name>", "found your own"], ["diplomacy propose <faction> <state>", "offer better relations"],
                     ["war declare <faction>", "declare a war"], ["war objectives", "what is held, and by whom"],
                     ["war capture", "work the objective you are at"], ["war contribution", "your part so far"]],
          examples: [["faction join ashford league", "join a faction"], ["war objectives", "where to fight"], ["war capture", "take the point"]],
          related: %w[faction diplomacy war territory_basics combat], keywords: %w[faction war siege capture diplomacy alliance ceasefire]
        },
        "construction_basics" => {
          title: "Building", aliases: %w[construction building_things base_building structures blueprints], category: "economy",
          summary: "Planning, building and looking after structures of your own.",
          text: <<~TEXT,
            Where the land allows it you can build homes, shops, workshops, stores, walls and bridges. Land is zoned: a lot takes houses, a market row takes shops; on a property, its owners decide.

            A project is built in stages. Each stage needs its materials and money, then its work, then sometimes time. Others can help once you allow them; a canceled project gives back what its unfinished stage holds.

            What stands is yours: name and describe its rooms, lock it, give keys, open it to guests, tenants or co-owners. Structures wear and can be repaired, reinforced, upgraded or taken down for some of their materials. Leave one too long and it is abandoned.
          TEXT
          commands: [["build blueprints", "what can be built"], ["build inspect <blueprint>", "what it takes, and whether you could build it here"],
                     ["build plan <blueprint> <direction>", "plan it (nothing is paid yet)"], ["build start", "begin"],
                     ["build contribute", "hand in what it needs"], ["build work", "work on it (or 'build hire <worker>')"],
                     ["build status", "what is still needed"], ["build permissions", "who may do what"], ["structures", "what stands here"]],
          examples: [["build inspect shelter", "what a shelter takes"], ["build plan shelter north", "plan one to the north"], ["build work", "put in a shift"]],
          related: %w[build structures property_basics territory_basics], keywords: %w[build construction blueprint structure house base upgrade repair]
        },
        "achievement_basics" => {
          title: "Achievements and titles", aliases: %w[achievement_help titles_help rankings records_help leaderboard_help hall_of_fame], category: "statistics",
          summary: "Achievements, the titles they give, your records, the leaderboards and the hall of fame.",
          text: <<~TEXT,
            The world keeps count of what you do: for all time, this week, this month and, while a season runs, this season. Some achievements keep their details back until you earn them, a few are hidden until then, and rewards are given once.

            A title is worn with your name: a name, not a power, unless it says it has effects. Some last as long as a rank does, some run out, and some can be passed on.
          TEXT
          commands: [["records", "what you have done"], ["achievements", "what there is to earn, and how far along you are"],
                     ["achievement <name>", "what one asks and gives"], ["titles", "those you hold"], ["title equip <name>", "wear one"],
                     ["leaderboards", "the standings, and where you are"], ["halloffame", "firsts, records and each season's best"]],
          examples: [["achievements progress", "what you're close to"], ["title equip proven", "wear a title"], ["leaderboards privacy on", "keep off the boards"]],
          related: %w[achievements titles records leaderboards halloffame], keywords: %w[achievement title record leaderboard ranking season hall fame trophy]
        },
        "property_basics" => {
          title: "Property", aliases: %w[properties housing homes real_estate estates], category: "economy",
          summary: "Owning, renting and keeping a house, a shop, a workshop or land.",
          text: <<~TEXT,
            Buildings and land can be owned alone, in shares, or by a faction, organization or business. The line under a room's title says whose it is and whether it is for sale.

            Owners lease it out and tenants pay each period from their purse. Owners and tenants invite guests, make keys and set codes. Taxes and upkeep come from its account. If you lose a property, whatever you left there is held for you.
          TEXT
          commands: [["property", "what you may do where you stand"], ["property buy", "buy what is for sale here"],
                     ["property sell <p> for <price>", "sell it"], ["property lease <p> to <who> for <rent>", "lease it out"],
                     ["property furnish <item>", "furnish it with what you carry"], ["property upgrade", "improve it a tier"],
                     ["property permissions", "what each role may do"], ["property reclaim", "get back what you left"]],
          examples: [["property list sale", "what is for sale"], ["property lease rose to Aria for 20", "rent it to Aria"], ["property invite Aria to rose", "let Aria in"]],
          related: %w[property economy_basics territory_basics], keywords: %w[house home shop rent lease buy sell own]
        },
        "communication" => {
          title: "Talking to others", aliases: %w[talking chatting], category: "communication",
          summary: "Saying, telling and channels.",
          commands: [["say <text>", "talk to the room (or just ')"], ["tell <player> <text>", "talk to one person, anywhere"],
                     ["chat <text>", "the public channel"], ["channels", "the others you can use"], ["who", "who is online"]],
          examples: [["say hello", "to the room"], ["tell Aria see you soon", "to Aria"], ["chat anyone around?", "to everyone"]],
          related: %w[say tell chat channels who roleplay], keywords: %w[talk speak message channel]
        },
        "roleplay" => {
          title: "Roleplay", aliases: %w[rp], category: "roleplay",
          summary: "Acting in character.",
          text: <<~TEXT,
            Speak in character with 'say'; keep out-of-character talk to the channels this game sets aside for it. Where appearance is used, people know each other only once introduced.
          TEXT
          commands: [["emote <action>", "show an action (or just :)"], ["introduce", "tell the room your name"]],
          examples: [["emote waves", "shows \"Aria waves.\""], [":nods slowly", "the same, shorter"]],
          related: %w[emote say appearance_basics], keywords: %w[emote act character]
        },
        "building_basics" => {
          title: "Building", aliases: %w[builder building_guide], category: "building", permission: "build",
          summary: "Building areas: in the game and in the Studio.",
          text: <<~TEXT,
            Builders work in areas they are listed on. Changes go to a draft first; publishing makes them live. The World Building Studio is a browser editor for the same work, with maps, previews and the Presentation section for help, themes and messages. Packs can be checked without a server: bin/yamimud --check-content.
          TEXT
          commands: [["dig <direction> <name>", "make a room"], ["redit", "edit the room you're in"], ["medit | oedit", "NPC and object prototypes"],
                     ["reset", "what appears where"], ["draft", "your unpublished changes"]],
          examples: [["dig north Hall", "a room to the north"], ["redit set name Old Hall", "rename this room"], ["draft", "what you've changed"]],
          related: %w[dig redit medit oedit reset draft], keywords: %w[build area room studio draft]
        },
        "building_maps" => {
          title: "Maps for builders", aliases: %w[map_building map_validation coordinates], category: "building", permission: "build",
          summary: "Coordinates, map spaces, layers and markers, and how to check a map.",
          text: <<~TEXT,
            A room with coordinates (x to the east, y to the north, z up) is drawn exactly there. A room without coordinates gets a place from its exits. Coordinates are only for drawing: exits alone decide where players can go.

            Two rooms on the same coordinates are drawn beside each other and reported as a warning. One-way exits, crooked ways, portals and separate parts are allowed and reported as notes. Give an area or room the flag 'isolated' if nothing is meant to lead there.

            'map_space' puts rooms on a map of their own, and 'map_layer' says what kind of place they are. Both can be set for a zone, an area or a room. The Studio's map has tools for all of this: move many rooms, paint terrain and layers, copy floors, place markers and check the map.
          TEXT
          commands: [["redit set map_layer <layer>", "the layer of this room"], ["redit set coords <x> <y> <z>", "where this room is drawn"], ["aedit set map_space <id>", "the map space of this area"],
                     ["draft validate", "check the draft, its map included"], ["map area", "the area as you built it"]],
          examples: [["redit set map_layer interior", "this room is inside a building"], ["redit set coords 3 -2 0", "3 east and 2 south of the middle"], ["redit set coords none", "let its exits decide"]],
          related: %w[building_basics map maps], keywords: %w[coordinates layer space floor marker validation studio map]
        },
        "administration_basics" => {
          title: "Administration", aliases: %w[admin_guide staff], category: "administration", permission: "admin",
          summary: "Running the game: players, saves, restarts.",
          text: <<~TEXT,
            Rooms have no numbers: a list numbers what it found, and 'goto #2' goes to the second. A game may add its own staff tools. The operators' guide (docs/OPERATIONS.md) covers backups, restores and upgrades.
          TEXT
          commands: [["users", "accounts"], ["setrole <user> <role>", "change a role"], ["saveall", "save now"], ["backup", "take a backup"],
                     ["copyover", "restart with new code, nobody disconnected"], ["shutdown", "stop the server"],
                     ["goto <where>", "a room by id or name, a player, an NPC or an object"], ["where [<name>]", "where everyone is, or anything of a name"],
                     ["rooms <words>", "search rooms"], ["restore <player | here | all>", "refill and heal"], ["combatadmin peace", "end a fight"]],
          examples: [["goto npc sentry", "to the sentry"], ["goto 2.sentry", "to the second one"], ["restore here", "everyone in the room"]],
          related: %w[users setrole saveall backup copyover shutdown goto where rooms restore deployment_basics], keywords: %w[staff admin backup restart goto teleport]
        },
        "deployment_basics" => {
          title: "Deploying updates", aliases: %w[deployment deploy updates], category: "administration", permission: "admin",
          summary: "Updating the server from a release on this machine: import, validate, apply, verification and rollback.",
          text: <<~TEXT,
            Put a release (a folder, .zip, .tar.gz or .tar) in deployment/engine/inbox or another approved directory, and import it. Nothing needs the internet; 'update check' and 'update fetch' are for servers with a GitHub repository configured.

            Importing and validating run in the background. Validation tests the staged release on a verified copy of a consistent snapshot of the data, without credentials, sandboxed when the host allows, and must pass before anything is applied. Skipping tests needs a recorded reason.

            Applying deploys exactly the tree that was validated; an approval names that tree's digest and no other, and content pin changes need it too. A verified backup is made first; the release is then activated and verified for the whole window. Until then its previous content and pins are kept: a crash, a failed copyover or a failed verification puts them back. A failure rolls back when the policy allows and the data is compatible; otherwise the server waits for an administrator.

            Migrations need '--approve-migration' and the deployment supervisor: the game stops for maintenance, the supervisor backs up and migrates offline, checks the data and starts the release. Rollback never downgrades data and nothing restores a backup automatically. Under the Landlock sandbox, run the server under bin/yamimud-supervisor. The full guide is docs/DEPLOYMENT.md.
          TEXT
          commands: [["update status", "what is staged, the isolation in force, anything waiting"], ["update import [<file>]", "stage a release from this machine (alone: what there is)"],
                     ["update validate", "test it ('--skip-tests --exception <reason>' to skip)"], ["update ops", "background work in progress"],
                     ["update cancel-op", "stop one, with every process it started"], ["update apply --approve <digest>", "deploy it (or 'update hotboot')"],
                     ["update rollback", "go back to the previous release"]],
          examples: [["update import YamiMUD-Engine-v1.1.0.zip", "first"], ["update validate", "then"], ["update apply --approve <digest>", "then, with the digest it shows"]],
          related: %w[update copyover backup], keywords: %w[deploy update release import rollback github supervisor migration]
        }
      }.freeze

      # What commands' own metadata lacks: examples, related entries,
      # argument notes, requirements.
      COMMANDS = {
        "score" => { examples: [["score", "your overview"], ["score full", "every section"], ["score survival", "one section in full"],
                                ["score customize hide progression", "leave a section out"], ["score customize move stats 1", "put one first"],
                                ["score reset", "back to the defaults"]],
                     related: %w[stats resources equipment getting_started] },
        "look" => { examples: ["look", "look guard", "look in chest"], related: %w[exits map examine], arguments: { "<target>" => "something or someone here" } },
        "say" => { examples: ["say hello there"], related: %w[tell chat emote] },
        "tell" => { examples: ["tell Aria meet me at the gate"], related: %w[say reply chat] },
        "who" => { related: %w[tell chat wizlist] },
        "wizlist" => { examples: %w[wizlist], related: %w[who tell policies] },
        "policies" => { examples: ["policies", "policies 3", "policies fair play", "policies all"], related: %w[wizlist getting_started] },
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
        "prefs" => { examples: ["prefs", "prefs theme muted", "prefs width 100", "prefs reset width"], related: %w[preferences prompt theme accessibility] },
        "prompt" => { examples: ["prompt", "prompt minimal", "prompt custom %{resources} > "], related: %w[preferences prefs] },
        "theme" => { examples: ["theme", "theme high_contrast"], related: %w[prefs color accessibility] },
        "map" => { examples: ["map", "map area", "map world", "map find bank", "map floor +1", "map mark old camp", "map note here bring a rope", "map text"],
                   related: %w[maps map_places map_levels transport route travel exits] },
        "route" => { examples: ["route bank", "route harbor safe", "route island pay", "route save home cottage", "route list"], related: %w[navigation travel map] },
        "travel" => { examples: ["travel bank", "travel harbor avoid swamp", "travel island pay", "travel pause", "travel resume", "travel stop"],
                      related: %w[navigation route map transport], requirements: "a place that is on your map" },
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
        "update" => { examples: ["update import", "update import YamiMUD-Engine-v1.1.0.zip", "update check", "update status", "update fetch", "update fetch v1.2.0 --sha256 <hex>", "update ops", "update cancel-op <op>",
                                 "update validate", "update validate --skip-tests --exception <reason>", "update diff", "update apply --approve <digest>",
                                 "update hotboot", "update schedule 60", "update cancel", "update rollback", "update history", "update reset-attempts", "update config"],
                      related: %w[deployment_basics copyover backup saveall] }
      }.freeze

      def self.all = TOPICS
      def self.command_meta(name) = COMMANDS[name.to_s] || {}
    end
  end
end
