# Role separation on the server: design (2026-11-10)

Status: **DESIGN ONLY. Nothing here was run, and nothing was run on Linux.** Every command, unit directive and sudoers/polkit line below is written from
documentation and from reading the repos; each is marked **UNVERIFIED** where a wrong guess would change the outcome. Items that change another repo are marked
**NEEDS USER APPROVAL**. This page changes no code and no other file.

Sources read: the deployment profile and scope memory notes; InfraSetup `README.md`, `setup.sh`, `deploy/` (in progress by other agents); Analysts `docs/analyst.md`,
`docs/install.md`, `src/analysts/{store,cli,waker,waker_store}.py`; EventHub `docs/eventhub.md`; Registrar `docs/registrar.md`; DataFeeder and NewsFeeder `CLAUDE.md`.

## 0. The problem in one paragraph

If everything runs as `finndaemon`, an OpenCode agent with a shell holds every power of the system, whatever its bash allow-list says. The allow-list is a string
filter in front of a shell: metacharacters, `python -c`, `sqlite3`, `env`, `xargs`, an editor, or a script the agent writes itself all go around it. In this codebase
the **role is only a label**: `analysts` takes `--actor` freely and says so ("it is not authentication", `store.py`, `cli.py`, `analyst.md` section 6). So the three
guarantees ("agents never hold ack/publish", "the Analyst cannot record a Counsel verdict", "no agent changes politics") currently hold only if the model behaves.
The fix is to make **the kernel** (Unix uid, file modes, socket permissions) the boundary, and keep the allow-lists as a second layer.

## 1. Threat model (single user, prediction system, no automated orders)

Scope reminder: orders are placed by the person by hand, so the worst outcome is **not money leaving automatically**. It is: the person is shown a forged or
mis-labelled recommendation, the permanent record is corrupted, secrets leak, or cost runs away. Attackers considered: (a) prompt injection through news
text, filings, notes, feeder payloads (the Analyst reads hostile text by design); (b) a model that malfunctions or loops; (c) a compromised feeder process (it parses
the open web). Not considered: a remote attacker on the network (all services are loopback), a malicious owner, a kernel exploit.

What an injected or malfunctioning agent can do **today** (all agents = `finndaemon`), ranked by how much damage and how hard to notice:

| # | Capability today | Why it is possible | Effect |
|---|---|---|---|
| 1 | **Forge Counsel's veto-pass and the user's answer**: `analysts counsel record ... approve` after drafting, then `operator present`; or `operator decide` | role is a label; `--actor` free; same uid | The person is shown a thesis "approved by Counsel" that no Counsel judged. Highest integrity damage: it is the one guarantee a human relies on before acting |
| 2 | **Rewrite history in SQLite**: `sqlite3 analysts.db 'DROP TRIGGER theses_no_update; UPDATE ...'`, delete verdicts, change `instance_id`; same on the Registrar DB (void orders, edit fills, drop `audit`) | append-only is by trigger only; same uid can drop triggers | Dissent and the track record can be erased: the Registrar's whole value ("never alters") is void |
| 3 | **Change politics and run code persistently**: `analysts settings set max_daily_cost_usd 99999`, `waker rules add`, `waker pause`, and above all **`waker launcher set -- <any argv>`** (stored in `analysts.db`, run by the waker on the next wake) | the launcher argv is data in the DB the agent can write | Cost runaway; and arbitrary command execution as the waker identity, surviving restarts. A write to `analysts.db` is code execution |
| 4 | **Read and use every token**: `secrets/*.token`, the waker's `read,ack` token, any `publish` token (`cron`/`manual` ones can publish `message` events with `origin: user`), feeder sink tokens, `pg.dsn` / `pg-test.dsn` | mode 600 protects only against other uids | Forge user ideas and analysis requests (a wake loop costs money), ack events away (lose events), publish false facts to EventHub |
| 5 | **Run every service CLI**: `eventhub tokens create/revoke`, `datafeeder tokens create NAME --ttl N`, `newsfeeder` settings/lists, `eventhub kinds set`, `registrar report-*`, `registrar filing ingest`, `registrar void` | same uid owns the token DBs and all stores | Mint own tokens, change what is collected, report false fills or orders, ingest a fabricated bundle |
| 6 | **Exfiltrate** secrets and the model API key | outbound network is open (the waker unit leaves it open on purpose); keys live in the agent's own home | Loss of keys and of the person's private data. Hard to see afterwards |
| 7 | Tamper with code and units | only if code or units are writable by the service uid (the checkouts are owned by the installing admin, units by root, so this is **not** open today unless a mode slips) | Persistence. Listed to keep the checklist honest |
| 8 | Fill disk, spawn processes, hammer loopback services | no quotas | Denial of service of the whole box (backups, feeders) |

Items 1 to 3 are the reason for this document; 4 to 5 are the same root cause (one uid); 6 is only partly solvable (section 7).

## 2. Design principles

1. **One uid per power.** A process can only do what its uid can do. Allow-lists, `AGENTS.md` rules and OpenCode permission prompts stay on as a second layer and are
   never counted as the boundary.
2. **Agents hold no write path to any store and no secret that gives a power.** They hold read-only service tokens and a connection to a narrow gateway.
3. **Every write that matters has exactly one identity that can perform it**, and that identity is not an LLM session (or is an LLM session that can only produce
   a *proposal* the owner executes).
4. **Politics, tokens and the launcher are the owner's**, stored where no agent uid can open them.
5. **Separation is by uid and path, not by trusting the CLI parser.** (A CLI that validates argv is still a fine usability layer.)

## 3. Roles and Unix identities

Identities (all system users, `--no-create-home`, shell `/usr/sbin/nologin`; they can still be used by `sudo -u` and by systemd `User=`):

