# Saved data from earlier releases

Each directory holds a data directory written by that release's own code,
through real logins and commands where they work, and its engine API where a
command can't name a stranger. It was saved and shut down cleanly.
`test/integration/test_upgrades.rb` boots the current engine on a copy of
each and checks that nothing was lost.

| Release | Schema | What is in it |
|---|---|---|
| 0.27.0 | 9 | Owner Kira (account Keeper); player Pia (account Pia, password secret123) with 750 crowns in coins, a wielded steel sword, a jeep she owns, a wolf pup (stowed, she was logged out) |
| 1.0.0 | 10 | The same, written by 1.0.0 |

Content packs when written: example worldkit rpg resources equipment
advancement combat appearance effects vehicles economy companions; start room
sanctum:hall.

To add one from a release: copy `make_fixture.rb` into that release's
`test/integration/`, then run
`FIXTURE_OUT=/path/data ruby -Itest test/integration/make_fixture.rb`. Copy
the data directory here under the release's number, without `yamimud.lock`
and the `.*.prev` files, and add a row above.
