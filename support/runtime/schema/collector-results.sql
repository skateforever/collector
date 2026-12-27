-- collector-sqlite-schema.sqlite
--
-- Schema for the SQLite database that ingests ${domain}_history.csv.
-- Designed for low-resource VPSes (1 vCPU / 2 GB RAM): no daemon, WAL
-- journaling so readers don't block the per-run writer, JSON1 + FTS5
-- already shipped with libsqlite3 if a future detail-level loader needs
-- them. The DB file is canonical: backup is `cp collector-results ...`
-- or `sqlite3 collector-results ".backup '...'"`.

PRAGMA journal_mode = WAL;
PRAGMA synchronous  = NORMAL;
PRAGMA foreign_keys = ON;

-- One row per target domain. Domain is the natural primary key — every
-- collector artifact is scoped to a target FQDN.
CREATE TABLE IF NOT EXISTS targets (
    domain          TEXT PRIMARY KEY COLLATE NOCASE,
    first_seen      TEXT NOT NULL DEFAULT (datetime('now')),
    scope_notes     TEXT,
    -- last_recon_args (item 3.5, --watch daemon): the recon-SHAPING
    -- flags from this target's most recent invocation (menu.sh's
    -- recon_replay_args — target-selection and lifecycle/meta flags
    -- like -ru/-mu/-sd/-dr/-w already excluded there), one per line
    -- (newline-joined, not a control byte like 0x1E — see db_usage.sh's
    -- own comment on why that seemed safer at first but isn't: sqlite3's
    -- CLI re-escapes bytes below 0x20 other than tab/newline on SELECT
    -- output). NOT the raw "$0 $*" command line — _collector_watch_cycle
    -- (collector) splits this back into an array and replays it via
    -- array-expansion into a real "collector -d <domain> <these args>"
    -- subprocess call, never `eval`/`sh -c` over a persisted string.
    -- Updated on every run (see functions/db_usage.sh), not just the
    -- first time a target is seen.
    last_recon_args TEXT
);

