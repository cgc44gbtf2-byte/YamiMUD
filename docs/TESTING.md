# Testing

The whole suite runs with the Ruby standard library (`minitest`, `rake`).

```sh
rake test               # everything (~270 s): 548 runs, about 300,000 assertions, no warnings (also with RUBYOPT=-W2)
YAMIMUD_TEST_SELECTOR=select rake test   # same suite on the IO.select fallback reactor
rake test:unit          # subsystems in isolation
rake test:integration   # real TCP clients against a live engine
```

Protocol tests use a scripted client that behaves like Mudlet: it answers negotiation, cycles MTTS, decompresses MCCP2 and collects GMCP, MSDP and MSSP. They cover negotiation, every GMCP message, GMCP auto-login, MSDP reporting, MSSP over Telnet and plain text, TLS sessions and garbage handshakes, and malformed GMCP/MSDP payloads. Copyover tests run the real launcher as a child process. They check that a Mudlet-style client, a plain client and a not-yet-logged-in client survive a hot reboot with new code loaded and MCCP renegotiated, that a TLS player reconnects to their link-dead character, that a broken content pack aborts the copyover safely, and that nothing is logged as an error.

Vehicles (docs/VEHICLES.md#tests) are tested at unit level (every required property of the milestone), over Telnet/GMCP and through the Studio. Combat (docs/COMBAT.md#tests) is tested at unit level (including property, fault-injection and stress tests and the controller/combatant separation), over Telnet/GMCP, through the Studio, and with the real launcher (SIGKILL recovery, copyover). Resources (docs/RESOURCES.md#tests) are tested at unit level, over Telnet/GMCP/MSDP, through the Studio, offline, and with the real launcher (SIGKILL recovery, copyover). Statistics (docs/RPG.md#tests) are tested at unit level, over Telnet/GMCP/MSDP, through the Studio, and with the real launcher (SIGKILL recovery, copyover). The World Building Studio is tested over real HTTP: authentication, CSRF, authorization across universes, draft isolation, concurrent editing, undo/redo, publishing, rollback and the background paths ([docs/STUDIO.md](STUDIO.md#testing)). Other integration tests cover account and character creation, multi-player communication, doors, containers, online building that survives a restart, crashing commands (exceptions, `exit`, stack overflow) not affecting other players, garbage, flood and oversized input, abrupt disconnects, link-dead and reconnect, session takeover, login lockout, permission enforcement, kick and ban, graceful shutdown, journal crash recovery and the data-directory lock.

## Randomized stability runs

`test/unit/test_stability.rb` drives combat alone; vehicles, mounts, crews, docking, towing, remote control and fights together; and equipment (spawning, giving, dropping, bags, wearing, wear and breakage, repair, enhancement, sockets, crafting and cancelling, splitting stacks, salvage, loot, binding, deaths with corpses, logouts and logins) with item conservation checked across each restart, through random sequences of operations (including saves and restarts), checking invariants after every step: no exception, no reference to anything gone, every occupant listed where its own record says, combat and vehicle control agreeing, engagements consistent, nobody enclosed in a vehicle engaged as a person, resources within bounds, no duplicate entity. On a failure it prints the last operations. Widen the runs with `FUZZ_SEEDS=25 FUZZ_OPS=600 ruby -Ilib -Itest test/unit/test_stability.rb`. The same file holds a regression test for each problem those runs found.
