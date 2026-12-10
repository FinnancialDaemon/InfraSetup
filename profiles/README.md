# Saved settings profiles

This folder is **not** `setup.sh --profile` (that chooses an install profile: server, workstation, full, wsl). Here a profile is a person's saved settings.

A profile holds one person's choices that do not depend on a machine, so a new machine can be set up the same way.
**It is not a recommendation and not a default.** Setup never applies a profile; it is applied only when you name it.
Everyone who can read this repository can read what is in it.

```sh
bin/finndaemon profile apply profiles/owner                       # dry run (default)
bin/finndaemon profile apply profiles/owner --yes                 # set what is missing
bin/finndaemon profile apply profiles/owner --yes --replace       # also overwrite values that differ
bin/finndaemon profile apply profiles/owner --only data,news      # sections: data, news, analysts, registrar
```

The feeder instance is `paper` unless you pass `bin/finndaemon --instance NAME profile apply ...`; it is printed first.
A dry run changes no setting, but the first read on a new machine makes the programs create their empty databases.
The saved Analysts settings include its spending limits (8 USD a day, 50 cents counted per wake) and the Registrar files a
simulated notional of 1000: no account balance or capital is stored.

Order on a new machine: `setup.sh`, then `bin/finndaemon pg start`, then this command, then the manual steps it prints.

- Existing values that differ are kept and reported (`KEPT`) unless you pass `--replace`; a replaced file is backed up.
- List members and domains are only added, never removed. Rules are only added.
- A launcher that is already set is left as it is (its command cannot be read back).
- `setup.sh` options such as `--suggested-tickers` store example values first; the dry run shows them as `KEPT`.
- A new radar profile version restarts the radar scoreboard.

## What is never in a profile
Tokens, provider keys, connection strings, the contact address, broker capital, collected data, theses, the radar log.
The Registrar rules and gate commands are printed for you to run (`MANUAL`).

## `owner/`
Exported from the owner's Mac on 2026-11-25. `profile.json` (DataFeeder, NewsFeeder, Analysts), `lens.md`,
`radar_profile.json`, `registrar/` (universe, predictor, rules, gate; the files keep their "EXAMPLE" notes).
The export was a one-off: edit these files by hand when your choices change
(2026-11-25: `min_span_multiple` 50 added to the radar profile).

The launcher model names, budget, timeout and cron time are `setup.sh` flags: see `docs/WSL_QUICKSTART.md`, step 4.
