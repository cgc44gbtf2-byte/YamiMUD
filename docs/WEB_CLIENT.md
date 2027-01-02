# The web client

The engine serves a browser client of its own: open `http://<server>:4080/` (`websocket.port`, `websocket.path`). It is plain HTML, CSS and JavaScript from `public/client`, held in memory by the server. There is nothing to build or install, and it loads nothing from anywhere else. Telnet, Mudlet and every other client work as before and are sent nothing new.

- [For players](#for-players)
- [For the game's maker](#for-the-games-maker)
- [What the server sends](#what-the-server-sends)
- [Coming back after a lost connection](#coming-back-after-a-lost-connection)
- [Security](#security)
- [How it is built](#how-it-is-built)
- [What it does not do](#what-it-does-not-do)

## For players

**Signing in.** Give the account name and password, then choose a character. New accounts and characters are made in the terminal: the button under the form goes there.

**The screen.** The game's text is in the middle, and everything can be done by typing. Around it, on a computer:

| Where | What |
|---|---|
| Top | the game, your character, where you are, the connection and its delay, Panels, Settings |
| Left | resources, active effects, statistics, equipment, inventory |
| Right | map, target, who and what is here, party, companions, mount or vehicle, journal |
| Under the text | the fight while there is one, the hotbar, the command line |
| Bottom | communication tabs, and an event log if you turn it on |

A panel is there when it has something to show: effects, party, target, companions, a mount or vehicle, and *Surroundings* (what an unusual place is like, your air, what it does to you, 1.1.5) come and go by themselves. Aboard a vessel its panel also has life support, water, pressure and oxygen in the compartments, and buttons for its orders. Drag a panel by its title, or use the ⋮ that appears on it, to move, resize or hide it. Drag the lines between the parts to change their size. *Panels* turns each on or off, also techniques and money, which start hidden. A title with a + is folded: press it.

**On a phone** the text has the whole width. Under it are your resources, directions and buttons; swipe the buttons for more. In a fight the buttons turn to your techniques. The row at the bottom has five places: *Game*; *Self* (status, items, journal); *Map*; *People* here; and *Talk*. While you type, only the text and the command line stay.

**Hotbar.** It starts with up to six techniques you have learned, then what anyone can do. The pencil at its end, a right click or an empty slot changes a slot: a technique, something you carry, a command for a companion or vehicle, or any command. Drag techniques and items onto it; add up to six pages. A slot shows how long a cooldown has left, what you lack, and why something can't be used now.

**Keys.** With nothing being typed, `1`–`9` press the first row and `Shift`+`1`–`9` the second. `Esc` goes to the command line and back. Function keys, and movement with arrows, WASD or the number pad, are in *Settings → Keys and hotbar*. While you type, keys only type, unless you allow them on an empty line.

**Command line.** `↑` and `↓` go through earlier commands, `Ctrl`+`R` searches them, `Tab` completes commands, techniques, exits, and what is here or carried. `Shift`+`Enter` (or ¶) starts writing several lines: then `Enter` makes a new line and `Ctrl`+`Enter` or *Send* sends them. Aliases (*Settings → Aliases*) can hold several commands separated by `;` and use `$1`…`$9` and `$*`; one alias is never looked for inside another.

**Map.** It fills in as you explore. Choose a room to go there, mark it, bookmark it or write a note; *Places* has your markers, bookmarks, notes and saved routes, and searches the rooms you know. *Go there* is the game's `travel`: one ordinary step at a time over rooms you know, paused by a fight, a closed way, or a move of your own. Alt+M, or the button in the panel, opens the *atlas* over the whole window: local, area, region, world, transport and territories, floors, layers and map spaces, overlays, a legend, drag, wheel and pinch. More: [Maps and navigation](MAPPING.md).

**Talk.** The tabs you use most stay in the row, the others are under *More*. *(1.3.0)* Besides channels there are tabs for quests, companions, vehicles, loot, money, factions and war (*World*) and what characters of the game say. They show what was said about that, and it stays in the main text, too. *Settings → Communication* can take quests, loot, companions, vehicles, money, factions and dialogue out of the main text, each by itself; nothing is taken out unless you say so. Answers to your own commands always stay where you typed them, and fights, survival, the weather and the server's messages can't be taken out.

**Settings** are kept in your browser, for each game and character: the YamiMUD theme and five neutral ones besides the game's own (the game's text, help pages too, takes the colours of the theme), every colour, percentages on bars, fonts, sizes and spacing, how fights are told, communication tabs and notices, logs, and *Accessibility*. *Reset to default* undoes all of it.

**Accessibility.** The text is a live region that a screen reader reads as it comes (all of it, all but ordinary blows, or nothing by itself). Every control has a name and can be reached with `Tab`. Bars say their numbers, and "low". Lines of a fight have a sign as well as a colour. There are palettes for two kinds of colour blindness, a high contrast theme, reduced motion, and *Plain text only*, which hides every panel.

**Logs** are off until you turn them on, stay in your browser, keep the last 4,000 lines of each kind, and can be saved as text or cleared. Passwords, and what staff commands and staff channels say, are never logged.

The earlier, simpler client is still at `/classic`.

## Browsers

Any browser of the last few years: Chrome, Edge and what is built on them from 111, Firefox from 113 (a small thing in the Studio's layout needs 121), Safari from 16.2. The scripts are plain ES2020 without anything to build, and nothing comes from another address, so blockers of trackers have nothing to block.

**DuckDuckGo's own browser** has no engine of its own. On Android and Windows it shows pages with Chromium's, on iPhones and Macs with Apple's WebKit. It has no messages on the desktop, so that setting is not shown there. Its fire button wipes what the client keeps in the browser: settings, layouts, aliases, chat logs. Characters, map markers and notes are on the server and are not touched. The same holds for private windows, which forget when they are closed. Where a browser allows nothing to be stored, the client works and forgets.

**How each was checked** *(1.1.7)*

| | |
|---|---|
| Firefox 161 on Linux | every part of the client and the Studio's map and environment tab in Playwright's Firefox; the walk through the game in Firefox itself |
| Safari 27 on a Mac | every part in Playwright's WebKit, on Linux and on a Mac; the walk in Safari itself, on macOS 15. The Macs that GitHub lends have no graphics that Safari can draw maps with, so the maps were seen in WebKit and on the iPhone only |
| Safari 26 on an iPhone and an iPad | the walk, in Apple's simulator. Taps and letters were given by a script, for the simulator's driver loses some; no fingers and no real telephone |
| Android 15: Chrome, Firefox 162, DuckDuckGo's app 5.308 | the walk, in Google's emulator, with taps and the keyboard. No real telephone |
| Chrome 158 and 159 | everything, by mouse, keyboard and touch, at desktop and phone sizes |
| DuckDuckGo on Windows, iPhone and Mac | not the apps themselves. They show pages with Chromium's engine and Apple's; the same tests ran in those, and in Chromium with the app's identification, no notifications, Global Privacy Control, and storage that is wiped while the page is open |

There are two kinds of tests. The ones in `test/webclient/browser.js`, `studio_map.js` and `studio_environs.js` play the server themselves and look at every part. They need Playwright, and run in its Chromium, Firefox and WebKit:

```sh
YAMIMUD_BROWSER=firefox ruby -Ilib -Itest test/integration/test_webclient_browser.rb
YAMIMUD_BROWSER=webkit  ruby -Ilib -Itest test/integration/test_webclient_browser.rb
```

`test/webclient/real.rb` *(1.1.7)* takes a browser as people have it and a real server, and walks through the game: a new account, commands, the hotbar, panels, maps, settings, coming back, the Studio. It needs only the browser and its driver, and leaves pictures in `results/`:

```sh
ruby test/webclient/real.rb firefox           # geckodriver
ruby test/webclient/real.rb safari            # on a Mac; once: sudo safaridriver --enable
ruby test/webclient/real.rb iphone            # Safari in Xcode's simulator; also: ipad
ruby test/webclient/real.rb android-chrome    # a telephone or emulator on adb; also: android-firefox, android-duckduckgo
```

Who has none of these can let GitHub run all of it: `.github/workflows/browsers.yml`, under *Actions* → *browsers* → *Run workflow*. It starts only by hand, and nothing in the engine, its tests, its releases or its updates asks for it. What came of it is on the page of the run and on the branch `browser-results`.

`test/integration/test_browsers.rb` needs no browser. It fails when a script or style sheet begins to use something that only one browser has.

## For the game's maker

A content pack gives the client the game's name, words and look:

```ruby
web_client title: "Stars of Kell", tagline: "Far from home", emblem: "SK",
           welcome: "New here? Make an account in the terminal.",
           terms: { inventory: "Hold", party: "Crew", quests: "Orders" },
           channels: { bazaar: :trade }

web_theme :nebula, name: "Nebula", base: :science_fiction, default: true,
          colors: { background: "#05070d", panel: "#0c1420", accent: "#66ccff", accent_text: "#04121a" },
          combat: { you_hit: "#7fd88f", telegraph: "#ffd75e" },
          resources: { mana: "#4a7dff", shield: "#4fb0b8" },
          rarity: %w[#a8a8a8 #7fc97f #74a9e0 #b98be0 #e0b45c #ee8578 #6cd0d6],
          text: { bcyan: "#7fe0f5", cyan: "#8fc3d6" },
          font: :sans, text_font: :mono
```

| Setting | Values |
|---|---|
| `base` | the preset it changes: `yamimud`, `dark_fantasy` (used if none is named), `classic_terminal`, `high_contrast`, `science_fiction`, `minimalist` |
| `colors` | `background surface panel raised border border_strong text muted accent accent_text button button_text link good warn bad info terminal terminal_text input focus` |
| `combat` | the marks beside lines of a fight, by [presentation role](PRESENTATION.md#combat-presentation): `you_hit hit_you companion ally hostile others heal critical miss dodge parry block absorb interrupt ability enemy_ability telegraph boss environment vehicle status transform defeat reward` |
| `text` | what the plain colours of the game's text look like: `black red green yellow blue magenta cyan white`, and the bright ones with a `b` before (`bcyan`: room names and headings) |
| `resources` | a colour by resource id; `rarity`: up to 12, lowest tier first |
| `font`, `title_font`, `text_font` | `clean angular mono` (the client's own: Instrument Sans, Tektur, JetBrains Mono), `system sans serif rounded` (the device's) |
| `terms` | `resources statistics effects equipment inventory map occupants target party companions vehicle journal quests achievements proficiencies techniques wallet round settings` |
| `channels` | the tab of a channel: `general tells party faction trade roleplay system` |

Colours are `"#rrggbb"`. Anything else (a style sheet, an address, a script, an unknown name) is refused when the pack is checked. Players may still choose another theme. `webclient` in the [configuration](reference/CONFIGURATION.md#webclient) comes before what packs say.

Resources, statistics, techniques, slots, item kinds, conditions and channels are shown as the server names them; none is assumed.

**The YamiMUD look.** While the game goes by the engine's name (`server.name` or `webclient.title` is "YamiMUD"), the client shows the YamiMUD logo and starts in the `yamimud` theme: the black, ruby and white of the logo. "YamiMUD II" and the like keep the gem beside their own name. A game with another name, or an `emblem`, shows nothing of it and starts in Dark Fantasy or its own `default: true` theme. Every theme stays there to choose. Telnet and other clients get the same colours from the [presentation theme](PRESENTATION.md#themes) of that name, and the Studio has it too. The logo as a file: [yamimud-logo.svg](images/yamimud-logo.svg).

**Actions of your own.** The commands offered for something carried come with the item. A pack adds to them:

```ruby
on :web_actions do |e| # actor, entity, ref, actions
  e[:actions] << ["Light", "light #{e[:ref]}"] if e[:entity].flag?("torch")
end
```

**References.** `@4f0c2b91d3aa` may stand wherever a command takes the name of something seen or carried ([`WebUI::Reference`](../lib/yamimud/webui/reference.rb)). It means exactly that thing or nothing, so a button can't act on the wrong one of two swords. Each player has their own, they say nothing about internal ids, and for people they are the references of `Room.Occupants`.

**Another client.** `websocket.client_file` serves an HTML file of your own instead; `websocket.serve_client: false` serves none.

## What the server sends

The client uses the packages every GMCP client can have ([Protocols](PROTOCOLS.md)): `Char.*`, `Room.Info`, `Comm.Channel.*`, `Party.*`, `Companion.*`, `Achievements.*`. What a graphical client needs besides is in `Yami.UI.*`, sent only to a client that says `Yami.UI.Hello` or declares `Yami.UI` (over the `gmcp.mudstandards.org` WebSocket subprotocol: text frames are messages, binary frames the game's text).

| From the server | What |
|---|---|
| `Welcome` | the game's name, words, themes and channel tabs |
| `Characters` | the account's characters, at the menu |
| `Character` | a character is entering: forget the one before |
| `Commands`, `Controls` | the commands this account may use, for completion and for buttons |
| `Line` | what the next text frame is: `{"c": "combat", "k": "you_hit", "crit": true}`, `{"c": "chat", "ch": "say"}`, `prompt`, `system`, `staff`; *(1.3.0)* `quest`, `loot`, `companion`, `vehicle`, `economy`, `faction`, `dialogue`, `environment`, `survival`, with `"r": true` on answers to one's own commands ([what a line is about](PRESENTATION.md#what-a-line-is-about)) |
| `Room` | who and what is here, each with a reference, its kind and commands that suit it |
| `Items` | details of what is carried and worn: `set` (new or changed) and `del` |
| `Effects`, `Techniques`, `Vehicle`, `Quests` | effects with the moment they end; costs and why not; a machine's or mount's own statistics; objectives and progress |
| `Areas`, `Map`, `Here`, `Rooms`, `Forget` | the explored map: areas and zones, one area in parts, where the character is, rooms that changed, rooms to take off ([rows](MAPPING.md#gmcp)) |
| `Places`, `Travel`, `Others`, `Transport`, `Overlay`, `Found`, `Route` | own markers, bookmarks, notes and routes; the journey under way; party and companions; services known; an overlay; answers to a search and a route |
| `Resume`, `Resumed`, `Closed` | reconnecting |

| From the client | What |
|---|---|
| `Hello {"v": 1, "resume": key?, "cols": n?}` | asks for these messages; `cols`: how many characters fit on a line of its text *(1.2.0)* |
| `Size {"cols": n}` | the same when it has changed: pages with columns, rules and bars are laid out for that width, at least 40; prose it wraps itself *(1.2.0)* |
| `Map {"area": key, "page": n}`, `Find {"q": words}`, `Route {"to": number, "mode": m, "avoid": [], "pay": false, "id": n}`, `Overlay {"area": key, "overlay": id}`, `Transport` | explored rooms of an area, rooms by name, the way to one, what lies over the map, services |
| `Sync` | everything again |

What is around a player is looked at again after each of their commands and every `webclient.refresh` seconds, and only what differs is sent. Requests above `webclient.requests_per_second` are dropped.

**What is never sent:** rooms not explored, and the numbers of rooms behind ways not yet taken; hidden ways, and secret ones not found; rooms marked `no_map`; private property to those who may not enter; people a character does not perceive, or who someone in disguise is; an ordinary opponent's numbers; another player's items; internal ids of people.

## Coming back after a lost connection

On entering the game a web client is given a random key, kept in the page's memory only. If the connection is lost it reconnects by itself, waiting longer each time, and shows the key once instead of the password. The server keeps only the key's digest; it opens one session, for one account and character, and is replaced each time. It dies with `quit`, a kick, a takeover by another connection, a ban, a change of password, a restart of the server, and `webclient.resume_minutes` (15; 0 turns this off) after the connection was lost. Reloading the page means signing in again.

Everything shown is then sent anew, and nothing typed is ever sent a second time: what was on its way when the connection broke is lost, and the player sees that it broke. A hot reboot keeps the connection; the client is told of its character anew and goes on.

## Security

- **No markup from the game.** Text reaches the page as text; no source uses `innerHTML`, `eval` or the like (`test_webui_assets.rb` holds that). Escape sequences other than colours are dropped, as are characters that reverse text.
- **Content policy.** The page is served with `default-src 'none'`, scripts and styles only from this server, connections only to this host, no frames, no forms.
- **Only listed files** can be fetched. A request names an entry of a fixed table, not a path.
- **Every action is a command line**, through the dispatcher with its permissions, combat rules and rate limits. The client checks nothing on the server's behalf.
- **Passwords** go into one message and are gone from the page. The hidden input of the terminal's own prompt is never kept. `password` and `bootstrap` lines stay out of history and logs.
- `security.allow_plaintext_login: false` now also refuses `Char.Login.Credentials` over an unencrypted connection.
- Fetching the page does not count against `security.connections_per_minute` (up to six times as many).

For players outside your own network use `wss://`: `websocket.tls: true`, or a proxy in front.

## How it is built

**Typefaces** are in `public/client/fonts`: JetBrains Mono for the game's text, Instrument Sans for the interface, Tektur for titles. The engine serves them itself, so every device shows the same letters. They are the work of their own authors under the SIL Open Font License, whose texts are beside them; the license of YamiMUD does not cover them.

`public/client/js/*.js` are joined in the order of `WebUI::Assets::SCRIPTS` when the server starts: `core` (elements, storage, one redraw a frame), `settings`, `store` (what the server said), `net`, `ansi`, `terminal`, `chat`, `input`, `hotbar`, `panels`, `map`, `login`, `main`. Change a file and restart to see it. On the server: `lib/yamimud/webui/`.

Lines kept (3,000 unless changed), messages, history, logs and maps held are all bounded. A panel changes only the elements whose values changed, and only while it can be seen.

Tests: `test_webui.rb` (the server's side, against the world), `test_webui_assets.rb`, `test_webui_theme.rb`, and `test_webclient_browser.rb`, which drives the client in Chromium where Node.js and Playwright are installed (only for that test) and is skipped elsewhere.

## What it does not do

- Buttons suggest; they don't know every rule. One may be offered and then refused by the game, in words.
- Accounts and characters are made in the terminal, not in forms.
- No sound. The engine's `Client.Media` is for clients that take it.
- Rooms without coordinates are drawn by the directions between them; where a world bends, the drawing shifts a room.
- Settings, marks, notes and logs belong to one browser. They are not carried to another.
- Real Firefox, Safari and DuckDuckGo were not run when this version was made ([what was](#browsers)).