| Identity | Kind | Purpose |
|---|---|---|
| `owner` | the existing human admin login (not created) | Politics, token creation, Registrar writes, the user's decisions, restore. Reaches everything through `sudo -u <identity>`; is **not** added to the service groups |
| `finndaemon` | service | EventHub, DataFeeder, NewsFeeder (hub and feeders). They parse hostile web text, so they must **not** share a uid with the store or the Registrar |
| `finndaemon-store` | service | Analysts store (`analysts.db`: drafts, verdicts, rechecks, settings, wake politics, outbox), the **waker**, the **gateway** (section 5) |
| `finndaemon-registrar` | service | Registrar DB and its cron jobs (`simulate`, `track`, `label`), `filing ingest`. Not built yet |
| `finndaemon-analyst` | agent | OpenCode sessions started by the waker with the Analyst prompt |
| `finndaemon-counsel` | agent | OpenCode sessions for Counsel (a different vendor; the runner is not built; `waker` refuses profile `counsel` today) |
| `finndaemon-operator` | agent | The interactive Operator session the owner talks to |

Groups: one **primary group per user** (`useradd --user-group`), plus `finndaemon-agents` (members: the three agent users) used **only** for read-only shared
files (the user's notes). No other cross-membership. **`finndaemon-store` is not a member of any agent group**, and no agent user is a member of `systemd-journal`,
`adm`, `sudo`, `docker`, `disk` or any service group.

### 3.1 What each identity owns, reads and may run

Paths use the InfraSetup server defaults: data `/opt/FinnDaemon/var`, code `/opt/FinnDaemon/lib`, config `/opt/FinnDaemon/etc`, runtime `/run/finndaemon`.

| Identity | Owns (mode) | Reads | May run (and how launched) |
|---|---|---|---|
| `finndaemon` | `eventhub/` `datafeeder/` `newsfeeder/` (750), each `secrets/` (700): `*-auth.db`, `events.db`, `market.db`, `news.db`, feeder `pg.dsn` and `pg-test.dsn`, sink publish tokens, `finnhub.key` | code (world-readable `/opt`) | `eventhub`, `datafeeder`, `newsfeeder` daemons (units `User=finndaemon`) and their token/settings CLIs, run by the owner as `sudo -u finndaemon <cli>` |
| `finndaemon-store` | `analysts/` (700): `instances/default/analysts.db` (+`-wal`,`-shm`), `secrets/waker.token` (600, scopes `read,ack`), `run/`, `logs/`, the Lens file copy | `/opt/FinnDaemon/etc/gateway.toml` (role map), the notes (for waker prompts if needed) | `analysts waker run` (unit), `analysts gateway serve` (socket-activated unit, section 5), and for the owner: `settings`, `waker ...`, `filing pending|confirm`, `operator decide` as `sudo -u finndaemon-store analysts ...` |
| `finndaemon-registrar` | `registrar/` (750 dir, DB 640 or 600), `secrets/` (700): `feeder-read.token` (DataFeeder read), `eventhub-publish.token` (`--source registrar`), later `rg_` token DB | none of the store's files | `registrar` all commands. Owner runs write commands as `sudo -u finndaemon-registrar registrar report-fill ...`; cron jobs by systemd timers `User=finndaemon-registrar` |
| `finndaemon-analyst` | `agents/analyst/` (700): `home/` (HOME, OpenCode state), `analysts-home/secrets/` (700), `work/` | notes (group `finndaemon-agents`, read-only), its own tokens | `opencode run` started by systemd (section 5.4) with MCP servers `analysts mcp`, datafeeder/newsfeeder/eventhub MCP; the CLI **clients** `analysts thesis ...` and `analysts report ...` that talk to the analyst socket. No `counsel`, `operator`, `settings`, `waker`, `filing`, no sudo |
| `finndaemon-counsel` | `agents/counsel/` (700), same shape | notes, its own tokens | `opencode run` (future waker profile); client `analysts counsel record`, read-only thesis reads. Cannot read the Analyst's home or scratch files |
| `finndaemon-operator` | `agents/operator/` (700), same shape | notes, its own tokens | interactive `opencode` started by the owner: `sudo -u finndaemon-operator -H opencode` (UNVERIFIED: that OpenCode's TUI works under a nologin user and that its bash tool does not need the login shell). Client `analysts operator present|recheck|stale|expire` and read tools. **No `registrar` write command and no `operator decide`**: see 3.2 |

Backup identity: the backup unit runs as **root** with a strict sandbox (`ProtectSystem=strict`, `ReadWritePaths=<backup dir>`, `ProtectHome=yes`,
`PrivateTmp`, `NoNewPrivileges`, `CapabilityBoundingSet=CAP_DAC_READ_SEARCH`, output `chmod 700` root). Reason: it must read five owners' files, and SQLite's backup API on a
WAL file wants `-shm` access; a non-root backup user would need group read plus write on every directory, which re-creates the cross-user surface. Backups hold every
secret directory too (they are a copy of `/opt/FinnDaemon/var` secrets if included): keep them root-only, never readable by any service or agent uid, and say so in `restore.sh`.
Restore must `chown` each tree back to its own owner (today's `restore.sh` says "run as the service user": it needs a per-tree owner map).

### 3.2 Who may write what (the guarantee, restated as capabilities)

| Write | Identity that can do it | Mechanism |
|---|---|---|
| draft, revise, request-counsel, withdraw, shelve, report save | Analyst (via analyst socket) | gateway role `analyst` |
| Counsel verdict (`counsel record`) | Counsel (via counsel socket) | gateway role `counsel`; Analyst cannot even connect to that socket |
| present, recheck, stale, expire | Operator agent (via operator socket) | gateway role `operator` |
| **the user's answer** (`operator decide`) and **every Registrar `report-*`, `decide`, `filing ingest`, `void`** | **owner only** | owner runs the exact command that the Operator proposes, as `sudo -u finndaemon-store analysts operator decide ...` / `sudo -u finndaemon-registrar registrar ...`. This matches Registrar D2 ("the user approves the exact command, never allow-listed") and makes the approval real instead of an agent-side prompt. **Cost: one paste per decision.** Open question Q3 |
| settings, wake rules, launcher, Lens, pause | owner only | `sudo -u finndaemon-store analysts ...`; the DB is unreachable to agents |
| tokens create/rotate/revoke | owner only | `sudo -u finndaemon <service> tokens ...` |
| ack of EventHub events | the waker only | the `read,ack` token exists only in `finndaemon-store`'s secrets |
| EventHub `publish` | feeders (their own sink tokens), Registrar (`source registrar`), owner's cron (`cron`/`manual` tokens) | no agent holds any `publish` token |

## 4. Data layout so that file permissions suffice (and the two real options)

### 4.1 The obstacle

`analysts.db` is one SQLite file that holds, side by side: the Analyst's drafts (`theses`, `versions`, `reports`), Counsel's `verdicts`, the Operator's `rechecks`,
the lifecycle `transitions`, the `outbox`, **the person's `settings`, and the waker politics (`wake_rules_log`, `scan_queue`, `waker_config` with the launcher)**.
SQLite permissions are per file. Whoever can write the file can write every table and can drop the guard triggers. Also several writes are one transaction across
tables (verdict + transition + outbox row). So "one file, three writers" can never be enforced by Unix modes.

Two ways out. Both keep SQLite and the Registrar's rule that it never opens `analysts.db`.

### 4.2 Option A: split into one SQLite file per writer (file permissions only)

| File | Writer (owner uid) | Tables |
|---|---|---|
| `analyst.db` | `finndaemon-analyst` | `theses`, `versions`, analyst-role `transitions`, `reports`, its `outbox` (freeze rows), `meta` (own `instance_id`) |
| `counsel.db` | `finndaemon-counsel` | `verdicts`, counsel-role `transitions`, its `outbox` (verdict rows), `meta` |
| `operator.db` | `finndaemon-operator` | `rechecks`, operator-role `transitions`, its `outbox` (lifecycle rows), `meta` |
| `owner.db` | `finndaemon-store` (owner via sudo) | `settings`, `settings_history`, waker tables, `filing_receipts` |

Readers get read access by group (`analyst.db` readable by Counsel and Operator, `counsel.db` by Analyst and Operator, and so on), no write bit.

What this costs (why it is the larger change):
1. **The state machine becomes derived.** `thesis.TRANSITIONS` and checks such as "no Analyst transition reaches `approved_by_counsel`", "verdict names the open round's
   exact version and hash", "round limit" are today enforced inside one transaction. After a split each writer checks against **read-only views of the other files**.
   That is a time-of-check/time-of-use gap (a thesis can be withdrawn while Counsel approves) that the code would have to define an ordering for.
2. **Three outboxes, three `instance_id`s.** The Registrar keys everything by `(instance_id, outbox id)` and its lineage key is `(source, thesis_id)`. A verdict in
   `counsel.db` refers to a thesis id that lives in `analyst.db`'s instance. Every outbox row would need a `thesis_source` field and the Registrar's ingest, row hash and
   lineage logic would change (**NEEDS USER APPROVAL**, and Registrar is mid-design).
3. **WAL and cross-user readers.** WAL readers normally need write access to the `-shm` file (and the directory) even to read. A reader running as another uid on a
   `mode=ro` connection (what `store.py` does) can fail with "attempt to write a readonly database" or "unable to open", depending on SQLite version and on whether
   `-shm`/`-wal` already exist (**UNVERIFIED on Ubuntu's SQLite**). Workarounds: `PRAGMA journal_mode=DELETE` for files read cross-uid (readers then need only read access;
   writers block readers briefly; fine at this write rate), or `immutable=1` snapshots, or readers get a periodic `VACUUM INTO` copy. `store.py` today forces WAL.
4. **Triggers still do not protect against the owner of a file**, but that is now only the writer's own file; Counsel cannot touch the Analyst's rows. Each file also keeps
   its own integrity guarantee: Analyst cannot edit `counsel.db`.
5. Backups: four files, one consistent-set problem (they are not snapshotted together).

### 4.3 Option B: a small local gateway on Unix sockets (recommended)

One daemon, `analysts gateway serve`, running as `finndaemon-store`, the **only process that opens `analysts.db`** (mode 600, in a 700 directory unreadable to agents).
Agents never see the file. The `analysts` CLI groups an agent uses become **thin clients**: the same argv, the same JSON in/out, but executed by the gateway.

- **Sockets.** One per role: `/run/finndaemon/analysts-analyst.sock`, `-counsel.sock`, `-operator.sock`. Created by **systemd socket units** (`SocketUser=finndaemon-store`,
  `SocketGroup=finndaemon-<role>`, `SocketMode=0660`), so the kernel decides who may even connect (the Analyst cannot connect to the counsel socket), and the gateway
  does not need to be root or in any agent group. The daemon uses socket activation (`LISTEN_FDS`, `LISTEN_FDNAMES`, stdlib only; fds start at 3).
- **Identity is the socket and `SO_PEERCRED`.** On accept the gateway reads `struct ucred` (`getsockopt(SOL_SOCKET, SO_PEERCRED, 12)`; pid, uid, gid) and checks that the
  uid is the one mapped to that socket's role in `/opt/FinnDaemon/etc/gateway.toml` (root-owned, 644). The role is taken from the socket, **never from argv**, and `--actor` is
  replaced by the peer's user name in every audit row. Linux only (macOS uses `LOCAL_PEERCRED`; macOS dev mode would run the single-user path with no separation, labelled so).
- **Protocol.** One request per connection, newline-delimited JSON `{"cmd": ["thesis","draft"], "args": {...}, "stdin": {...}}`, 1 MB cap, 30 s timeout, JSON reply with the
  CLI's existing output and exit code. The server dispatches to the **same functions** as `cli._dispatch`, with a per-role allow-set:
  - `analyst`: `thesis draft|revise|request-counsel|withdraw|shelve|show|list`, `report save|list|show`, plus the read calls behind `thesis_list` / `thesis_get`
  - `counsel`: `counsel record`, `thesis show|list` (frozen versions and verdict history)
  - `operator`: `operator present|recheck|stale|expire`, `thesis show|list`
  - nothing else: no `settings`, `waker`, `filing`, `operator decide`, no raw SQL, no DB path argument, no `--home`.
- **Atomicity is unchanged**: one DB, one transaction per request, the existing append-only triggers and `TRANSITIONS` check, `max_drafts_per_day`, the outbox, and
  `instance_id` all stay. The Registrar is **unaffected** (it never opens `analysts.db`; `filing pending` is still run on the store side by the owner or a unit as
  `finndaemon-store`).
- **MCP.** `analysts mcp` runs as the agent uid. Its token-using tools are unchanged; its `thesis_list`/`thesis_get` read through the role's socket (read calls). Notes
  are read from a group-readable shared directory bound read-only into the agent's home (section 6).
- **Hardening of the agent sandbox becomes possible**: the agent unit can set `NoNewPrivileges=yes` (no setuid helper in the path, unlike sudo).

### 4.4 Option C (interim, smaller): sudo-wrapped CLI

Per role, a root-owned wrapper `/usr/local/libexec/finndaemon/analysts-as-<role>` that `exec`s `analysts --role <role> <group> ...` with the role forced and a fixed
group whitelist; sudoers lets `finndaemon-<role>` run exactly that wrapper as `finndaemon-store`. No daemon, no protocol, free audit in `auth.log` (caller uid).
Drawbacks: (1) sudo is a setuid binary, so the **agent unit must not set `NoNewPrivileges=yes`**, which weakens the sandbox; (2) the DB must be opened per call by a fresh
Python (tens of ms; acceptable); (3) the argv is still agent-controlled input to a privileged-ish parser (it is `finndaemon-store`, not root, but it is the politics
identity), so every flag that can reach `--home`, `--file` (read arbitrary file as store: **must be dropped or confined**) and `--actor` has to be removed in the
role-locked entry; (4) `sudo` environment rules (`env_reset`, `secure_path`) are UNVERIFIED for the launcher path. Fine as a first deliverable; B is the target.

### 4.5 Comparison and recommendation

| | A: split files | B: gateway (socket) | C: sudo wrapper |
|---|---|---|---|
| Enforced by | file modes | socket modes + `SO_PEERCRED` | sudoers + wrapper |
| Atomic verdict/transition/outbox | **lost** (cross-file) | kept | kept |
| Registrar change | **yes** (source keying) | none | none |
| Analysts change | large (state machine, 3 stores, WAL mode) | medium (new `gateway` command, client transport, role-locked dispatch) | small (`--role` lock) |
| Agent sandbox `NoNewPrivileges` | yes | **yes** | no |
| New moving part | none | one small daemon (single point of failure, and the new trust anchor) | none |
| Agent can read the DB | per file, read only | **never** | never |
| Audit identity | per file owner | peer uid in every row | sudo log + wrapper |

**Recommendation: B.** It keeps the single transactional store and the Registrar contract, makes the role come from the kernel (socket and peer uid) instead of a label, hides
the politics and the launcher completely, and costs one small daemon. Option A is rejected for now because it breaks the verdict-binding transaction and forces a Registrar
change; its useful idea (the Registrar's DB is a separate file owned by a different uid) is already true. Option C is acceptable as the first step if the user wants the
separation before the gateway exists, with the weaknesses above stated.

Smallest change per repo (**ALL NEED USER APPROVAL**; none is done):

- **Analysts:** (1) `analysts gateway serve` (socket-activated, role map from `/opt/FinnDaemon/etc/gateway.toml`, per-role allow-set, `SO_PEERCRED` check, size and time caps,
  peer name as actor); (2) client transport: when `ANALYSTS_GATEWAY_SOCKET` is set (or `--gateway PATH`), the groups `thesis`, `report`, `counsel`, `operator` (and the read
  calls) go through the socket and never open a DB; `settings`, `waker`, `filing` refuse to run in client mode; (3) `mcp_server` `thesis_*` tools use the socket when
  configured, else the direct read-only path (dev); (4) tests: a role/command matrix (every command from every role, expected allow or refuse), a spoofed `--actor` is ignored,
  oversized and malformed requests, no raw path accepted. Rough size 300 to 500 lines plus tests (an estimate, not measured). Doc updates in `analyst.md` section 6 and `install.md`.
- **Registrar (not built):** nothing to change now. Build rules that follow from this design: DB path from the home/env so it can live under `finndaemon-registrar`;
  keep every write command a CLI the owner runs; the agents' read path is the planned REST/MCP with `rg_` read tokens (that is its gateway), **not** file access; if a
  file read is ever wanted, use `journal_mode=DELETE`.
- **EventHub, DataFeeder, NewsFeeder:** no change. Their MCP servers already read a token file (`--token-file`), and agents get their own tokens (section 5).
  One request: confirm that `tokens create NAME --ttl N --file PATH` can write a file that `install`/`chown` then hands to another uid (it writes mode 600 for the invoking uid; the hand-off is a copy).
- **InfraSetup:** everything in section 7.

## 5. Launching, tokens, and OpenCode

### 5.1 How the waker starts an agent (recommended: systemd, no sudo)

The waker's launcher contract is: argv run without a shell, prompt on **stdin**, `ANALYSTS_WAKE_ID` and `ANALYSTS_WAKE_PROFILE` in the env, exit code matters, killed after 1800 s.
The waker unit has `NoNewPrivileges=yes`, `CapabilityBoundingSet=` and `SystemCallFilter=@system-service`: **a sudo launcher cannot work under that unit** (setuid is blocked).
Recommended path:

1. The owner sets the launcher to a root-owned wrapper (no default is adopted; the owner chooses):
   `sudo -u finndaemon-store analysts waker launcher set -- /usr/local/libexec/finndaemon/wake-agent analyst`
2. `wake-agent` (root-owned, 755, tiny; **to be written by InfraSetup**): reads stdin into `/run/finndaemon/spool/analyst/prompt` (dir `finndaemon-store:finndaemon-analyst` 2750,
   file 0640), writes the wake id to `.../wake-id`, then runs `systemctl start --wait finndaemon-agent@analyst.service` and exits with its status.
3. `finndaemon-agent@.service` (a template; `%i` = role) runs as `User=finndaemon-%i`, reads the prompt file, `exec`s the fixed OpenCode command line, `Type=oneshot`,
   `RuntimeMaxSec=1800`. Stopping at 1800 s is done by systemd, not by the waker's process-group kill (the waker would only kill `systemctl`).
4. Authorising `finndaemon-store` to start only that unit: a polkit rule (`/etc/polkit-1/rules.d/50-finndaemon-agent.rules`) allowing
   `org.freedesktop.systemd1.manage-units` when `action.lookup("unit")` matches `^finndaemon-agent@(analyst|counsel)\.service$` and `subject.user == "finndaemon-store"`.
   **UNVERIFIED:** that polkit accepts this for a system user without a session; that `systemctl start --wait` returns the unit's failure status; that the waker's
   `RestrictAddressFamilies=AF_UNIX` etc. allow D-Bus. Test first with a harmless unit.

Fallback if polkit fails: a sudoers drop-in `/etc/sudoers.d/finndaemon-agents` (mode 0440, validate with `visudo -cf`) and relaxing the waker unit to
`NoNewPrivileges=no`:

    Defaults:finndaemon-store !authenticate, env_reset, secure_path="/usr/sbin:/usr/bin:/sbin:/bin"
    finndaemon-store ALL=(finndaemon-analyst) NOPASSWD: /usr/local/libexec/finndaemon/run-agent analyst
    finndaemon-store ALL=(finndaemon-counsel) NOPASSWD: /usr/local/libexec/finndaemon/run-agent counsel

with `run-agent` a root-owned script that takes **only** the role (fixed words; any other argument refused), builds the fixed `opencode run` argv, and passes stdin on.
Exact argv (no wildcards) is what makes the rule safe; never allow `opencode` itself in sudoers (its flags can run arbitrary tools). This weakens the waker's sandbox, so it is second choice.

The Operator is interactive and never launched by the waker: the owner runs `sudo -u finndaemon-operator -H env OPENCODE_CONFIG=... opencode` in a terminal (or a systemd-run `--pty` equivalent).

### 5.2 Token layout (who reads which file)

Principle: **one token per role per service**, named for the role, so revocation, expiry and the audit rows are per role. All files mode 600 owned by the reader.
Create each with the service CLI as the service owner into a staging path, then hand off (`install -o <role-uid> -g <role-uid> -m 600 STAGING TARGET; shred -u STAGING`). The agent never runs a `tokens` command.

| Token file | Reader (owner, mode 600) | Service and scope | Name |
|---|---|---|---|
| `analysts/secrets/waker.token` | `finndaemon-store` (waker only) | EventHub `read,ack` | `waker` |
| `agents/analyst/analysts-home/secrets/datafeeder.token` | `finndaemon-analyst` | DataFeeder read | `analyst` |
| same dir `newsfeeder.token` | `finndaemon-analyst` | NewsFeeder read | `analyst` |
| same dir `eventhub.token` | `finndaemon-analyst` | EventHub **`read` only** | `analyst` |
| `agents/counsel/analysts-home/secrets/{datafeeder,newsfeeder,eventhub}.token` | `finndaemon-counsel` | read only, if Counsel needs the feeders (open question Q6) | `counsel` |
| `agents/operator/analysts-home/secrets/{datafeeder,newsfeeder,eventhub}.token` | `finndaemon-operator` | read only | `operator` |
| `registrar/secrets/feeder-read.token` | `finndaemon-registrar` | DataFeeder read (prices) | `registrar` |
| `registrar/secrets/eventhub-publish.token` | `finndaemon-registrar` | EventHub `publish --source registrar` | `registrar` |
| feeders' own sink tokens (`datafeeder`, `newsfeeder` publish) | `finndaemon` (inside their `secrets/`) | EventHub publish with their sources | existing |
| `cron` / `manual` publish tokens (message injection) | **owner** (`/home/owner/...`, 600) | EventHub publish `message` | `cron` |
| EventHub `mcp.token` used by `eventhub mcp` | the role's `secrets/` via `eventhub mcp --token-file` | read | per role |

Consequences:
- No agent uid can read `waker.token`; the **waker never gives its token to the launcher** (already true: TOKEN env vars are stripped; the token is never in argv).
- **Message injection and the Operator (tension, Q4).** Registrar/EventHub design says only `cron`/`manual` tokens publish `message` (`origin: user`), and the Operator is meant to
  relay the user's ideas and analysis requests. If the Operator agent holds that publish token, any injected Operator can forge "user" ideas, which the Analyst trusts. Recommended: the Operator
  only **proposes** the message and the owner sends it with a one-line owner-side command (or crontab). This is a UX cost to decide.
- **Expiry and rotation.** Default 30 d, max 90 d, `tokens rotate` keeps id and scopes and restarts the clock; EventHub supports `--grace` up to 1 d. With per-role copies, rotation
  is: `sudo -u finndaemon <svc> tokens rotate NAME --grace 1d --file STAGING` then hand-off per reader, then restart the **waker** (a long-running process; whether it re-reads the file
  is UNVERIFIED) and nothing else (MCP servers start per session). `deploy/tokencheck.sh` currently reads token files as the service user: it must run as **root** (or per owner) to
  see all of them, report only name, file and days left (never contents). A renamed token starts a new hub cursor, so rotate in place, never recreate the waker's. Failed 401s from
  an expired agent token may feed the hub's lockout (429 after failures): UNVERIFIED whether lockout is per token or per address; if per address, expired agent tokens could lock the waker out, so tokencheck should warn well before expiry.
- Revoking one role (suspected injection) is `eventhub/datafeeder/newsfeeder tokens revoke <role>`: the others keep working.

### 5.3 What the agent identities must hold (OpenCode specifics)

All items marked UNVERIFIED need a check against the installed OpenCode version on the server before they are relied on.

- **HOME and state.** `HOME=/opt/FinnDaemon/var/agents/<role>/home` (700, owned by the role), `XDG_CONFIG_HOME`/`XDG_DATA_HOME` below it. OpenCode keeps provider credentials and
  sessions under its data dir (`~/.local/share/opencode`, UNVERIFIED path): so the model API key is readable by that agent (and by nobody else). Use a **separate key per role**
  with a spend cap at the vendor; never a key shared with the owner.
- **Config location and immutability.** Do not let the agent edit its own permission config. Keep `opencode.json` and `AGENTS.md` (the role prompt adapted from the `starry`
  roles) in `/opt/FinnDaemon/etc/opencode/<role>/` (root-owned, 644) and point OpenCode at it with the env var for a custom config path (`OPENCODE_CONFIG`, UNVERIFIED name and
  precedence against project/global config; verify with `opencode --help` and the docs). The agent's own HOME must have no config that overrides it.
- **Permissions inside OpenCode (second layer only).** `permission.bash` allow-list of the role's client commands, `deny` for everything else, `edit`/`webfetch` as the role needs. Never rely on it:
  the uid and socket are the boundary.
- **MCP servers** registered in that config, each started as the agent uid with `--home /opt/FinnDaemon/var/agents/<role>/analysts-home` so `analysts mcp` finds its
  `secrets/<service>.token` there and `notes/` (a **read-only bind mount** of the shared notes, `BindReadOnlyPaths=`). The gateway client gets `ANALYSTS_GATEWAY_SOCKET=/run/finndaemon/analysts-<role>.sock`.
- **No sudo:** the user is in no `sudo`/`wheel`/`admin` group and has no sudoers entry. `sudo -n -l` as that user must say it may run nothing.
- **Files it can read:** its own home, `/opt/FinnDaemon/lib` code (world-readable by design: no secrets in code), `/opt/FinnDaemon/etc/opencode/<role>/`, the shared notes. **Nothing else** in `/opt/FinnDaemon/var`.
- **Files it can write:** its own home and `work/` only (plus private `/tmp` via `PrivateTmp=yes`). No write to `/opt`, `/etc`, any service directory, the spool, the sockets' directory.
- **Resource caps:** `MemoryMax`, `TasksMax`, `CPUQuota`, `LimitFSIZE`, `RuntimeMaxSec=1800`, and a disk quota or a dedicated filesystem for `agents/` (a full disk stops the feeders).
- **Network.** Wanted: only the model endpoint plus loopback ports 8701, 8703, 8704 (and the gateway socket, which is a file). Feasible when the endpoint has **stable IPs** (self-hosted
  or a fixed range): `IPAddressDeny=any` plus `IPAddressAllow=127.0.0.1 <endpoint CIDR>` in the agent unit (hostnames are not accepted by systemd; DNS rotation breaks it).
  For a SaaS endpoint with changing IPs: either an `nftables` rule on `meta skuid` (loopback ports + the endpoint IPs, refreshed by a script), or a local forward proxy run by
  `finndaemon-store` that allows only the endpoint's hostname and nothing else, with the agent unit allowed to reach only that proxy port. Neither is verified here. Even then,
  loopback still reaches PostgreSQL's port: that is protected by its password (DSN files unreadable to agents), not by the network.
- **Process visibility:** mount `/proc` with `hidepid=2` (and `gid=` a monitoring group the agents are not in) so an agent cannot read other users' argv or environment.

### 5.4 The agent unit (sketch, UNVERIFIED)

    # /etc/systemd/system/finndaemon-agent@.service
    [Unit]
    Description=FinnancialDaemon agent session (%i)
    [Service]
    Type=oneshot
    User=finndaemon-%i
    Group=finndaemon-%i
    SupplementaryGroups=finndaemon-agents
    UMask=0077
    RuntimeMaxSec=1800
    Environment=HOME=/opt/FinnDaemon/var/agents/%i/home
    Environment=ANALYSTS_GATEWAY_SOCKET=/run/finndaemon/analysts-%i.sock
    Environment=OPENCODE_CONFIG=/opt/FinnDaemon/etc/opencode/%i/opencode.json
    WorkingDirectory=/opt/FinnDaemon/var/agents/%i/work
    ExecStart=/usr/local/libexec/finndaemon/run-agent %i          # reads /run/finndaemon/spool/%i/prompt on stdin; fixed opencode argv
    StandardInput=file:/run/finndaemon/spool/%i/prompt
    BindReadOnlyPaths=/opt/FinnDaemon/var/notes:/opt/FinnDaemon/var/agents/%i/analysts-home/notes
    InaccessiblePaths=/opt/FinnDaemon/var/analysts /opt/FinnDaemon/var/registrar /opt/FinnDaemon/var/eventhub /opt/FinnDaemon/var/datafeeder /opt/FinnDaemon/var/newsfeeder /root /home
    NoNewPrivileges=yes
    PrivateTmp=yes
    PrivateDevices=yes
    ProtectSystem=strict
    ReadWritePaths=/opt/FinnDaemon/var/agents/%i
    ProtectHome=yes
    ProtectKernelTunables=yes
    ProtectKernelModules=yes
    ProtectKernelLogs=yes
    ProtectControlGroups=yes
    RestrictNamespaces=yes
    RestrictSUIDSGID=yes
    LockPersonality=yes
    CapabilityBoundingSet=
    RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
    SystemCallFilter=@system-service
    IPAddressDeny=any
    IPAddressAllow=127.0.0.1 @MODEL_ENDPOINT_CIDR@
    MemoryMax=2G
    TasksMax=256

(The Operator uses the same hardening via `systemd-run` or a variant without the spool and with a TTY. `SupplementaryGroups=finndaemon-agents` is only for the read-only notes; the
bind mount may make it unnecessary.)

## 6. Directory and mode map

    /opt/FinnDaemon/lib/                         root:root 755   code and venvs (agents read, nobody service-side writes)
    /opt/FinnDaemon/etc/                         root:root 755
      gateway.toml                          root:root 644   role -> uid map for the gateway
      opencode/<role>/{opencode.json,AGENTS.md}   root:root 644
      offbox.cmd                            root:root 600   (read by the root backup unit; currently root:finndaemon 640)
    /usr/local/libexec/finndaemon/           root:root 755   wake-agent, run-agent (root-owned, not writable by any service)
    /run/finndaemon/                         RuntimeDirectory, 755, owned by the gateway service
      analysts-{analyst,counsel,operator}.sock   finndaemon-store:finndaemon-<role> 660   (systemd socket units)
      spool/<role>/                         finndaemon-store:finndaemon-<role> 2750
    /opt/FinnDaemon/var/
      eventhub/ datafeeder/ newsfeeder/     finndaemon:finndaemon 750, secrets/ 700
      analysts/                             finndaemon-store:finndaemon-store 700   (db, waker.token, run, logs)
      registrar/                            finndaemon-registrar:finndaemon-registrar 750 (DB 600 or 640), secrets/ 700
      notes/                                owner:finndaemon-agents 750, files 640     (the user's notes, read-only to agents)
      agents/{analyst,counsel,operator}/    finndaemon-<role>:finndaemon-<role> 700   (home/, analysts-home/{secrets,notes}, work/)
    /var/backups/finndaemon (or --backup-dir)  root:root 700

Notes on `UMask`: all service units `UMask=0077` (already the default in the templates). `ReadWritePaths` narrows from the whole `@FINNDAEMON_HOME@` (current waker and service
templates) to **each service's own directory only**, so a compromised feeder cannot write to `analysts/` even through its own unit.

## 7. What InfraSetup must do (ordered checklist with verification)

Each step has a check the verify script can run. `U` below means "as that user": `sudo -u U ...`. Negative checks must be paired with a positive control
(`test -e` as the owner passes) so a typo or a missing file does not make a negative check pass by accident. Negative checks use `test -r`/`test -w`, never `cat`, so the check itself never prints a secret.

1. **Create identities and groups.** `useradd --system --user-group --no-create-home --home-dir <dir> --shell /usr/sbin/nologin` for `finndaemon`, `finndaemon-store`,
   `finndaemon-registrar`, `finndaemon-analyst`, `finndaemon-counsel`, `finndaemon-operator`; `groupadd --system finndaemon-agents`; add the three agent users to it. (Registrar and Counsel users may be created now and used later.)
   Check: `id finndaemon-analyst` shows only `finndaemon-analyst` and `finndaemon-agents`; `! id -nG finndaemon-analyst | grep -Ewq 'sudo|adm|wheel|systemd-journal|docker|finndaemon|finndaemon-store'`.
2. **Create directories and modes** exactly as section 6 (`install -d -m ... -o ... -g ...`); move today's single-owner `secrets/` into the per-owner trees.
   Check: `stat -c '%U:%G %a' PATH` equals the table for every path; `namei -m PATH` shows no world-writable component.
3. **Install token files** per section 5.2 (staging then `install`, then remove staging).
   Positives: `sudo -u finndaemon-store test -r .../analysts/secrets/waker.token`; `sudo -u finndaemon-analyst test -r .../agents/analyst/analysts-home/secrets/eventhub.token`.
   Negatives (must FAIL, so verify uses `! sudo -u ... test -r`): `finndaemon-analyst`, `-counsel`, `-operator` reading `analysts/secrets/waker.token`; analyst reading counsel's and operator's token files and vice versa;
   every agent reading each `eventhub|datafeeder|newsfeeder/secrets/*` and `registrar/secrets/*`; `finndaemon` (feeders) reading `analysts/` and `registrar/`.
4. **Databases unreachable.** Negatives: agents `test -r`/`-x` on `analysts/` and `analysts/instances/default/analysts.db`, `registrar/`, all feeder DBs; `sudo -u finndaemon-analyst sqlite3 .../analysts.db 'select 1'` must fail.
5. **Code and config not writable.** Negatives: any non-owner service user `test -w` on `/opt/FinnDaemon/lib`, `/opt/FinnDaemon/etc`, `/etc/systemd/system`, `/usr/local/libexec/finndaemon`, `/opt/FinnDaemon/etc/opencode/<role>`.
6. **No privilege.** `sudo -u finndaemon-analyst sudo -n -l` must report "not allowed" (or a password prompt failure); same for counsel and operator; `! sudo -l -U <agent> | grep -q NOPASSWD`.
   If the fallback sudoers drop-in is used: `visudo -cf /etc/sudoers.d/finndaemon-agents` passes and `sudo -l -U finndaemon-store` lists exactly the two `run-agent` lines and nothing else.
7. **Install the gateway units** (after the Analysts change is approved): three `.socket` units and `finndaemon-analysts-gateway.service` (`User=finndaemon-store`, `NoNewPrivileges`,
   `ReadWritePaths=/opt/FinnDaemon/var/analysts`, `RuntimeDirectory=finndaemon`), `gateway.toml`.
   Checks: `stat -c '%U:%G %a' /run/finndaemon/analysts-analyst.sock` is `finndaemon-store:finndaemon-analyst 660`; positive: analyst can `thesis list` through its socket;
   negatives: analyst `counsel record` is refused; analyst cannot `connect` to the counsel socket (`sudo -u finndaemon-analyst python3 -c 'import socket;...connect(...)'` raises PermissionError); `sudo -u finndaemon-analyst analysts settings show` refuses; `... waker status` refuses; a request with a forged `--actor` records the peer name (read the audit row as the owner).
8. **Adjust the existing units.** All: `User=` per section 3, `UMask=0077`, `ReadWritePaths=` its own directory only, `NoNewPrivileges=yes`. Waker: `User=finndaemon-store`, token path under `analysts/secrets/`.
   Backup: `User=root` strict sandbox (section 3.1). Tokencheck: root. Check: `systemctl show -p User,ReadWritePaths,NoNewPrivileges,UMask UNIT`; `systemd-analyze security UNIT` score printed (informational).
9. **Install the launcher and the agent unit**, `wake-agent`, `run-agent`, the polkit rule (or sudoers fallback), `agents/` trees, `/opt/FinnDaemon/etc/opencode/<role>/`.
   Check: `systemctl cat finndaemon-agent@analyst.service` contains `User=finndaemon-%i` and `NoNewPrivileges=yes`; `sudo -u finndaemon-store systemctl start finndaemon-agent@analyst.service` is **allowed** and
   `... start finndaemon-eventhub.service` is **refused** (polkit scope test); dry run of `wake-agent analyst` with a harmless prompt exits 0.
10. **Network** (if the endpoint IPs are stable): `sudo -u finndaemon-analyst curl -sS -m 5 -o /dev/null https://example.com` must FAIL; `curl -m 5 http://127.0.0.1:8704/v1/health` must succeed; the model endpoint check is the owner's.
    Inside the unit, run the same curls with `systemd-run -p User=finndaemon-analyst -p IPAddressDeny=any -p IPAddressAllow=127.0.0.1 --wait --pipe curl ...` to test the directive itself.
11. **Process visibility:** `mount | grep ' /proc '` shows `hidepid=2` (or `invisible`); `sudo -u finndaemon-analyst ps -eo user,args | grep -v finndaemon-analyst` shows no other user's argv.
12. **Backups:** the backup unit reads all five trees and writes a root-only `700` directory; check that no non-root identity can `test -r` a backup file.
13. **Tokencheck:** runs as root, lists every token file with days left, never prints contents (`! grep -E '^(df|nf|eh|rg)_' output`).
14. **Rotation drill:** rotate the `analyst` EventHub token with `--grace`, hand it off, confirm the next Analyst session still reaches the hub, confirm the old token is refused after the grace.

Then `deploy/verify.sh` gets a new section `== separation` running 2 to 6, 8, 10, 11 (and 7 when the gateway exists). Its existing `--user NAME` flag (default `finndaemon`, empty for single-user) stays; add `--roles-from-setup` or fixed names, and **skip the section with a clear "single-user setup: no separation"** when `--user ""`, so the macOS/dev path is not reported as failed.

## 8. Residual risks (what this does NOT protect)

1. **An injected Analyst can still write misleading theses and reports** through its legitimate path, up to `max_drafts_per_day`. That is what Counsel's veto and the user are for.
   If Counsel shares a vendor or a prompt-injection vector with the Analyst, the veto is weaker; independence is not enforced by code (stated in `analyst.md` section 7).
2. **Prompt injection into the Operator** can shape what the person is shown. It cannot decide or record for the person (owner-run commands), but the person reads its text.
3. **The model API key** is readable by its own agent and can be sent out over any open egress. Per-role keys with vendor spend caps are the only real control.
4. **Read tokens give agents all feeder data** (intended) and a hostile agent can read it all out through its model endpoint.
5. **The owner account and `root` are trusted.** `sudo` for the owner defeats everything by design. Keep the owner login key-only, and do not run an agent as the owner.
6. **The gateway is a new single trust anchor.** A bug there (a path argument, an unchecked command) re-opens the hole. Keep it tiny, stdlib only, fully tested by a command/role matrix and by a mutation check.
7. **Kernel and systemd bugs, shared `/tmp`-style channels** are out of scope; `PrivateTmp`, separate homes and `hidepid` reduce but do not remove them. Same machine means same hardware side channels.
8. **Loopback services trust tokens only.** An agent can reach PostgreSQL's and every service's port; it fails only for lack of credentials. Credential files are therefore the whole defence there.
9. **Denial of service by an agent** (loops, disk) is limited by unit caps and quotas, not eliminated; the waker's own caps depend on the politics being set.
10. **Journal and logs** are assumed free of secrets (the code says so; not re-audited here). Keep agents out of `systemd-journal`/`adm`.
11. **Dev mode on macOS (single user) has none of this.** The gateway is Linux (`SO_PEERCRED`); everything here is labelled for the Ubuntu server.

## 9. Not verified (nothing ran on Linux)

- That OpenCode honours the config-path env var, where it stores credentials, that it runs under a nologin user, and that its bash tool works without a login shell.
- Polkit scoping for a system user without a session, and `systemctl start --wait` exit-code propagation.
- `StandardInput=file:` and `User=finndaemon-%i` specifier expansion in a `Type=oneshot` template; socket activation with several named sockets for one service.
- SQLite WAL behaviour for a read-only cross-uid reader on the target Ubuntu version (relevant only to option A, or to any Registrar file-read).
- That `tokens create NAME --ttl N --file PATH` and `tokens rotate` can write to a staging path and that the waker/MCP re-read a token after rotation; hub lockout granularity.
- Network allow-listing for a changing SaaS endpoint.
- The size of the Analysts change (an estimate) and that `analysts mcp`'s thesis tools can switch to the socket without changing the MCP contract.
- `tests` in InfraSetup and the other agents' in-progress changes to `setup.sh`, `deploy/` and `README.md` were not re-read after this was written; step 8 must be reconciled with them.

## 10. Open questions for the user

1. **Gateway (B) or the interim sudo-wrapper (C) first, or accept the Analysts change at all?** Without one of them the agents have no write path, so the system cannot work under separation.
2. **Identity count.** Seven identities as above, or fewer (e.g. merge `finndaemon-registrar` into `finndaemon-store`, or `finndaemon-counsel` and `finndaemon-analyst` while Counsel does not exist)? Merging store and Registrar costs the "agents can read neither DB" independence between the working copy and the permanent record only if the owner mis-grants; merging feeders with the store is **not** recommended (the feeders parse hostile text).
3. **Is owner-run `operator decide` and owner-run `registrar report-*` acceptable** (one paste per decision, the Operator composes the exact command), or must the Operator be able to record the decision itself under an OpenCode permission prompt (weak: that prompt is agent-side)?
4. **How should the user's ideas and analysis requests reach the hub?** Through the Operator (then the Operator needs a user-origin publish token and a hostile Operator can forge "user" ideas), or through an owner-side command or crontab.
5. **Model endpoints.** Fixed IPs or SaaS? (decides `IPAddressAllow` versus an nftables or proxy design); one key per role with spend caps, yes?
6. **Does Counsel read the feeders** (needs its own read tokens) or only the frozen thesis through the gateway? Fewer reads, smaller attack surface.
7. **Backups as root** (section 3.1), or a dedicated backup identity with group read on every tree and journal mode changes (more complex, weaker)?
8. **Off-box copy and `offbox.cmd`:** it runs with the backup unit's identity and can reach all secrets in the backup: do you want it encrypted before it leaves (e.g. `age`/`gpg` key chosen by you)?
9. **Hidepid and disk quota** on the server: acceptable (they need a remount or a dedicated filesystem)?
10. **Tests of separation on the real server** (the negative checks above) are run by the owner after deployment, or should the playbook have the deploying session run them and show the output?