-- One row per collector execution. Mirrors the columns of
-- ${domain}_history.csv 1:1, with (domain, run_id) as composite PK.
-- run_id is the per-run directory basename (recon_YYYYMMDD or
-- url_YYYYMMDD), unique per domain per day.
CREATE TABLE IF NOT EXISTS recon_runs (
    domain              TEXT    NOT NULL COLLATE NOCASE,
    run_id              TEXT    NOT NULL,
    run_date            TEXT,
    started_at          TEXT,
    finished_at         TEXT,
    mode                TEXT,
    subdomains          INTEGER,
    subdomains_alive    INTEGER,
    subdomains_added    INTEGER,
    ips                 INTEGER,
    ips_added           INTEGER,
    webapp_consolidated       INTEGER,
    webapp_consolidated_added INTEGER,
    vhosts_strong       INTEGER,
    vhosts_added        INTEGER,
    emails              INTEGER,
    emails_added        INTEGER,
    js_secrets          INTEGER,
    js_params           INTEGER,
    findings_info       INTEGER,
    findings_low        INTEGER,
    findings_medium     INTEGER,
    findings_high       INTEGER,
    findings_critical   INTEGER,
    report_dir          TEXT,
    llm_prompt_path     TEXT,
    status              TEXT,
    vhosts_weak         INTEGER,
    vhost_probe_hits    INTEGER,
    ingested_at         TEXT NOT NULL DEFAULT (datetime('now')),
    PRIMARY KEY (domain, run_id),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_recon_runs_date   ON recon_runs(run_date DESC);
CREATE INDEX IF NOT EXISTS idx_recon_runs_domain ON recon_runs(domain, run_date DESC);
CREATE INDEX IF NOT EXISTS idx_recon_runs_mode   ON recon_runs(mode, run_date DESC);

-- Convenience view: most recent run per target.
CREATE VIEW IF NOT EXISTS latest_run AS
SELECT r.*
FROM recon_runs r
JOIN (
    SELECT domain, MAX(run_date || '|' || run_id) AS k
    FROM recon_runs
    GROUP BY domain
) m ON m.domain = r.domain AND (r.run_date || '|' || r.run_id) = m.k;

-- One row per individual finding (nuclei, subdomain takeover, SaaS
-- misconfig, GraphQL introspection, ...), unlike recon_runs' aggregate
-- findings_critical/findings_high/... counters. Lets a reader ask
-- "which runs/domains did this specific template/CVE show up in" or
-- "when did this finding first appear" without re-parsing every run's
-- raw artifact files. source names the artifact file the row came from
-- (e.g. 'nuclei_scan.result', 'domains_takeover.txt') — the same value
-- app.py's findings() route already stamps into each parsed dict.
-- first_seen_run_id is populated at ingestion time by db_usage.sh,
-- carried forward from any earlier row sharing the same
-- (domain, template, url) identity, so it tracks first appearance
-- across runs rather than just restating the current run_id.
CREATE TABLE IF NOT EXISTS findings (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    domain        TEXT    NOT NULL COLLATE NOCASE,
    run_id        TEXT    NOT NULL,
    source        TEXT    NOT NULL,   -- 'nuclei_scan.result' | 'domains_takeover.txt' | 'webapp_saas_misconfig.txt' | 'webapp_graphql_introspection.txt'
    template      TEXT,
    severity      TEXT,
    url           TEXT,
    raw           TEXT,
    first_seen_run_id TEXT,
    ingested_at   TEXT NOT NULL DEFAULT (datetime('now')),
    FOREIGN KEY (domain, run_id) REFERENCES recon_runs(domain, run_id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_findings_domain   ON findings(domain, severity);
CREATE INDEX IF NOT EXISTS idx_findings_template ON findings(template);

-- One row per distinct asset (subdomain/IP/webapp URL) ever seen for a
-- domain, with cross-run identity — unlike the per-run artifact files
-- (domains_alive.txt, infra_ipv4.txt, webapp_consolidated.txt), which are
-- just snapshots with no notion of "since when" or "still alive". No
-- stored status column: "active" vs "stale" is derived at query time by
-- comparing last_seen_run_id against the domain's current latest_run,
-- the same spirit as the latest_run VIEW above — avoids a second UPDATE
-- code path beyond what db_usage.sh already runs for recon_runs.
-- first_seen_run_id is set once and never touched again; last_seen_run_id
-- advances every run the asset still appears in (see ingest_assets() in
-- db_usage.sh for the upsert that enforces this split).
CREATE TABLE IF NOT EXISTS assets (
    id                INTEGER PRIMARY KEY AUTOINCREMENT,
    domain            TEXT    NOT NULL COLLATE NOCASE,
    asset_type        TEXT    NOT NULL,   -- 'subdomain' | 'ip' | 'webapp'
    value             TEXT    NOT NULL,   -- host/ip/url
    first_seen_run_id TEXT    NOT NULL,
    last_seen_run_id  TEXT    NOT NULL,
    UNIQUE(domain, asset_type, value),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_assets_domain ON assets(domain, asset_type);

-- Cross-target full-text index for /search (support/web-report/app.py),
-- replacing the live grep-over-every-*.txt-file that route used to do on
-- every request. Populated by ingest_search_index() in db_usage.sh, one
-- row per line of every *.txt file in a run's report_dir — same file set
-- /search's old grep loop walked. Only the latest run per domain stays
-- indexed (ingest_search_index deletes a domain's old rows before
-- inserting the new run's), mirroring /search's own "latest_run only"
-- behavior from before this table existed. No rowid/external-content
-- mapping: this table is rebuilt from scratch per domain each run, it
-- never needs to track a separate source-of-truth table.
CREATE VIRTUAL TABLE IF NOT EXISTS search_index USING fts5(
    domain, run_id, file, line_no UNINDEXED, content,
    tokenize = 'unicode61'
);

-- ─────────────────────────────────────────────────────────────────────
-- Per-domain DNS monitoring modules (-dh|--dns-history, -fs|--fdns-snapshot)
--
-- These four tables are written by functions/dns_history.sh and
-- functions/fdns_snapshot.sh, not by db_usage()'s CSV path. They exist so
-- the collector can keep the equivalent of a per-domain SecurityTrails
-- (host + record history) and a per-domain Rapid7 FDNS (dated forward-DNS
-- snapshot) — see docs/dns-monitoring-modules-pt-br.md.
--
-- monitor_runs is deliberately NOT recon_runs: a module run must not
-- become the dashboard's latest_run nor bump the recon counters. Every
-- "active vs gone" answer is derived at query time by comparing the
-- latest run_id in this table against the row's first/last_seen_run_id,
-- same philosophy as `assets` (no stored status column).
-- ─────────────────────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS monitor_runs (
    domain      TEXT NOT NULL COLLATE NOCASE,
    run_id      TEXT NOT NULL,          -- 'history_YYYYMMDD' | 'fdns_YYYYMMDD'
    module      TEXT NOT NULL,          -- 'dns-history' | 'fdns-snapshot'
    run_date    TEXT,
    started_at  TEXT,
    finished_at TEXT,
    status      TEXT,                   -- 'running' | 'finished' | 'failed'
    counters    TEXT,                   -- JSON: hosts/records or universe/resolved/wildcard_rows
    PRIMARY KEY (domain, run_id),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);

-- Module 1 (-dh): every FQDN ever observed for the domain, with
-- first/last seen in run granularity.
CREATE TABLE IF NOT EXISTS dns_history_hosts (
    domain            TEXT NOT NULL COLLATE NOCASE,
    fqdn              TEXT NOT NULL COLLATE NOCASE,
    first_seen_run_id TEXT NOT NULL,
    last_seen_run_id  TEXT NOT NULL,
    first_seen_at     TEXT NOT NULL,
    last_seen_at      TEXT NOT NULL,
    source            TEXT,             -- 'observed' | 'recon' | 'ct'
    PRIMARY KEY (domain, fqdn),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);

-- Module 1 (-dh): every (fqdn, rrtype, value) ever resolved, with
-- first/last seen. A record that stops being observed simply stops
-- advancing last_seen_run_id; a changed value is a NEW row (the old one
-- stays in history) — that is the DNS-history behaviour of a passive-DNS
-- provider, without daily snapshots.
CREATE TABLE IF NOT EXISTS dns_history_records (
    domain            TEXT NOT NULL COLLATE NOCASE,
    fqdn              TEXT NOT NULL COLLATE NOCASE,
    rrtype            TEXT NOT NULL,    -- A|AAAA|CNAME|NS|MX|TXT|CAA|SOA
    value             TEXT NOT NULL,
    first_seen_run_id TEXT NOT NULL,
    last_seen_run_id  TEXT NOT NULL,
    first_seen_at     TEXT NOT NULL,
    last_seen_at      TEXT NOT NULL,
    PRIMARY KEY (domain, fqdn, rrtype, value),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_dns_history_records_domain ON dns_history_records(domain, fqdn);

-- Module 2 (-fs): dated forward-DNS snapshot — one row per (name, rrtype,
-- value) per snapshot_run_id. A snapshot is immutable per run (DELETE +
-- INSERT inside one transaction for that run_id). wildcard=1 marks rows
-- whose value is part of the zone's wildcard answer set (probed with
-- random labels before enumeration) so they can be excluded from the
-- "found FQDNs" view without losing the raw observation.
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

-- Horizontal domain correlation (sources/hdc.sh): one row per domain
-- correlated to a target by the automatic hdc source that runs on every
-- recon. SCD2-style like dns_history_hosts: first/last seen in run
-- granularity (run_id = recon_YYYYMMDD), with the score and the signals /
-- evidence that justified the link kept per row so the dashboard can show
-- why a domain was accepted. "Active vs gone" is derived by comparing the
-- target's latest recon run_id with last_seen_run_id — no stored status.
CREATE TABLE IF NOT EXISTS correlated_domains (
    domain            TEXT NOT NULL COLLATE NOCASE,
    fqdn              TEXT NOT NULL COLLATE NOCASE,
    score             INTEGER NOT NULL DEFAULT 0,
    level             TEXT NOT NULL DEFAULT 'accepted', -- accepted | review
    signals           TEXT,             -- comma list: ownerid,dkim_tenant,...
    evidence          TEXT,             -- human-readable key=value pairs
    first_seen_run_id TEXT NOT NULL,
    last_seen_run_id  TEXT NOT NULL,
    first_seen_at     TEXT NOT NULL,
    last_seen_at      TEXT NOT NULL,
    PRIMARY KEY (domain, fqdn),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_correlated_domains_domain ON correlated_domains(domain, score DESC);
