# Development tools

Running YamiMUD needs Ruby and nothing else. These are the gems and tasks for working on it.

## Every day

| To | Type |
|---|---|
| install the optional gems | `export BUNDLE_GEMFILE=contrib/dev/Gemfile; bundle install` |
| run the tests | `rake test:parallel` (or `rake test`, `rake test:unit`, `rake test:integration`) |
| run some of them | `FILES="test/unit/test_combat*.rb" rake test:parallel` |
| run them on the other reactor | `YAMIMUD_TEST_SELECTOR=select rake test:parallel` (`epoll` is the default on Linux) |
| see what the tests cover | `bundle exec rake test:coverage` |
| check everything quickly (a minute) | `rake validate:quick` |
| check everything before a release | `rake validate` |
| check the content packs | `STRICT=1 rake content:check` |
| make the release archives | `rake release` |
| regenerate the command list and references | `rake docs` |
| make the API pages | `rake docs:api` |
| make everything, the web site included | `bundle exec rake docs:all` |
| measure speed | `bundle exec rake bench:ips` |
| measure memory | `bundle exec rake bench:memory` |
| check the gems for known vulnerabilities | `bundle exec rake audit` |

How much to test for which change: [TESTING.md](TESTING.md#how-much-to-run).

## The gems

| Group | Gems | For |
|---|---|---|
| runtime | none | |
| `presentation` (optional) | kramdown, rouge | Markdown as HTML, coloured code |
| `localization` (optional) | i18n | [another language than English](LOCALIZATION.md) |
| `development` | rake, rdoc, benchmark-ips, memory_profiler, bundler-audit | documents, measuring, auditing |
| `test` | minitest, rake, simplecov, webmock | coverage, pretend web services |

The optional groups are left out unless asked for:

```sh
bundle config set --local with "presentation localization"
bundle install
```

The versions are locked in `contrib/dev/Gemfile.lock`. Some gems compile when installed: on Ubuntu, `apt install build-essential libyaml-dev`.

Without the gems everything still runs: tests that need one are skipped, `docs:api` uses the RDoc that comes with Ruby, and the measuring tools use Ruby's own counters and say so.

### Gems and servers

A server never needs `bundle install`. The list of development gems is in `contrib/dev/`, out of a server's way: before it installs an update, a server checks that every gem named by a `Gemfile` in the release's own folder is on the machine. Should you keep one there, `.gitattributes` keeps it out of the archives `rake release` makes.

To use an optional gem on a server, install it for the Ruby that runs the game (`gem install i18n`) and restart.

Nothing under `lib/` loads a development gem: coverage, profiling and pretend web services exist only under `test/` and `bench/`.

## Documentation

- `rake docs:api`: classes, methods and the public guides in `docs/generated/api/`. The same without the guides: `bundle exec rdoc --op docs/generated/api lib`.
- `rake docs:html`: the guides, references and changelog as a web site in `docs/generated/site/`. Needs the `presentation` group.
- `rake docs:private`: the Ashen Dominion's own code, in `docs/generated/private/`. For yourself, not for publishing.
- `rake docs:private_html`: the web site with the game's own document and past reports added, in `docs/generated/private-site/`. Every page is marked private. Not for publishing.
- `rake docs`: the Markdown the repository keeps ([COMMANDS.md](COMMANDS.md), [the references](reference/API_REFERENCE.md), [INDEX.md](INDEX.md)), as before.

None of them starts a server or reads its configuration or data. `docs/generated/` is not kept in the repository. The public pages leave out game content, configuration, player data and logs.

The Markdown pages are safe for text people wrote: HTML in it is shown as text, attributes are dropped and links may only go to web and mail addresses (`YamiMUD::Presentation::Markdown`).

**Where they may write (1.0.32).** A generator empties its directory first. It accepts only one that is new, empty, or that a generator made before (a `.yamimud-docs` file in it says so, and whether it is public or private); it refuses the source tree, your home directory, anything holding either, symbolic links, and private pages where public ones are or the reverse. Refusing deletes nothing. `bin/gen-docs-html OUT_DIR` writes elsewhere under the same rules. When you publish the site, publish `docs/generated/site` itself, never all of `docs/generated`.

**Writing comments.** Say what a method is for and what it returns; then parameters as `name:: what`, what it raises, and an example indented by two spaces. A class says what holds for all its methods: threads, saving, permissions, and whether it is public ([ENGINE_API.md](ENGINE_API.md#what-is-public)).

## Validating a release

Everything runs on this machine; no outside service takes part and nothing is uploaded.

1. `rake docs api:manifest` if commands, settings or the public API changed.
2. `rake validate`. It stops at the first failure:
   - every Ruby file compiles;
   - the configuration loads;
   - the default packs, then all 24, load strictly (no errors, no warnings);
   - the public API and the documents match the code;
   - the whole test suite, on epoll and again on `IO.select`, in parallel processes;
   - `rake release`: the archives are made in `dist/`, extracted with the server's own extractor and compared with the tree byte for byte.
3. The logs of the test workers are in `tmp/`. A skipped test says why: `ruby -Ilib -Itest <file> -v`.

`rake validate:quick` is the first half, without the suite. On another Ruby: `ruby-3.1 -S rake validate`. The suite needs no gem; Node, when present, adds the Studio and browser client tests; Landlock tests need a kernel that has it.

A game kept beside the engine brings its own tests: copy both into one folder and run its files with `FILES="test/unit/test_mygame*.rb" rake test:parallel`.

## Coverage

`bundle exec rake test:coverage` runs the suite in parallel and puts the workers' results together in `coverage/index.html`, with a summary by system and the least covered files of the critical ones (saving, networking, permissions, economy, updates, pack APIs). There is no minimum to reach: it shows where tests are thin.

- `FILES=...` narrows it, as above.
- Content packs count too, on Ruby 3.2 and later.
- Servers that tests start as separate processes (hot reboot, crash and supervisor tests) are not counted, so those areas are better tested than their number says.

## Speed and memory

Sixteen scenarios, from a typed command to loading a pack: `ruby bench/ips.rb --list`. They run all the bundled packs in a temporary folder, never in a live server.

```sh
bundle exec rake "bench:ips[combat gmcp]"
SAVE=bench/results/ips-1.1.0.json bundle exec rake bench:ips
COMPARE=bench/results/ips-1.1.0.json bundle exec rake bench:ips
bundle exec rake "bench:memory[npc_spawning]"      # with where it allocates
SOAK=20000 bundle exec rake "bench:memory[combat]" # does it grow?
```

Compare results of one machine and one Ruby only; the tool says when they differ. The older, larger benchmarks stay as they were ([OPERATIONS.md](OPERATIONS.md), `bench/results/README.md`).

## Tests and the internet

No test can reach it: `test/test_helper.rb` lets Ruby's HTTP connect to this machine only, so Telnet, WebSocket and Studio tests work and anything else fails at once. GitHub and the deployment webhook are tested with pretend answers (`test/unit/test_external_http.rb`): good ones, time-outs, nonsense, rate limits and outages.

## Auditing gems

`bundle exec rake audit` fetches the current list of known vulnerabilities (ruby-advisory-db) and checks `contrib/dev/Gemfile.lock`. `UPDATE=0` uses the list fetched last time. It is the one task that needs the internet; run it when you like.

When it finds something:

1. `bundle update <gem> --conservative`, run the tests, and keep `Gemfile.lock`.
2. No fixed version yet: see whether the way it is used here is affected. If not, add the advisory to `.bundler-audit.yml` with the reason and a date to look again. If it is, take the gem out until there is one; the server doesn't need it.

Two advisories are passed over today, both for tools that never reach a server; `.bundler-audit.yml` has the details. simplecov 0.22 trusts the result files it reads: ours are written by our own test run a moment before. RDoc 6's documentation server has a fault on Windows: we only write files with it. simplecov's fix needs Ruby 3.3, and YamiMUD still supports 3.1.

A server never asks this or any other service in order to start.
