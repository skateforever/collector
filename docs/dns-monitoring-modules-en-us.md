# Implementation plan — two per-domain DNS monitoring modules (-dh and -fs)

Plan for two new `collector` modules, built to run from cron against **one domain per invocation**, covering at single-target scale what SecurityTrails and Rapid7 FDNS deliver at global scale — see [`docs/securitytrails-rapid7-en-us.md`](securitytrails-rapid7-en-us.md) for the comparison and the source numbers.

- **`-dh | --dns-history`** — the "SecurityTrails per domain": host and DNS record history for the target across runs (first/last seen, value changes, hosts that disappeared).
- **`-fs | --fdns-snapshot`** — the "Rapid7 FDNS per domain": a dated snapshot of every FQDN known for that domain (name → RR), with wildcard detection and a diff against the previous snapshot.

Scope: Phases 0–4 **implemented** (`-dh`/`-fs` in `functions/dns_history.sh` and `functions/fdns_snapshot.sh`, database tables, flags, cron, docs, the dashboard page, the MCP tools, the llm-prompt summary and the recon seed from history).

## 1. Context and scope

What already exists in the repo and will be reused, not reinvented:

- `outputs/<domain>/recon_YYYYMMDD/report/` already writes, per run, `domains_found.txt`, `domains_alive.txt`, `domains_without_resolution.txt`, `domains_aliases.txt` (CNAME) and `domains_external_ipv4.txt` (`host<TAB>ip`) — it is the raw snapshot the two modules will start normalizing into a time series.
- `functions/db_usage.sh` + `support/runtime/schema/collector-results.sql` already are the results database (SQLite, `targets`/`recon_runs`/`findings`/`assets`/`search_index`), and the `assets` table already uses the first/last-seen pattern (`first_seen_run_id`/`last_seen_run_id`) with no status column.
- `functions/diff.sh` (`diff_file`/`diff_locate_baseline`) already diffs each artifact against the previous run and fires `notify`.
- `functions/utils.sh::dig_safe`, `massdns_resolvers_file`, `dns_wordlists` (conf.d/functions.conf) and the resolution pattern in `organizing_subdomains()` (functions/files.sh) already exist.
- `collector_acquire_lock()` already provides a per-domain flock — a cron run overlapping a manual run exits with a clear error instead of hanging or duplicating work.
- Host-side shell must stay bash 3.2-safe (no `declare -A`/`mapfile` in `collector-docker`/`functions/menu.sh`).

What the modules are **not**: a global index, a query API, or a replacement for the recon pipeline. They are two incremental collectors, one domain at a time, with state in the results database.

## 2. Design decisions

### 2.1 Where the code lives

Both modules live in `functions/` (`functions/dns_history.sh`, `functions/fdns_snapshot.sh`), **not** in `sources/`. Contract rule (SEQUENCE-DIAGRAM §10.3): `sources/*.sh` runs in a subshell spawned by `subdomains_recon()` and a function defined there does not survive; a module callable from outside the source pipeline belongs in `functions/`. Both join the `collector` sourcing list (the same `for file in ...` loop as the core functions).

### 2.2 Flags and validation

- New flags, registered in `functions/menu.sh` (`collector_options` arrays, house pattern) and documented in `functions/usage.sh`:
  - `-dh | --dns-history`
  - `-fs | --fdns-snapshot`
- Neither takes a value (`collector_option_takes_value` unchanged).
- **Only with `-d | --domain`**: with `-u | --url` they are rejected in `check_parameter_conflicts()` (same error text as `-s | --subdomain-brute`). `-dl | --domain-list` is out of scope for this delivery (the request is 1 domain); it can come later without touching the module — just a host-side loop, like `-dl` already does.
- They can be combined (`-dh -fs`): in that order the snapshot enriches the universe and the history records the outcome.
- **Independent of `-r | --recon`**: they run on their own (cron). Combined with `-r` they run inside the recon, right after `joining_subdomains()` and before `dns_history_seed_recon()`/`organizing_subdomains()` — the names they see today go through the run's own resolution/classification (§5, Phase 4).
- New state in `functions/utils.sh::reset_vars`: `dnshistory_check`, `fdnssnapshot_check` (and `dnshistory_dir`/`fdnssnapshot_dir` if persisted as globals, like `recon_dir`).

