# Benchmark results

Raw output of the scripts in `bench/`, as they wrote it. The documents
(docs/*.md) quote these files; a number in a document without a file here
behind it is an estimate and is labelled as one.

## Names and the "version" field

A file is named after the script, the release series it belongs to and the
variant, e.g. `vehicles-0.15-1000.json` (bench/vehicles.rb, the 0.15 series,
1,000 active vehicles). Files without a series in their name (`studio.json`,
`capacity-3s.json`, ...) are older baselines.

`"version"` is `YamiMUD::VERSION` of the code that produced the file, written
by the script at run time: it says exactly which code was measured, and is
never edited afterwards.

The vehicle results were re-measured for 0.15.4: they had been produced
during 0.15.0 development before the version was bumped, and carried
"0.14.0". They now carry "0.15.4" and docs/VEHICLES.md quotes the new run.

Older files whose series and version differ, kept as measured (each was run
during development of the named series, before its version bump; the
code measured is the one the file says):

| file | version | measured during |
|---|---|---|
| autonomy-0.11.json | 0.10.0 | 0.11 development |
| resources-0.12-unconnected.json | 0.11.0 | 0.12 development |
| stats-0.11.json, stats-0.11-baseline.json, stats-0.11-baseline-gc-tuned.json, stats-0.11-gc-tuned.json, stats-0.11-idle.json | 0.10.0 | 0.11 development |
| stats-0.12.json | 0.11.0 | 0.12 development |
| combat-scenarios-0.14.json | (none) | 0.14; the scenario runner didn't write a version |

`test/unit/test_bench_results.rb` checks that every other file's version
belongs to the series in its name, so a new mismatch fails the suite.

## Re-running

Each script prints its usage at the top of the file. The vehicle results:

    ruby bench/vehicles.rb --active 1000 --persistent 10000 --seconds 30 --out bench/results/vehicles-0.15-1000.json
    ruby bench/vehicles.rb --active 100 --persistent 10000 --seconds 30 --drones 20 --ships 5 --mech-pairs 10 --mixed 10 \
      --out bench/results/vehicles-0.15-100.json
    ruby bench/vehicles.rb --disabled --out bench/results/vehicles-0.15-disabled.json

Results depend on the machine; the documents say which one was used.

## Economy (0.20.0)

`economy-0.15-<size>.json` is 0.15.8 (a clean tree, the baseline the 0.20
economy is compared with), `economy-0.20-<size>-off.json` 0.20.0 without the
economy pack and `economy-0.20-<size>-on.json` 0.20.0 with it, for sizes
small, medium and large; the large ones were run twice (`-run2`). All were
run one after another on the same machine with the same `bench/economy.rb`:

    ruby bench/economy.rb --size large --seconds 20 [--economy] --out bench/results/<file>

docs/ECONOMY.md#performance tabulates them.

`ips-1.0.30.json` *(1.0.30)*: the sixteen scenarios of `bench/ips.rb`, measured by GitHub's machine in the Tooling workflow
([docs/DEVELOPMENT.md](../../docs/DEVELOPMENT.md#speed-and-memory)). Compare with it only on the same kind of machine.

`triggers.txt` *(1.3.0)*: `ruby bench/triggers.rb`, what triggers, conditions and timers cost
([docs/TRIGGERS.md](../../docs/TRIGGERS.md#measured)).
