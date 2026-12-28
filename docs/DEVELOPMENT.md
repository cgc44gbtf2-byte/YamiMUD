# Development tools

*(1.0.30)* Running YamiMUD needs Ruby and nothing else. These are the gems and tasks for working on it.

## Every day

| To | Type |
|---|---|
| install the gems | `bundle install` |
| run the tests | `rake test:parallel` (or `rake test`, `rake test:unit`, `rake test:integration`) |
| run some of them | `FILES="test/unit/test_combat*.rb" rake test:parallel` |
| run them on the other reactor | `YAMIMUD_TEST_SELECTOR=select rake test:parallel` (`epoll` is the default on Linux) |
| see what the tests cover | `bundle exec rake test:coverage` |
| check the content packs | `STRICT=1 rake content:check` |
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

`Gemfile.lock` works on Ruby 3.1, 3.2 and 3.3. Some gems compile when installed: on Ubuntu, `apt install build-essential libyaml-dev`.

Without the gems everything still runs: tests that need one are skipped, `docs:api` uses the RDoc that comes with Ruby, and the measuring tools use Ruby's own counters and say so.

### Gems and servers

A server never needs `bundle install`. Before it installs an update, it checks that every gem in the release's `Gemfile.lock` is on the machine, so `Gemfile` and `Gemfile.lock` are marked `export-ignore` in `.gitattributes`: GitHub leaves them out of what the server downloads. Keep those two lines.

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

## Coverage

`bundle exec rake test:coverage` runs the suite in parallel and puts the workers' results together in `coverage/index.html`, with a summary by system and the least covered files of the critical ones (saving, networking, permissions, economy, updates, pack APIs). There is no minimum to reach: it shows where tests are thin.

- `FILES=...` narrows it, as above.
- Content packs count too, on Ruby 3.2 and later.
- Servers that tests start as separate processes (hot reboot, crash and supervisor tests) are not counted, so those areas are better tested than their number says.

## Speed and memory

Sixteen scenarios, from a typed command to loading a pack: `ruby bench/ips.rb --list`. They run the Ashen Dominion in a temporary folder, never in a live server.

```sh
bundle exec rake "bench:ips[combat gmcp]"
SAVE=bench/results/ips-1.0.30.json bundle exec rake bench:ips
COMPARE=bench/results/ips-1.0.30.json bundle exec rake bench:ips
bundle exec rake "bench:memory[npc_spawning]"      # with where it allocates
SOAK=20000 bundle exec rake "bench:memory[combat]" # does it grow?
```

Compare results of one machine and one Ruby only; the tool says when they differ. The older, larger benchmarks stay as they were ([OPERATIONS.md](OPERATIONS.md), `bench/results/README.md`).

## Tests and the internet

No test can reach it: `test/test_helper.rb` lets Ruby's HTTP connect to this machine only, so Telnet, WebSocket and Studio tests work and anything else fails at once. GitHub and the deployment webhook are tested with pretend answers (`test/unit/test_external_http.rb`): good ones, time-outs, nonsense, rate limits and outages.

## Auditing gems

`bundle exec rake audit` fetches the current list of known vulnerabilities (ruby-advisory-db) and checks `Gemfile.lock`. `UPDATE=0` uses the list fetched last time. GitHub runs it for every pull request and once a week.

When it finds something:

1. `bundle update <gem> --conservative`, run the tests, and commit `Gemfile.lock`.
2. No fixed version yet: see whether the way it is used here is affected. If not, add the advisory to `.bundler-audit.yml` with the reason and a date to look again. If it is, take the gem out until there is one; the server doesn't need it.

Two advisories are passed over today, both for tools that never reach a server; `.bundler-audit.yml` has the details. simplecov 0.22 trusts the result files it reads: ours are written by our own test run a moment before. RDoc 6's documentation server has a fault on Windows: we only write files with it. simplecov's fix needs Ruby 3.3, and YamiMUD still supports 3.1.

A server never asks this or any other service in order to start.