### 2.3 Per-run directory

`outputs/<domain>/history_YYYYMMDD/` and `outputs/<domain>/fdns_YYYYMMDD/`, each with `log/`, `tmp/`, `report/` — same shape as `recon_YYYYMMDD`. Why **not** reuse `recon_YYYYMMDD`: the cron run on the same day would collide with a manual recon (same `run_id`), and the module would mix artifacts into another mode's directory; `run_id` must be unique per `(domain, run_id)` in the database.

Code impact: `functions/check_structure.sh` today aborts when `report_dir` does not exist and `recon_check != yes` (the "Basic Execution Check" in `functions/check_execution.sh`). In Phase 0 the modules' branch creates its own directory and skips the recon-structure requirement.

Side effect resolved in the implementation: `diff_locate_baseline()` now excludes the current run via `grep -Ev "[/_]${date_recon}/"` — it matches both `recon_YYYYMMDD/`/`history_YYYYMMDD/` (which the old `"/${date_recon}/"` pattern missed, letting the baseline be today's own file) and a plain date directory. The module artifact also carries the date in its name (`dns_history_YYYYMMDD.txt`).

### 2.4 Persistence and data model

Same database (`collector-results`), new tables; `CREATE TABLE IF NOT EXISTS` in the schema file is applied on the next `db_usage()` (the file is re-applied on every run — new tables land by themselves; new columns on an existing table need the `ALTER TABLE` block `db_usage()` already has).

A dedicated run registry (`monitor_runs`), **separate from `recon_runs`**: a module run must not become the dashboard's `latest_run` nor pollute recon counters (`latest_run` is a view over `recon_runs`). FK to `targets(domain)` with `ON DELETE CASCADE`, and an explicit entry in `db_delete_domains()` (which deletes table by table today instead of relying solely on cascade). The modules upsert `targets` (insert or ignore) to satisfy the FK.

```sql
CREATE TABLE IF NOT EXISTS monitor_runs (
    domain      TEXT NOT NULL COLLATE NOCASE,
    run_id      TEXT NOT NULL,          -- 'history_YYYYMMDD' | 'fdns_YYYYMMDD'
    module      TEXT NOT NULL,          -- 'dns-history' | 'fdns-snapshot'
    run_date    TEXT,
    started_at  TEXT,
    finished_at TEXT,
    status      TEXT,                   -- 'finished' | 'failed'
    counters    TEXT,                   -- JSON: hosts, resolved, records, wildcard...
    PRIMARY KEY (domain, run_id),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
```

### 2.5 Idempotency and concurrency

- `run_id` per day (`history_YYYYMMDD` / `fdns_YYYYMMDD`): running twice on the same day **updates in place**, it does not add a row. `first_seen_run_id` never goes backwards; `last_seen_run_id` advances.
- "active" vs "gone" is derived at read time (compare `last_seen_run_id` against the module's latest run for the domain) — same philosophy as `assets`, no status column.
- A snapshot is immutable per run: `DELETE` the rows for that `snapshot_run_id` + `INSERT` everything in one transaction; if the module fails midway, that day's snapshot is simply absent (never half-written) and `monitor_runs.status = 'failed'`.
- Concurrency: the existing `collector_acquire_lock` (per domain) already covers cron × manual.

## 3. Module 1 — `-dh | --dns-history`

### 3.1 Goal

Answer, for a domain: *which hosts ever existed; when they appeared and when they disappeared; what each one's A/AAAA/CNAME was on date X*. This is observation history — it starts empty on the first run and grows per run.

### 3.2 Name universe

In order, union (dedupe, everything scoped to the domain):

1. Host lists from the most recent recon, if any: `domains_found.txt`, `domains_alive.txt`, `domains_without_resolution.txt`, `domains_thirdpart.txt` from the latest `outputs/<domain>/recon_*`.
2. Every FQDN already stored by the module itself (`dns_history_hosts`).
3. Fallback when there is nothing (first run with no recon): `domain` and `www.domain`.
4. *(Optional, Phase 1.1)* seeding via `crt.sh` (keyless source, already used by the repo) — historical names with the certificate `notBefore` as an approximate `first_seen_at`, marked `source='ct'`. Off by default: the module records what was **observed**; "the past before the first run" is a separate decision.

### 3.3 Execution steps

1. Ensure `targets` (upsert), open the database, register `monitor_runs` (start).
2. Create `outputs/<domain>/history_YYYYMMDD/{log,tmp,report}` and point `tmp_dir`/`report_dir` at it.
3. Build the candidate list (§3.2) into `${tmp_dir}/hosts.tmp`.
4. Resolve, with `dig_safe` (2 s timeout, 1 try), 16 hosts in the background at a time (same pattern as `organizing_subdomains`, centralized in `dns_resolve_tsv`/`dns_apex_records_tsv` in `functions/utils.sh`): per host `A`, `AAAA`, `CNAME`; for the zone (apex) `NS`, `MX`, `TXT`, `CAA`, `SOA`. `massdns_resolvers_file` is not used in this delivery — resolution is always through `dig_safe`.
5. Normalize the name (lowercase, no trailing dot) and filter by domain (`^<domain>$` or `\.<domain>$`).
6. Upsert at both levels (`dns_history_hosts`, `dns_history_records`) inside a transaction: insert with first/last = current run; on conflict only advance `last_seen_run_id`/`last_seen_at` (a new `value` is a new row in `dns_history_records`, the old value simply stops being touched — "gone" is derived).
7. Write `report/dns_history_YYYYMMDD.txt` (TSV `fqdn<TAB>rrtype<TAB>value`), `report/dns_history_changes.txt` (new / changed / not answering today vs. the module's previous run) and `monitor_runs` (finish + counters).
8. `message "${domain}" finished` (and `failed` on errors), like every branch of `domains_recon()`.

### 3.4 Schema

```sql
CREATE TABLE IF NOT EXISTS dns_history_hosts (
    domain            TEXT NOT NULL COLLATE NOCASE,
    fqdn              TEXT NOT NULL COLLATE NOCASE,
    first_seen_run_id TEXT NOT NULL,
    last_seen_run_id  TEXT NOT NULL,
    first_seen_at     TEXT NOT NULL,
    last_seen_at      TEXT NOT NULL,
    source            TEXT,             -- 'observed' | 'recon' | 'ct'
    PRIMARY KEY (domain, fqdn)
);

CREATE TABLE IF NOT EXISTS dns_history_records (
    domain            TEXT NOT NULL COLLATE NOCASE,
    fqdn              TEXT NOT NULL COLLATE NOCASE,
    rrtype            TEXT NOT NULL,    -- A|AAAA|CNAME|NS|MX|TXT|CAA|SOA
    value             TEXT NOT NULL,
    first_seen_run_id TEXT NOT NULL,
    last_seen_run_id  TEXT NOT NULL,
    first_seen_at     TEXT NOT NULL,
    last_seen_at      TEXT NOT NULL,
    PRIMARY KEY (domain, fqdn, rrtype, value)
);
CREATE INDEX IF NOT EXISTS idx_dns_history_records_domain ON dns_history_records(domain, fqdn);
```

### 3.5 New dependencies

None. No new binary (dig/host/massdns/sqlite3 are already required), no API key, no new config under `conf.d/`. Network cost: one resolution per candidate — tens to thousands of queries, same order as what `-s` already produces.

## 4. Module 2 — `-fs | --fdns-snapshot`

### 4.1 Goal

Answer: *what are all the FQDNs of this domain today* — a dated snapshot with every RR of each name, and the diff against the previous snapshot. It is the single-target version of what Rapid7 FDNS is for the world.

### 4.2 Name universe

Union of: hosts from module 1 (which includes recon hosts) ∪ FQDNs from previous snapshots ∪ `crt.sh` names (historical, keyless) ∪ brute-force over `dns_wordlists` (same array as `-s | --subdomain-brute`, in conf.d/functions.conf; if empty, the module warns and continues with the rest) ∪ `nsec-walk`/zone transfer when the target allows it (`sources/nsec-walk.sh` and `sources/zonetransfer.sh` already exist — reuse the logic, not the subshell wrapper).

### 4.3 Wildcard

Before enumerating: resolve 3 random labels (`<rand>.<domain>`) with `dig_safe`. If any answers:
- build the wildcard IP/CNAME set;
- every resolved row whose target is in that set is stored with `wildcard=1`;
- the main artifact (`fdns_snapshot.tsv`) excludes wildcard rows; the raw material lives in the full TSV (`fdns_snapshot_all.tsv`).

Without this, the snapshot is a copy of the FDNS quality problem (parking/wildcard dominating the dataset).

### 4.4 Steps

1. Wildcard autodetection (§4.3).
2. Build the universe (§4.2) into `${tmp_dir}/universe.tmp`, dedupe + `sort -u`, all scoped to the domain.
3. Resolve: `dns_resolve_tsv` (`dig_safe` per host for `A`/`AAAA`/`CNAME`, batches of 16) + `dns_apex_records_tsv` for the zone (`NS`/`MX`/`TXT`/`CAA`/`SOA`) — the same helpers as module 1; `massdns_resolvers_file` is not used in this delivery.
4. Mark wildcard (§4.3) and write `report/fdns_snapshot.tsv`, `report/fdns_snapshot_all.tsv`, `report/fdns_snapshot_diff.txt` (new/gone vs. previous snapshot — `diff_file` or a direct query on the database).
5. Transaction: `DELETE FROM fdns_snapshots WHERE snapshot_run_id = ...` + `INSERT` everything; `monitor_runs` finish + counters (`universe`, `resolved`, `wildcard_rows`).
6. `message "${domain}" finished`.

### 4.5 Schema

```sql
CREATE TABLE IF NOT EXISTS fdns_snapshots (
    domain          TEXT NOT NULL COLLATE NOCASE,
    snapshot_run_id TEXT NOT NULL,      -- 'fdns_YYYYMMDD'
    fqdn            TEXT NOT NULL COLLATE NOCASE,
    rrtype          TEXT NOT NULL,
    value           TEXT NOT NULL,
    wildcard        INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (snapshot_run_id, fqdn, rrtype, value),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_fdns_snapshots_domain ON fdns_snapshots(domain, fqdn);
```

Retention: keep everything by default (the cost is MBs, see §7). A large domain (≥ 100 thousand FQDNs) is the case where retention needs a policy — open question (§8).

## 5. Phases, files touched and acceptance criteria

### Phase 0 — foundation (no module logic)

Files: `functions/menu.sh` (2 flags), `functions/usage.sh`, `functions/utils.sh` (`reset_vars`), `functions/check_execution.sh` (conflict/requirement rules), `functions/check_structure.sh` (module branch creating `history_YYYYMMDD`/`fdns_YYYYMMDD`), `support/runtime/schema/collector-results.sql` (`monitor_runs` + 3 tables), `functions/db_usage.sh` (`db_delete_domains` deleting the 4 tables), `collector` (sourcing of `functions/dns_history.sh` and `functions/fdns_snapshot.sh`).

Acceptance: `collector -d x -dh` and `-d x -fs` accepted and routed; `-u x -dh` rejected with the error text; `-dh -fs` accepted; an existing database gains the tables on the next `db_usage()` with no data loss; `db_delete_domains` leaves no orphan rows; `bash -n` on every `.sh` touched.

### Phase 1 — module 1 (`-dh`)

Files: `functions/dns_history.sh` + standalone branch in `functions/domains_recon.sh` (same shape as the existing "Only web app X" branches) + `functions/diff.sh` if the baseline exclusion needs adjusting (preference: date in the artifact name, §2.3).

Acceptance: first run without any prior recon works (apex/www fallback); a second run on the same day duplicates no row and never regresses `first_seen`; a run the next day advances `last_seen`; a host removed from DNS shows up in `dns_history_changes.txt` as "not answering today" and is derivable as inactive in a query; `-dh` outside Docker is blocked by the existing `check_container()`.

### Phase 2 — module 2 (`-fs`) + combination with `-r`

Files: `functions/fdns_snapshot.sh`, standalone branch + combined `-r -dh/-fs` branch in `functions/domains_recon.sh`, `functions/check_execution.sh` (ordering/dependency).

Acceptance: snapshot with a universe coming from history + CT + wordlist; wildcard detected on a test domain with a real wildcard (rows marked, `fdns_snapshot.tsv` without them); diff against the previous snapshot lists new/gone; a re-run on the same day replaces the snapshot transactionally; `-r -fs` runs inside the recon (after `joining_subdomains`, before `organizing_subdomains`) and feeds `domains_found.txt`.

### Phase 3 — cron and documentation

Files: `README.md` (flag table + `-dd` + link to this doc), `docs/collector_how_works_{pt-br,en-us}.md` (tree, sourced-module list, database paragraph, §5.9 tables B and C), `docs/index.html`; PT/EN pair always mirrored, HTML regenerated with `docs/tools/md_to_html.py`. The module flow is documented here (§3/§4) and in the manual §5.9 — `SEQUENCE-DIAGRAM` was not extended (it stays as the shared data-contract reference, §10).

Acceptance: generated HTML IN SYNC with the md (byte-for-byte converter replay), flags present in `menu.sh`, `usage.sh`, README and manual.

### Phase 4 — inside collector

Implemented:

- **Dashboard** (`support/web-report/app.py` + `templates/monitor.html`): `/targets/<domain>/monitor` page with module runs (status/counters/artifact links), host history with `all|active|gone` filtering + search and pagination, the selected host's record history, and the FDNS snapshots (by date, with/without wildcard, fqdn filter). "DNS monitor (-dh/-fs)" link on the target page. Module artifacts served by `/targets/<domain>/monitor/<run_id>/<kind>` through `MONITOR_ARTIFACT_KINDS` (its own whitelist; `run_id` regex-validated and the `kind` must match the run's module).
- **MCP** (`support/mcp/collector-mcp.py` + `support/mcp/MCP.md`): `list_monitor_runs`, `get_dns_history` (status all/active/gone, `since` a run_id or `YYYYMMDD`, `q`, plus records when `host` is given), `list_fdns_snapshots`, `get_fdns_snapshot` (latest by default, `include_wildcard`), `list_monitor_artifact_kinds`, `get_monitor_artifact`. `MONITOR_ARTIFACT_KINDS` mirrored (duplication by design, no shared import). Queries against the monitor tables tolerate an older DB without them (read as empty).
- **LLM / search**: when combined with `-r`, the modules also copy `dns_history_changes.txt` / `fdns_snapshot_diff.txt` into the run's `report_dir`; both were added to `llm_prompt.sh`'s artifact list (they show up in `llm-prompt.txt` and its index) and in the FTS5 `search_index` (via `ingest_search_index`, which indexes every `*.txt` in `report_dir`).
- **Recon fed by history**: in the combined `-r -dh/-fs` mode the modules run in the `-r` branch right after `joining_subdomains()` (snapshot first, history second) and before `dns_history_seed_recon()`/`organizing_subdomains()`, so the names they discovered today (history + CT/NSEC/wordlist) land in `domains_found.txt` and go through resolution/infra/takeover/vhost/webapp in the same run. `dns_history_seed_recon()` (in `functions/dns_history.sh`) merges the domain's `dns_history_hosts` + `fdns_snapshots` (wildcard=0) hosts into `domains_found.txt` — the historical candidates go through the normal resolution/classification stages. No-op when the DB/tables don't exist yet.

## 6. Running from cron

```cron
# snapshot: heavier (wordlist/CT) — runs first
10 3 * * * cd /path/collector && ./collector-docker -d target.com -fs >> /var/log/collector-fs.log 2>&1
# history: lightweight — inherits the names the snapshot found that day
0 6 * * *  cd /path/collector && ./collector-docker -d target.com -dh >> /var/log/collector-dh.log 2>&1
```

- A single `-dh -fs` call covers both, in the right order, if you prefer one job.
- `collector-docker -d` already runs the container with the volumes; without `--report-up`/`--mcp-up` it is attached + `--rm`, so cron waits and exits with `collector`'s exit code. Extra log: `outputs/<domain>/{history,fdns}_YYYYMMDD/log/*.log`.
- No prompts, no interactive input. Concurrency with a manual run: per-domain `flock`; the second process exits with a clear error (exit 1) — it shows up in the cron log and never corrupts state.
- Change notification: `notify` (conf.d/functions.conf / `notify_options`) is already used by the diffs; the module can call it on the `diff` path in Phase 1/2 — optional, does not block delivery.

## 7. Storage and cost (1 domain, order of magnitude)

| | 1,000 hosts | 10,000 hosts | 100,000 hosts |
|---|---|---|---|
| `-dh` state (4 RR per host, ~120 B/row) | 0.48 MB | 4.8 MB | 48 MB |
| `-dh` SCD2 1 year, 100 runs, 5% churn | 2.9 MB | 29 MB | 290 MB |
| `-fs` 1 snapshot (2.5 RR/name) | 0.30 MB | 3 MB | 30 MB |
| `-fs` 365 snapshots/year | 110 MB | 1.1 GB | 11 GB |

The number that decides is the `fdns_snapshots` table for a large domain: 11 GB/year at 100k FQDNs with a daily snapshot. For typical pentest targets (tens to thousands of hosts) a full year fits in hundreds of MB. Contrast: one global FDNS snapshot is 241 GB.

## 8. Risks, limits and open questions

1. **Flag names** — proposal `-dh|--dns-history` and `-fs|--fdns-snapshot`; confirm before coding (the letters do not collide with the 27 options registered in `functions/menu.sh`).
2. **Coverage** — both modules only see what was observed/enumerated. History before the first run exists only with CT seeding (§3.2.4), and even then approximate (`notBefore`, not real `first_seen`). Churn between runs is invisible: running once a month gives monthly resolution.
3. **Large-domain snapshot** — 11 GB/year at 100k names with a daily snapshot. Decide in Phase 2: retention (e.g. keep N daily + 1 per week) or lower frequency above a threshold.
4. **Empty wordlist** — `dns_wordlists` is `()` by default in conf.d/functions.conf. With it empty, `-fs` runs with history + CT only; decide whether to warn (proposed: print a warning) or fail.
5. **DNS load under cron** — resolving thousands of names/day against the target's authoritative servers. Parallelism is the pipeline's existing one (batches of 16 + massdns); no new rate limit. If the target has protection, the daily cron becomes visible noise — an engagement decision, not a code one.
6. **Combined `-r -dh/-fs`** — ordering settled in Phase 4: the modules run after `joining_subdomains()` (before the seed and `organizing_subdomains()`), so the names they discover today enter `domains_found.txt` and go through resolution/infra/takeover/vhost/webapp in the same run; `diff_artifacts`/`db_usage` stay at the recon close-out.
7. **`-dl` with the modules** — out of scope (1 domain per invocation). Later it is a host-side loop, no change to the modules.
8. **`diff_locate_baseline`** — baseline exclusion used to be `/YYYYMMDD/`, which did not match `history_YYYYMMDD/`/`recon_YYYYMMDD/` (§2.3). Resolved in the implementation: the exclusion is now `[/_]YYYYMMDD/` (and the module artifact also carries the date in its name).
