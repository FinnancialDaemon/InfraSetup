# Cross-component integration suite (layers 1 and 2)

Real throwaway daemons of the seven services, driven only through their own CLIs and REST. Nothing here touches the owner's installs.

## Run

```
RUNNER=/Users/<user>/FinnancialDaemon/Analysts/.venv/bin/python     # any python with pytest; the components use their OWN venvs
cd /Users/<user>/FinnancialDaemon/InfraSetup
$RUNNER -m pytest tests/integration -m interfaces        # layer 1
$RUNNER -m pytest tests/integration -m interop           # layer 2
$RUNNER -m pytest tests/integration -m "not slow"        # everything but the 66 s grace test
$RUNNER -m pytest tests/integration -rsx                 # show skips and xfails (the REAL FINDINGs)
```
Markers: `interfaces`, `interop`, `server_workflow`, `full_workflow` (layers 3 and 4, added later on this harness), `slow`.
Whole run: about 2 minutes (1 for the slow test).

## Prerequisites
- Sibling repos under `~/FinnancialDaemon` (override with `FINN_INTEGRATION_ROOT`), each with `.venv`, on the expected branch (a different branch makes that component SKIP with the reason): DataFeeder, NewsFeeder, EventHub, Screener `v2.1-token-flags`; Registrar `v2.1-hub-rules`; Predictor `build-predictor`; Desk `v2.1-hosts`; Analysts `v2.1-operator-tools`.
- Homebrew `postgresql@17` (`FINN_INTEGRATION_PG_BIN` to override): a throwaway cluster is made per session (trust auth, 127.0.0.1, free port, socket dir `/tmp/fi-XXXX`). Without it the PostgreSQL services (Screener, Registrar-Hub, Predictor, Desk) SKIP; DataFeeder, NewsFeeder and EventHub run on SQLite.
- Screener, Desk and Analysts have no console script in their venvs: the harness runs `python -m screener|desk` and `finn.cli.main` from their own venvs (Desk with `PYTHONPATH=Desk/src`).

## Harness (`harness.py`, `conftest.py`)
- `Comp` = one service: its own throwaway home, a free port (59000-59999, never 8701-8708/8714/8804/8808), `cli()`, `token()` (the service's own `tokens|token` group), `start()/stop()`, log in the tmp dir. `Comp.make_token(NAME, scopes=, ttl=)` creates a token with `--file` and returns the PATH; `Http(base).get(path, token_file)` reads the file at call time. Token values are never printed or logged.
- `world` (session fixture): PostgreSQL + seven services + synthetic data; `world.comp(name)` skips with the reason when a component could not start; `world.tokens[name]` is a read token file; `svc` fixture iterates the seven services.
- `make_wrappers()` + `finn()` run `finn user ...` with a PATH that resolves the eight service CLI names to the throwaway services (role `owner`, `FINN_AGENT_ROLE`).
- Synthetic data: `synthetic_bars` (seeded random walk, not market data), `seed_datafeeder` (bars, bars_log), `seed_quote`, `seed_newsfeeder`, `make_bundle`/`write_bundle` (desk-bundle/1 in the shape of Registrar `tests/registrar/hub_helpers.py`, dates relative to the last session). Written straight into the SQLite stores because every real source is a live provider (network).
- Teardown kills each daemon by process group and PostgreSQL by `pg_ctl`; the session fails if a process or port is left.
- Every owner number set is a TEST value, not a recommendation: Screener http/outbox settings and a profile (min_bars 60, a 1,000,000 dollar-volume filter, max 3 ideas), Hub `max_filing_lag_sessions=3` and `calendar_symbol=SPY`, Predictor `min_sample_size=5`, `http.timeout_s=10`, evaluation windows and holdout dates, Desk `quota_per_user=1`, `quota_window_hours=24`, `cap.submission.vtest=1` plus one seeded dry-run record (token creation is refused without a measured dry run).

## Not covered
- Any real provider (prices, news, quotes): synthetic rows only.
- Desk run job end to end (needs a model host; `desk run --dry-run` needs a TTY and a host): bundles are synthetic, built like the Registrar's test helper, not produced by the Desk. Desk reading evidence over HTTP is not exercised, only that it accepts the `feeder_*` settings and then refuses naming the unset host keys.
- Desk has no CLI to install its schema: the harness calls `desk.ddl.install` in the Desk venv.
- Predictor `train`/`score` with a real record (it refuses below `min_sample_size`); `/v1/scores` is checked empty.
- `finn` commands that need the personal Registrar (W7: `fit`, `size`, `submit`); only `finn user` and finn's read client are tested.
- Proxy, Operator, install modes, systemd, ports 8701-8708.
- `price_drop` runs inside the profile's market window on the wall clock; the test skips (NOT COVERED) outside it.
