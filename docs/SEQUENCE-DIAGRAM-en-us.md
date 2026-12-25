# collector — architecture, sequence diagrams & integration guide

This document has two jobs:

1. **Explain how collector runs** — the pipeline a target goes through, which
   processes talk to which across the host/container boundary, and the full
   call sequence from `collector-docker -d <target>` to the dashboard/MCP
   server serving results.
2. **Explain how to extend collector** — the data structures and call
   contracts a new OSINT source, scanner, or output consumer must follow to
   be wired in correctly, with its own sequence diagram per integration
   point.

Everything here is derived directly from the code (`collector`,
`functions/*.sh`, `sources/*.sh`, `scans/*.sh`, `conf.d/*.conf`,
`support/web-report/app.py`, `support/mcp/collector-mcp.py`), not from the
README's usage examples. A browser-friendly version with the same diagrams
is in [`sequence-diagram-en-us.html`](sequence-diagram-en-us.html). A Portuguese
mirror of both files exists as
[`SEQUENCE-DIAGRAM-pt-br.md`](SEQUENCE-DIAGRAM-pt-br.md) /
[`sequence-diagram-pt-br.html`](sequence-diagram-pt-br.html).

## Table of contents

**Part A — Using collector**
- [1. What it is](#1-what-it-is)
- [2. Integration points (system-level)](#2-integration-points-system-level)
- [3. Target objectives (the recon pipeline)](#3-target-objectives-the-recon-pipeline)
- [4. End-to-end execution sequence](#4-end-to-end-execution-sequence)
- [5. Post-run consumption (dashboard & MCP reads)](#5-post-run-consumption-dashboard--mcp-reads)
- [6. Service lifecycle & shutdown](#6-service-lifecycle--shutdown)
- [7. Domain-list and URL-only modes](#7-domain-list-and-url-only-modes)
- [8. Output layout](#8-output-layout)

**Part B — Integrating a new tool**
- [9. Extension points overview](#9-extension-points-overview)
- [10. Data structures every integration touches](#10-data-structures-every-integration-touches)
- [11. Integrating an OSINT source (sources/*.sh)](#11-integrating-an-osint-source-sourcessh)
- [12. Integrating a scanner (scans/*.sh)](#12-integrating-a-scanner-scanssh)
- [13. Exposing a new artifact in the dashboard/MCP](#13-exposing-a-new-artifact-in-the-dashboardmcp)
- [14. Adding a config section or secret](#14-adding-a-config-section-or-secret)
- [15. Full combined flow — a new tool from source to dashboard](#15-full-combined-flow--a-new-tool-from-source-to-dashboard)

---

# Part A — Using collector

## 1. What it is

`collector` is a Bash orchestrator, run exclusively inside Docker, that
automates recon for pentesting/bug bounty: subdomain discovery across 60+
OSINT sources, DNS/infra mapping, web app discovery and enumeration,
JS/param extraction, vulnerability scanning (nmap/nuclei/shodan), and email
OSINT. Every run's output lands under `outputs/<domain>/recon_<date>/` and is
upserted into a shared SQLite DB (`support/database/collector-results`).
Two services can be brought up on top of that state: a Flask+HTMX
dashboard and an MCP server — neither one triggers a scan. The MCP server is
read-only; the dashboard opens SQLite with `mode=ro` for every read path, and
its only write is the explicit domain delete (`POST /targets/delete`, or
`-dd|--delete-domains` from the CLI), which removes that domain's rows from
every table. `db_usage()` inside the recon flow is the only writer during a
run.

## 2. Integration points (system-level)

```mermaid
flowchart TB
    subgraph HostMachine["Host machine"]
        CD["collector-docker (wrapper)<br/>+ cron / systemd timer"]
        OUT[("outputs/ bind mount")]
        DBVOL[("support/database/ bind mount")]
        MCPRUN[("support/mcp/run/ bind mount")]
        ClientApp["MCP client<br/>Claude Desktop / Claude Code"]
    end

    subgraph Container["Docker container (collector:latest)"]
        Entry["collector entrypoint<br/>(PID 1)"]
        Conf["conf.d/*.conf"]
        Func["functions/*.sh<br/>(orchestrator)"]
        Scans["scans/*.sh<br/>nmap · nuclei · shodan · acunetix"]
        Sources["sources/*.sh<br/>60+ OSINT integrations"]
        Gunicorn["web-report app.py<br/>under gunicorn"]
        MCPsrv["collector-mcp.py"]
    end

    subgraph External["External services"]
        OSINT["OSINT / recon APIs<br/>crt.sh, shodan, censys, virustotal,<br/>github, securitytrails, ..."]
        VulnFeeds["Scanner feeds<br/>nuclei templates, acunetix, shodan"]
        Notify["notify webhooks<br/>Discord / Slack / Telegram / Teams / Signal"]
        CF["Cloudflare quick tunnel<br/>(opt-in)"]
    end

    CD -- "docker run / exec, mounts volumes" --> Entry
    Entry --> Conf
    Entry --> Func
    Func --> Scans
    Func --> Sources
    Sources <-- "HTTPS, API keys from<br/>apis-recon.conf / apis-emails.conf" --> OSINT
    Scans <-- "HTTPS" --> VulnFeeds
    Func -- "writes report/ + log/" --> OUT
    Func -- "upsert (idempotent on run_id)" --> DBVOL
    Func -- "run start/finished" --> Notify
    Func -. "spawn background" .-> Gunicorn
    Func -. "spawn background" .-> MCPsrv
    Gunicorn -- "SELECT latest_run<br/>read artifacts" --> OUT
    Gunicorn -- "SELECT latest_run" --> DBVOL
    Gunicorn -. "optional, exposes :8000" .-> CF
    MCPsrv -- "read, path-translated<br/>container → host" --> OUT
    MCPsrv -- "read" --> DBVOL
    MCPsrv -- "pidfile/logfile" --> MCPRUN
    ClientApp -- "MCP over stdio or<br/>streamable-HTTP :8010" --> MCPsrv
    CF -. "public https://*.trycloudflare.com" .-> Internet[("Internet")]
```

Key points this diagram makes concrete:

- **Scripts are mounted read-only from the host** (`collector`, `functions/`,
  `scans/`, `sources/`, `support/runtime/`, `conf.d/`) — code changes are live
  without rebuilding the image; only binaries/packages need a rebuild.
- **The SQLite DB and `outputs/` are the only shared state** between the recon
  flow, the dashboard, and the MCP server. Nothing else synchronizes them.
- **The MCP server runs on the host**, not inside the container — it has to
  rewrite every `report_dir` it reads from the DB (a container-side path like
  `/opt/collector/outputs/<domain>/<run>/report`) to the host-side
  `OUTPUT_DIR` before touching the filesystem. The dashboard doesn't need this
  because it runs inside the same container the paths were written from.
- **Notify and the Cloudflare tunnel are both opt-in, fire-and-forget**: a
  failed webhook or tunnel never fails the run.

## 3. Target objectives (the recon pipeline)

For any single target, this is the pipeline collector tries to drive to
completion — each stage's output seeds the next:

```mermaid
flowchart LR
    D["Domain"] --> SE["Subdomain enumeration<br/>60+ sources + bruteforce"]
    SE --> RES["DNS resolution<br/>+ aliveness"]
    RES --> INF["Infra mapping<br/>ASN / CIDR / PTR sweep"]
    INF --> TAKEOVER["Takeover scan<br/>CNAME chain + provider fingerprint"]
    TAKEOVER --> WD["Webapp discovery<br/>HTTP probe + vhost validation"]
    WD --> TECH["Tech fingerprint"]
    TECH --> ENUM["Enumeration<br/>dirsearch / gobuster + robots / sitemap"]
    ENUM --> CRAWL["Crawling<br/>JS secrets/params + spider"]
    CRAWL --> SCAN["Vulnerability scan<br/>nmap / nuclei / shodan"]
    SCAN --> MAIL["Email OSINT"]
    MAIL --> DIFF["Diff vs. previous run"]
    DIFF --> LLM["LLM bundle<br/>prompt + json"]
    LLM --> HIST["Persisted history<br/>CSV + SQLite"]
    HIST --> DELIV["Delivery<br/>Dashboard / MCP / Notify"]
```

Two things make this a loop rather than a one-shot script: `diff_artifacts()`
/`diff_domains()` compare every artifact against the previous `recon_*` run
for that domain (feeding `*_diff.txt` and the notify channel with only what's
new), and the infra/vhost stages feed newly discovered hosts back into DNS
resolution within the same run (ASN/PTR sweep hits and confirmed vhost_probe
hits are re-resolved and merged into `domains_found.txt`/`domains_alive.txt`
before the webapp stages run).

With `-dh|--dns-history` and/or `-fs|--fdns-snapshot`, the DNS monitoring
modules join the pipeline right **after** `joining_subdomains()` and before
`diff_domains()`/`organizing_subdomains()`: `fdns_snapshot_run()` first,
`dns_history_run()` second, and `dns_history_seed_recon()` merging what both
of them know into `domains_found.txt`, so those names go through resolution,
infra, takeover, vhost and webapp in the same run (§4.1). Without `-r`, the
same modules run standalone (cron mode) and write to
`outputs/<domain>/{history,fdns}_YYYYMMDD/` and to their own tables — they
never become the dashboard's `latest_run`.

## 4. End-to-end execution sequence

A single run of
`collector-docker -d target.com --recon --webapp-discovery --report-up --mcp-up`,
from the operator's command to both services being up and announced.

```mermaid
sequenceDiagram
    autonumber
    actor Op as Operator
    participant Host as collector-docker (host)
    participant Ctr as collector (container, PID 1)
    participant Cfg as conf.d/*.conf
    participant Orc as functions/*.sh (orchestrator)
    participant Src as sources/*.sh (60+ OSINT)
    participant Scn as scans/*.sh
    participant FS as outputs/&lt;domain&gt;/ (filesystem)
    participant DB as SQLite (collector-results)
    participant Ntf as notify webhooks
    participant Dash as web-report (gunicorn)
    participant MCP as collector-mcp.py

    Op->>Host: collector-docker -d target.com --recon --webapp-discovery --report-up --mcp-up
    Host->>Ctr: docker run (injects volumes + port, resolves config)
    activate Ctr
    Ctr->>Cfg: source operation.conf, functions.conf,<br/>apis-recon.conf / apis-emails.conf (or .example fallback)
    Ctr->>Orc: source functions/*.sh, scans/*.sh
    Ctr->>Ctr: check_binaries, check_execution, check_directory_permission
    Ctr->>Orc: menu() dispatches to domains_recon()

    rect rgba(100,120,200,0.12)
    Note over Orc,Src: Phase 1 — start & subdomain discovery
    Orc->>Ntf: message(start) → webhook
    Orc->>Orc: create_directory_structure, check_parameter_dependency
    Orc->>Src: subdomains_recon() sources 60+ scripts
    loop every OSINT source (crt.sh, shodan, censys, virustotal, github, securitytrails, ...)
        Src->>Src: query external API with apis-recon.conf key (blank-safe)
    end
    Src->>FS: append hits → domains_found.txt / tmp/*.tmp
    Orc->>Orc: joining_subdomains, diff_domains, organizing_subdomains
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,FS: Phase 2 — infra mapping, port/IP scan, webapp discovery
    Orc->>Orc: infra_data() → infra_ipv4.txt / infra_as.txt
    Orc->>Scn: takeover_scan() over domains_without_resolution.txt
    Scn->>FS: domains_takeover.txt (STRONG/MEDIUM/WEAK)
    Orc->>Src: asn-sweep.sh + ptr-sweep.sh over infra_ipv4.txt
    Src->>FS: new hosts merged back into domains_found.txt (re-resolved)
    Orc->>Scn: nmap_scan() / shodan_scan()
    Scn->>FS: scan/nmap/*, scan/shodan/*
    Orc->>Orc: webapp_alive() HTTP(S) probe over domains_alive.txt
    Orc->>Orc: vhost-check.sh / vhost-probe.sh<br/>(writes /etc/hosts, confirmed hits merged back)
    Orc->>FS: build_consolidated_urls → webapp_consolidated.txt
    Orc->>Orc: webapp_tech() fingerprinting
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,Scn: Phase 3 — emails, crawling & vulnerability scan
    Orc->>Src: emails_recon()
    Orc->>Orc: crawler_js / crawler_params / spider.sh
    Orc->>FS: webapp_js_secrets.txt, webapp_js_params.txt
    Orc->>Scn: nuclei_scan() (when --webapp-scan)
    Scn->>FS: scan/nuclei/nuclei_scan.result
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,DB: Phase 4 — diff, LLM bundle & persistence
    Orc->>FS: diff_artifacts() vs. previous recon_* run for this domain
    Orc->>FS: build_llm_prompt() / build_llm_json() → llm-prompt.txt
    Orc->>FS: record_history() → &lt;domain&gt;_history.csv
    Orc->>DB: db_usage() upserts targets/recon_runs (idempotent on run_id)
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,MCP: Phase 5 — service delivery
    Orc->>Dash: start_web_report() spawns gunicorn (background)
    activate Dash
    Dash-->>Orc: pidfile confirmed alive → "dashboard is up"
    opt cloudflare_tunnel = yes
        Dash->>Dash: start_cloudflare_tunnel() → https://*.trycloudflare.com
    end
    Orc->>MCP: start_mcp_server() spawns collector-mcp.py (background)
    activate MCP
    MCP-->>Orc: pidfile confirmed alive → "MCP server is up"
    Orc->>Ntf: message(finished) → webhook
    end

    Ctr->>Ctr: _collector_hold_for_dashboard / _collector_hold_for_mcp_server<br/>(polls pidfiles, keeps PID 1 alive so the namespace survives)
    deactivate Ctr
```

Note the two `start_*` calls happen **before** `message(finished)`, and
`message()` itself prints its final line immediately rather than deferring
it — both are deliberate fixes baked into the current code: deferring the
"finished!" line used to mean it only appeared once the container (and its
possibly hours-long dashboard hold) stopped.

`takeover_scan()` deliberately runs **before** the ASN/PTR sweep and before
`vhost_check`/`vhost_probe`: `vhost_check` prunes confirmed vhosts out of
`domains_without_resolution.txt` (takeover's own input), which would hide
those hosts from the takeover check entirely if it ran after.

### 4.1 Continuous DNS monitoring (`-dh` / `-fs`)

Both modules are **per domain** (one domain per invocation, meant for cron)
and independent of the recon — the same functions run standalone or combined
with `-r|--recon`, writing to their own directories and to their own tables
(never to `recon_runs`).

```mermaid
sequenceDiagram
    autonumber
    actor Op as Operator / cron
    participant Orc as domains_recon.sh
    participant DNS as Authoritative DNS / crt.sh
    participant DB as SQLite (collector-results)
    participant FS as outputs/&lt;domain&gt;/

    alt standalone (-dh / -fs only, no -r)
        Op->>Orc: collector -d example.com -dh / -fs
        Orc->>FS: create_directory_structure → {fdns,history}_YYYYMMDD/
    else combined with -r (inside the recon)
        Op->>Orc: collector -d example.com -r -dh -fs
        Orc->>Orc: subdomains_recon() → joining_subdomains() → domains_found.txt
    end
    opt -fs|--fdns-snapshot (always before -dh)
        Orc->>DNS: wildcard probe (random labels A/AAAA/CNAME)
        Orc->>DNS: crt.sh + NSEC walk/AXFR + resolve the universe
        Orc->>FS: fdns_snapshot.tsv · fdns_snapshot_all.tsv · fdns_snapshot_diff.txt
        Orc->>DB: tx: monitor_runs (fdns_YYYYMMDD) + fdns_snapshots (replaces the day's snapshot)
    end
    opt -dh|--dns-history
        Orc->>DNS: resolves A/AAAA/CNAME for every known name + apex records
        Orc->>FS: dns_history_YYYYMMDD.txt · dns_history_changes.txt
        Orc->>DB: tx: monitor_runs (history_YYYYMMDD) + dns_history_hosts + dns_history_records
    end
    opt combined with -r
        Orc->>DB: dns_history_seed_recon() reads dns_history_hosts + fdns_snapshots (wildcard=0)
        Orc->>Orc: hosts merged into domains_found.txt before diff_domains()/organizing_subdomains()
    end
    Orc-->>Op: Monitor Summary (standalone) / Run Summary (recon)
```

- **Idempotent per day:** `run_id` is `history_YYYYMMDD`/`fdns_YYYYMMDD`; re-running on the same day updates in place (`first_seen_run_id` never regresses, `last_seen_run_id` advances; the day's snapshot is replaced inside one transaction).
- **Active/gone is derived, not stored:** the module's latest `run_id` is compared against `first_seen_run_id`/`last_seen_run_id` — same philosophy as `assets`.
- **Order when combined:** `-fs` before `-dh` (the snapshot's universe feeds the history), both before the seed and `organizing_subdomains()` — see §3.
- **Never through the `db_usage()` CSV:** each module writes its own tables in its own transaction against the schema (§10.5).

## 5. Post-run consumption (dashboard & MCP reads)

Once a run has written to the DB and `outputs/`, both services answer queries
independently — neither one calls back into the recon flow. The dashboard can
also delete a domain on explicit operator confirmation (`POST /targets/delete`,
same effect as `-dd|--delete-domains`; see §5 in the usage manual) — that is
its only write path, it commits the DB deletion before removing
`outputs/<domain>/`, and no read path ever writes.

Each target also has the `/targets/<domain>/monitor` page, which reads the
module tables (`monitor_runs`, `dns_history_hosts`, `dns_history_records`,
`fdns_snapshots`): module runs with status/counters, host history with an
`all|active|gone` filter + search, per-host records and FDNS snapshots by
date (with an option to include wildcard rows). On the MCP side, six tools
expose the same data (`list_monitor_runs`, `get_dns_history`,
`list_fdns_snapshots`, `get_fdns_snapshot`, `list_monitor_artifact_kinds`,
`get_monitor_artifact`), and the artifacts are served at
`/targets/<domain>/monitor/<run_id>/<kind>` through `MONITOR_ARTIFACT_KINDS`
(its own whitelist mirrored in `app.py`/`collector-mcp.py` — §10.6).

```mermaid
sequenceDiagram
    autonumber
    actor User as Analyst (browser)
    actor Agent as MCP client (Claude Desktop/Code)
    participant Dash as web-report (gunicorn :8001→:8000)
    participant MCP as collector-mcp.py (stdio / HTTP :8010)
    participant DB as SQLite (collector-results)
    participant FS as outputs/ (host-mounted)

    User->>Dash: GET /target/&lt;domain&gt;
    Dash->>DB: SELECT latest_run / recon_runs
    Dash->>FS: read whitelisted report artifacts
    Dash-->>User: HTMX fragment (findings, diffs, screenshots)

    Agent->>MCP: tool call, e.g. get_findings(domain)
    MCP->>DB: SELECT report_dir, run_id
    MCP->>MCP: safe_report_path(): rewrite container-side<br/>output_dir prefix → host-side OUTPUT_DIR
    MCP->>FS: read artifact (shares nuclei parser + whitelist with Dash)
    MCP-->>Agent: JSON result
```

## 6. Service lifecycle & shutdown

`--shutdown` replaces the old separate `--report-down`/`--mcp-down` flags:
there's exactly one way to stop either service, whether it was reached via
`collector --shutdown` or a `docker stop` on the container.

```mermaid
sequenceDiagram
    autonumber
    actor Op as Operator
    participant Host as collector-docker (host)
    participant Ctr as collector (container, PID 1)
    participant Dash as web-report (gunicorn)
    participant MCP as collector-mcp.py

    alt collector --shutdown
        Op->>Host: collector-docker --shutdown
        Host->>Ctr: forwards --shutdown
        Ctr->>Dash: stop_web_report() SIGTERM → wait → SIGKILL escalation
        Ctr->>MCP: stop_mcp_server() SIGTERM → wait → SIGKILL escalation
        Ctr-->>Host: exit 0 if both stopped cleanly, else exit 1
    else docker stop (or Ctrl-C on a foreground run)
        Op->>Host: docker stop collector-reconnaissance
        Host->>Ctr: SIGTERM to PID 1
        Ctr->>Ctr: trap SIGTERM: print "Execution terminated.",<br/>stop_web_report, stop_mcp_server, exit 143
    end
    Ctr->>Ctr: cleanup_global(): signal stray children (not Dash/MCP's own pid),<br/>settle-poll them dead, flush log, release flock, exit
```

The settle-poll and explicit pid exclusion exist because of a concrete,
reproduced bug class: inside Docker, collector is the container's PID 1, so
the dashboard/MCP processes it just spawned get reparented to it the instant
their own launching subshell exits — a blind `pkill -P $$` at that point would
kill the service seconds after confirming it was alive.

## 7. Domain-list and URL-only modes

Two narrower entry points reuse the same per-target machinery:

- **`-dl <file>` (domain list)**: by default does **not** run inside one
  container — `collector-docker` intercepts `-dl` on the host, validates
  every target's DNS A record (`<stem>.valid` for resolving domains,
  `<stem>.skipped` for non-resolving ones — only `.valid` runs — and it
  refuses to start if either file already exists), and starts an
  independent `docker run -d --name collector-dl-<domain>` per valid
  target, capped by `collector_domainlist_max_parallel`
  (`conf.d/operation.conf`, default `10`) and labeled
  `collector.scope=domain-list` (what `--shutdown domain-list` sweeps by).
  Each container acquires/releases its own `flock` normally
  (`collector_acquire_lock()` is already per-domain, so real parallel
  containers don't collide with each other) and gets removed by
  `collector-docker` itself as soon as it finishes. The terminal shows a
  frame that refreshes every ~2s with what's running/queued/done, instead
  of N containers' raw logs. Only real container failures are written to
  `<stem>.failed` and have their newest `recon_YYYYMMDD/` directory renamed
  `recon_YYYYMMDD.failed/`. Ctrl-C is two-stage: the first press stops
  launching new targets and lets running ones finish in the background; a
  second press within 5 s force-removes only that invocation's containers.
  The old loop inside `collector` itself (`collector:638-688`, the Phase
  1–5 sequence once per line in a subshell) still exists as a fallback — it's still the path used when `-dl` is
  combined with `--report-up`/`--mcp-up` (that case keeps the usual single
  persistent container, not the per-domain scheme) or when someone runs
  `collector -dl ...` manually inside an already-up container.
- **`-u <url>` (single URL)**: skips subdomain discovery and infra mapping
  entirely — reachability is a single `dig` check, then it runs
  `webapp_enum → robots/sitemap → tech/crawl/scan → aquatone` directly against
  that one target before the same persistence/delivery phases (4–5 above).

The `-dl` orchestration loop itself, from the operator's command to the final
tally:

```mermaid
sequenceDiagram
    autonumber
    actor Op as Operator
    participant Host as collector-docker (host)
    participant Ctr as collector-dl-&lt;domain&gt; containers

    Op->>Host: collector-docker -dl &lt;file&gt; --recon
    Host->>Host: read &lt;file&gt; (blank / # comment lines skipped)<br/>DNS A validation → &lt;stem&gt;.valid / &lt;stem&gt;.skipped<br/>(refuses to start if either file already exists)
    Host->>Host: build queue from &lt;stem&gt;.valid (resolving targets only)
    loop while queue not empty or any container still running
        Host->>Ctr: docker run -d --name collector-dl-&lt;domain&gt;<br/>--label collector.scope=domain-list (no --rm)<br/>collector -d &lt;domain&gt; &lt;replayed flags&gt;<br/>up to collector_domainlist_max_parallel concurrent (default 10)
        Ctr->>Ctr: collector -d &lt;domain&gt; (PID 1) — normal recon pipeline,<br/>acquires/releases its OWN flock via collector_acquire_lock()<br/>on outputs/&lt;domain&gt;/.collector.lock
        Host->>Host: redraw status frame (~2s): running / queued / done
        Host->>Ctr: docker ps -f name=^&lt;cname&gt;$ -f status=running<br/>(poll — docker run -d detaches immediately, no host PID to watch)
        alt still running
            Ctr-->>Host: keep tracking, poll again next frame
        else exited
            Host->>Ctr: docker inspect -f '{{.State.Status}}' / '{{.State.ExitCode}}' &lt;cname&gt;
            Host->>Host: tally success/fail; failure → &lt;stem&gt;.failed<br/>rename recon_YYYYMMDD/ → recon_YYYYMMDD.failed/
            Host->>Ctr: docker rm &lt;cname&gt;
        end
    end
    Host->>Op: final tally: N succeeded, M failed

    alt Ctrl-C mid-run
        Op->>Host: 1st SIGINT — stops launching new targets,<br/>already-running containers finish in background
        Op->>Host: 2nd SIGINT within 5 s — force-removes only<br/>this invocation's containers (no .failed written)
    else later cleanup
        Op->>Host: collector-docker --shutdown domain-list
        Host->>Ctr: docker rm -f by label collector.scope=domain-list<br/>(bare --shutdown sweeps every scope)
    end
```

## 8. Output layout

```
<domain>/
├── history_YYYYMMDD/                        -dh module (standalone or combined in the recon)
│   ├── log/history_YYYYMMDD.log
│   ├── tmp/
│   └── report/
│       ├── dns_history_YYYYMMDD.txt         resolved records of the run (fqdn<TAB>rrtype<TAB>value)
│       └── dns_history_changes.txt          new/gone vs. the module's previous run
├── fdns_YYYYMMDD/                           -fs module (standalone or combined in the recon)
│   ├── log/fdns_YYYYMMDD.log
│   ├── tmp/
│   └── report/
│       ├── fdns_snapshot_all.tsv            full snapshot (fqdn<TAB>rrtype<TAB>value<TAB>wildcard)
│       ├── fdns_snapshot.tsv                wildcard=0 rows only
│       └── fdns_snapshot_diff.txt           new/gone vs. the previous snapshot
└── recon_YYYYMMDD/
    ├── log/recon_YYYYMMDD.log
    ├── tmp/                                       intermediate files
    └── report/
        ├── <domain>_history.csv                   per-run trend log
        ├── collector-report-<domain>.json         every report/ file packed into one JSON doc, for LLM/API consumption
        ├── domains_found.txt                      all discovered subdomains
        ├── domains_diff.txt                        delta vs. previous run
        ├── domains_alive.txt                       subdomains that resolve
        ├── domains_without_resolution.txt         candidates for vhost probing
        ├── domains_excluded.txt
        ├── domains_takeover.txt                   subdomain-takeover candidates (vhost<TAB>cname_chain<TAB>provider<TAB>confidence<TAB>fpr), STRONG/MEDIUM/WEAK
        ├── domains_aliases.txt
        ├── domains_thirdpart.txt
        ├── domains_infrastructure.txt
        ├── domains_internal_ipv4.txt
        ├── domains_external_ipv4.txt
        ├── domains_external_ipv6.txt
        ├── zone_transfer.txt
        ├── infra_as.txt
        ├── infra_ipv4.txt / infra_ipv4_diff.txt
        ├── infra_ipv6.txt / infra_blocks.txt
        ├── webapp_consolidated.txt                all live HTTP(S) URLs (DNS + validated vhosts)
        ├── webapp_consolidated_diff.txt
        ├── etc_hosts_file.txt                     vhost→IP map (ip<TAB>hostname) injected into /etc/hosts — vhost_check STRONG + confirmed vhost_probe hits, combined
        ├── vhost_subdomains_strong.txt            STRONG vhost_check hits (curl + httpx both disagree with baseline)
        ├── vhost_subdomains_weak.txt              WEAK vhost_check hits (only one of curl/httpx disagreed) — manual review only, never auto-injected
        ├── vhost_subdomains_diff.txt              STRONG hits new since the previous run (drives the notify channel)
        ├── vhost_probe_hits.txt                   confirmed vhost_probe hits, same layout as vhost_subdomains_*.txt (scheme://host<TAB>ip:port<TAB>Size<TAB>Hash<TAB>tag; tag is always CONFIRMED) — merged into etc_hosts_file.txt too, same bar as STRONG
        ├── email_recon.txt / email_recon_diff.txt
        ├── robots_urls.txt
        ├── sitemap_urls.txt                       URLs harvested from sitemap.xml (recursive sitemapindex)
        ├── webapp_js_secrets.txt                  hardcoded keys/tokens/JWTs in JS
        ├── webapp_js_params.txt                   param names + DOM sinks (SQLi/XSS/SSRF/...)
        ├── webapp_js_api.txt                      API calls reconstructed from JS (method/url/body), raw text
        ├── webapp_js_api_openapi.yaml             same calls as an OpenAPI 3.0 doc (x-source: file:line)
        ├── webapp_js_api_postman_collection.json  same calls as a Postman Collection v2.1 ({{baseUrl}} var)
        ├── llm-prompt.txt                         LLM bundle: all artifacts
        ├── scan/
        │   ├── nmap/nmap_scan.txt
        │   ├── nuclei/nuclei_scan.result
        │   ├── nuclei/nuclei_scan_diff.txt
        │   ├── nuclei/nuclei_web_fuzzing.result
        │   ├── nuclei/nuclei_takeover.txt         takeover_scan()'s own nuclei http/takeovers/ run (feeds domains_takeover.txt)
        │   └── shodan/shodan_scan.txt
        └── webapp/
            ├── aquatone/                          screenshots
            ├── enum/                              gobuster + dirsearch output
            ├── javascript/                        downloaded JS files
            ├── params/                             katana + waybackurls output
            └── tech/                               response headers / fingerprinting
```

Shared, cross-run state lives **outside** this tree: `support/database/collector-results`
(SQLite, read by the dashboard and MCP server) and `support/web-report/run/` /
`support/mcp/run/` (pidfiles + logs for the two background services).

---

# Part B — Integrating a new tool

This part is a contract reference: what files to touch, what shape your
integration's output must have, and what every downstream stage assumes about
that shape. Every rule below is enforced by a real call site in the code —
file paths are given so you can check the current behavior before relying on
this document.

## 9. Extension points overview

```mermaid
flowchart TB
    subgraph T1["① OSINT source — new subdomains/hosts"]
        direction TB
        S1["sources/&lt;name&gt;.sh"] --> S2["conf.d/apis-recon.conf(.example)"]
        S2 --> S3["functions/domains_sources.sh<br/>(source_files array)"]
        S3 --> S4["functions/files.sh<br/>joining_subdomains() parser case"]
    end
    subgraph T2["② Scanner — new scan/vuln tool"]
        direction TB
        C1["scans/&lt;name&gt;.sh"] --> C2["conf.d/functions.conf<br/>(options array)"]
        C2 --> C3["collector (top-level sourcing loop)"]
        C3 --> C4["functions/domains_recon.sh or url_recon.sh<br/>(call site)"]
    end
    subgraph T3["③ Output consumer — new artifact exposure"]
        direction TB
        A1["functions/llm_prompt.sh / llm_json.sh<br/>(bundle inclusion)"] --> A2["support/web-report/app.py<br/>ARTIFACT_KINDS / RAW_FILES"]
        A2 --> A3["support/mcp/collector-mcp.py<br/>mirrored whitelist"]
    end
    subgraph T4["④ Config/secrets — new provider or key"]
        direction TB
        K1["conf.d/*.conf(.example)"] --> K2["functions/check_binaries.sh<br/>(new binary dependency)"]
    end

    S4 -. "feeds" .-> ORG["organizing_subdomains()<br/>(DNS resolution, shared)"]
    C4 -. "reads" .-> CONS["webapp_consolidated.txt<br/>(shared input contract)"]
    ORG -. "feeds" .-> DB[("db_usage() / SQLite")]
    A1 -. "reads" .-> DB
```

Four independent extension points, each with its own contract:

| # | You're adding... | Entry file | Must integrate with |
|---|---|---|---|
| ① | A subdomain/host discovery source | `sources/<name>.sh` | `domains_sources.sh` (sourcing), `files.sh::joining_subdomains()` (parsing into `domains_found.tmp`) |
| ② | A scanner (ports, vulns, misconfig) | `scans/<name>.sh` | `collector` (top-level sourcing loop), `domains_recon.sh`/`url_recon.sh` (call site) |
| ③ | A new artifact exposed downstream | — | `llm_prompt.sh`/`llm_json.sh` (LLM bundle), `app.py`/`collector-mcp.py` (dashboard/MCP whitelist) |
| ④ | A config section, API key, or notify provider | `conf.d/*.conf(.example)` | `check_binaries.sh` if it needs a new binary |

## 10. Data structures every integration touches

### 10.1 Shell-global variables available to every integration

Every file under `sources/`, `scans/`, and `functions/` is `source`d into the
**same shell**, not executed as a subprocess (see `collector`'s sourcing
loops). This means every integration inherits these globals without passing
them as arguments:

| Variable | Set by | Meaning |
|---|---|---|
| `domain` | `menu()` / the recon loop | Current target FQDN |
| `report_dir` | `check_structure.sh` | `<recon_dir>/report` — final, durable artifacts |
| `tmp_dir` | `check_structure.sh` | `<recon_dir>/tmp` — scratch files, cleaned on exit |
| `nuclei_dir`, `webapp_enum_dir`, ... | `check_structure.sh` | Per-tool subdirectories under `report_dir`/`scan`,`webapp` |
| `log_execution_file` | `operation.conf` | Append-only run log — every integration's own verbose/debug output goes here, **not** stdout |
| `curl_options`, `curl_options_fast`, `curl_options_slow` | `functions.conf` | Pre-built curl flag arrays (timeouts + redirect policy) — reuse, don't hand-roll a new timeout |
| `notify_options`, `notify_recon_channel` | `functions.conf` | Pre-built `notify` CLI flags — see [§14](#14-adding-a-config-section-or-secret) |
| `IPv4_regex`, `IPv6_regex` | `functions.conf` | Shared regexes for validating/extracting IPs — never hand-roll a new one |
| `yellow`, `red`, `green`, `reset` | `operation.conf` | ANSI color codes for the standard log line format (see §10.2) |

### 10.2 The standard log line

Every integration prints progress using the exact same format, so the live
log/terminal output reads as one voice regardless of which script is
running:

```bash
echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing <tool>... "
```

Anything beyond that one line (raw tool output, the actual command being
run) is appended to `${log_execution_file}`, never printed directly — a
source/scanner that chatters on stdout pollutes the "finished!"/diff
summary the operator actually watches for.

### 10.3 Intermediate file contract (`sources/*.sh` → `tmp_dir`)

A source's **only** job is to land raw output in `${tmp_dir}` under a name
`joining_subdomains()` (`functions/files.sh`) knows how to parse. There is no
plugin registry or dynamic discovery — the parser is a fixed `if [ -s
"${tmp_dir}/<name>_output.<ext>" ]` chain, one block per source, so a new
source is invisible to the pipeline until a matching block is added there
too (see [§11](#11-integrating-an-osint-source-sourcessh)).

```
tmp_dir/
├── crtsh_output.json          ← sources/crt.sh writes this
├── shodan_output.tmp          ← sources/shodan.sh writes this
├── virustotal_output.json     ← sources/virustotal.sh writes this
├── domains_found.tmp          ← joining_subdomains() accumulates every source's
│                                 parsed hostnames here (plain text, one per line)
└── ...
```

No source writes to `domains_found.tmp` directly — only
`joining_subdomains()` does, after parsing each source's raw file. This
indirection is what lets every source use whatever raw format its upstream
API returns (JSON, HTML, CSV, plain text) without the rest of the pipeline
caring.

**A `sources/*.sh` file's functions don't outlive the subshell they run in.**
`subdomains_recon()` (`functions/domains_sources.sh`) launches every file in
`source_files` as `( source "${collector_path}/sources/${src}" ) &` — one
background subshell per source. Any function that subshell defines is gone
the instant it exits; only the side effects it wrote to disk (`${tmp_dir}/...`)
survive. This is a real contract, not a theoretical one: `sources/github.sh`
used to define `github_repos_scan_and_wordlist`/`github_secrets_scan`/
`github_wordlist_build` right alongside `github-src` (its real, one-shot
parallel worker), and that worked fine back when `subdomains_recon()` ran its
sources serially in the main shell. Once sources were parallelized into the
subshell pattern above, every later call to `github_secrets_scan` (from
`functions/domains_recon.sh`, right after `subdomains_recon()` returns) broke
with "command not found" — confirmed on a real run. The fix was moving those
three functions into `functions/github_recon.sh`, a `functions/` file sourced
once, up front, into the main shell (`collector`'s own bootstrap sequence,
§4 step "source functions/*.sh, scans/*.sh") — so
they're still defined whenever something calls them later. `sources/github.sh`
itself now only defines `github-src`, same shape as every other file in
`sources/`. **Rule of thumb**: if a function needs to be callable after
`subdomains_recon()` returns, it belongs in `functions/`, never in
`sources/`, no matter how closely related it is to that source's own data.
The monitoring modules (`-dh`/`-fs`: `functions/dns_history.sh`,
`functions/fdns_snapshot.sh`) follow the same rule — they live in
`functions/`, not `sources/`, because they are orchestrated stages
(standalone or inside the recon), not sources that drop a file into
`tmp_dir`.

### 10.4 The subdomain pipeline's shared files

```mermaid
flowchart LR
    RAW["tmp/&lt;source&gt;_output.*<br/>(per-source raw format)"] -->|"joining_subdomains()<br/>parses + normalizes"| FOUND["tmp/domains_found.tmp<br/>(plain hostnames, one per line)"]
    FOUND -->|merge + sort -u| FOUND2["report/domains_found.txt"]
    FOUND2 -->|"organizing_subdomains()<br/>massdns + dig + host"| RES["tmp/resolution_*.tmp"]
    RES -->|classify| ALIVE["report/domains_alive.txt"]
    RES -->|classify| EXT4["report/domains_external_ipv4.txt"]
    RES -->|classify| ALIAS["report/domains_aliases.txt"]
    RES -->|classify| THIRD["report/domains_thirdpart.txt"]
    ALIVE -->|"webapp_alive() HTTP(S) probe"| CONS["report/webapp_consolidated.txt"]
```

Any new source only has to land hostnames in `domains_found.tmp` (via a
`joining_subdomains()` block) — resolution, aliveness classification, and
webapp probing all happen generically downstream, with zero awareness of
which source contributed which hostname.

### 10.5 The results database row (one integration-visible contract)

`db_usage()` (`functions/db_usage.sh`) ingests exactly one CSV row per run —
`<domain>_history.csv`, written by `record_history()` (`functions/diff.sh`) —
into SQLite, column-for-column against the schema in
`support/runtime/schema/collector-results.sql`:

```sql
CREATE TABLE recon_runs (
    domain, run_id, run_date, started_at, finished_at, mode,
    subdomains, subdomains_alive, subdomains_added,
    ips, ips_added,
    webapp_consolidated, webapp_consolidated_added,
    vhosts_strong, vhosts_added,
    emails, emails_added,
    js_secrets, js_params,
    findings_info, findings_low, findings_medium, findings_high, findings_critical,
    report_dir, llm_prompt_path, status,
    vhosts_weak, vhost_probe_hits,
    ingested_at,
    PRIMARY KEY (domain, run_id)
);
```

The monitoring modules (`-dh`/`-fs`) do **not** go through that CSV: each one
writes its own tables in its own transaction (`db_exec` with `.bail on`/
`BEGIN IMMEDIATE`), reapplying the schema through `db_ensure()` at the start
of the run (tables land on their own in older databases). `monitor_runs` is
kept apart from `recon_runs` so it never becomes the dashboard's
`latest_run`, and active/gone is not a column — it is derived at query time
by comparing the module's latest `run_id` with
`first_seen_run_id`/`last_seen_run_id`:

```sql
CREATE TABLE monitor_runs (
    domain, run_id, module, run_date, started_at, finished_at, status, counters,
    PRIMARY KEY (domain, run_id),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
CREATE TABLE dns_history_hosts (
    domain, fqdn, first_seen_run_id, last_seen_run_id, first_seen_at, last_seen_at, source,
    PRIMARY KEY (domain, fqdn),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
CREATE TABLE dns_history_records (
    domain, fqdn, rrtype, value, first_seen_run_id, last_seen_run_id, first_seen_at, last_seen_at,
    PRIMARY KEY (domain, fqdn, rrtype, value),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
CREATE TABLE fdns_snapshots (
    domain, snapshot_run_id, fqdn, rrtype, value, wildcard,
    PRIMARY KEY (snapshot_run_id, fqdn, rrtype, value),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
```

`db_delete_domains()` deletes these four tables explicitly (in addition to
the `targets` cascade).

**If your integration adds a new countable metric** (e.g. a new finding
severity, a new artifact count), it has to land in three places that must
stay in lockstep — `db_usage()` even checks the CSV header against a literal
string and refuses to ingest on any mismatch:

1. The CSV header string in `record_history()` (`functions/diff.sh`)
2. The `expected` header string **and** the `recon_runs_stage` table
   definition in `db_usage()` (`functions/db_usage.sh`)
3. A `CREATE TABLE`/`ALTER TABLE ADD COLUMN` entry in
   `support/runtime/schema/collector-results.sql` **and** `db_usage()`'s
   own migration loop (`for new_col in ...`) so existing databases pick up
   the column without a manual migration.

### 10.6 The artifact whitelist contract (dashboard + MCP)

Both consumers gate every file they can serve through an explicit map — never
a generic file browser — and **duplicate it on purpose**
(`support/mcp/MCP.md`'s own rationale: the MCP server must work standalone,
with no Flask app/request context):

```python
# support/web-report/app.py            ARTIFACT_KINDS["<slug>"]
# support/mcp/collector-mcp.py          ARTIFACT_KINDS["<slug>"]  (mirror, kept in sync by hand)
{
    "<slug>": {
        "file": "<relative/path/under/report_dir>",
        "label": "<human label>",
        "hint": "host" | "url" | "ip" | "raw" | "comment",
    }
}
```

A new artifact file your integration writes is invisible to both consumers
until an entry is added to **both** copies of this map — see
[§13](#13-exposing-a-new-artifact-in-the-dashboardmcp).
The monitoring module artifacts (`dns_history_YYYYMMDD.txt`,
`dns_history_changes.txt`, `fdns_snapshot*.tsv`, `fdns_snapshot_diff.txt`)
follow the same mechanics in a separate whitelist — `MONITOR_ARTIFACT_KINDS`,
mirrored in `app.py` and `collector-mcp.py` — served at
`/targets/<domain>/monitor/<run_id>/<kind>`, with `run_id` validated by regex
(`^(history|fdns)_\d{8}$`) and `kind` required to belong to that run's
module.

## 11. Integrating an OSINT source (`sources/*.sh`)

### 11.1 File skeleton

```bash
#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * <name>-src                                            #
#                                                           #
#############################################################

<name>-src(){
    # keyless sources run unconditionally; keyed sources gate on their
    # own apis-recon.conf variable being non-empty, e.g.:
    if [[ -n "${<name>_api_key}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing <name>... "
        unset user_agent
        user_agent="$(get_user_agent)"
        echo -e "\ncurl ${curl_options[@]} ..." >> "${log_execution_file}"
        curl "${curl_options[@]}" -H "User-agent: ${user_agent}" \
            -H "X-Apikey: ${<name>_api_key}" \
            "https://api.<name>.example/v1/subdomains/${domain}" \
            > "${tmp_dir}/<name>_output.json" 2>> "${log_execution_file}"
        sleep 1
    fi
}

<name>-src
```

The trailing bare call (`<name>-src`, no arguments) at the bottom of the file
is load-bearing: `source "${collector_path}/sources/<name>.sh"` both defines
the function and immediately executes it in the same statement — there is no
separate "call every sourced function" step anywhere else.

### 11.2 Registration checklist

1. **Write `sources/<name>.sh`** following the skeleton above. Reuse
   `curl_options`/`curl_options_fast`/`curl_options_slow` from
   `conf.d/functions.conf` — don't invent a new timeout pair.
2. **If it needs an API key**, add `<name>_api_key=""` (and any companion
   `<name>_api_url` if the endpoint isn't hardcoded) to **both**
   `conf.d/apis-recon.conf.example` and your own real, gitignored
   `conf.d/apis-recon.conf`.
3. **Register it in `functions/domains_sources.sh`**: add `<name>.sh` to the
   `source_files` array inside `subdomains_recon()`. This is the only place
   that decides which `sources/*.sh` files get sourced at all — omitting it
   here means the file exists on disk but never runs.
4. **Add a parser block to `functions/files.sh::joining_subdomains()`**: an
   `if [ -s "${tmp_dir}/<name>_output.<ext>" ]; then ... >> "${tmp_dir}/domains_found.tmp"; fi`
   block that turns your raw output into plain hostnames, one per line.
   This is the step that makes your source's output visible to DNS
   resolution, webapp discovery, and every stage after it — skipping it
   means the API call ran, wrote a file, and nothing downstream ever sees it.
5. **Respect scope**: filter to the current domain inside your parser block
   (`grep -Ei "(\.${domain}$|^${domain}$)"` is the house pattern) unless the
   source is already scoped server-side (most keyed APIs take `domain` as a
   query param and only return matches).

### 11.3 Sequence — a new OSINT source, one run

```mermaid
sequenceDiagram
    autonumber
    participant Orc as domains_sources.sh<br/>subdomains_recon()
    participant Src as sources/&lt;name&gt;.sh
    participant Ext as api.&lt;name&gt;.example
    participant Tmp as tmp/&lt;name&gt;_output.json
    participant Join as files.sh<br/>joining_subdomains()
    participant Found as report/domains_found.txt

    Orc->>Src: source sources/&lt;name&gt;.sh (array membership required)
    activate Src
    Src->>Src: check &lt;name&gt;_api_key is non-empty (apis-recon.conf)
    Src->>Ext: curl with curl_options[] + X-Apikey header
    Ext-->>Src: JSON/HTML/CSV response
    Src->>Tmp: write raw response verbatim
    deactivate Src
    Note over Orc,Join: later, same run — joining_subdomains() runs once,<br/>after ALL sources have finished
    Orc->>Join: joining_subdomains()
    Join->>Tmp: [ -s tmp/&lt;name&gt;_output.json ] ?
    Join->>Join: jq/grep/sed parse → plain hostnames
    Join->>Found: append matching hostnames, sort -u
    Note over Found: downstream: organizing_subdomains() resolves every<br/>line here — generic, source-unaware from this point on
```

## 12. Integrating a scanner (`scans/*.sh`)

### 12.1 File skeleton

```bash
#!/bin/bash
#############################################################
# <Tool> — <what it scans for>                               #
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * <name>_scan                                           #
#                                                           #
# Input : <what file(s) it reads, e.g. webapp_consolidated.txt>
# Output: <what file(s) it writes, under scan/<name>/ or report/>
#############################################################

<name>_scan(){
    local target="$1"
    local urls_file="$2"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing <name> scan... "
    if [ "$#" != 2 ] || [ ! -s "${urls_file}" ]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Please, specify a valid urls_file."
        echo -e "Please, specify a valid urls_file." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        message "${target}" failed
        exit 1
    fi
    # ... run the tool, write to "${<name>_dir}/<name>_scan.result" or
    # "${report_dir}/..." — whichever this scanner's own output
    # directory convention is (see check_structure.sh for what's
    # already defined, e.g. ${nuclei_dir}).
}
```

Unlike a source, a scanner is a **function with explicit parameters**
(`target`, `urls_file`), called directly from `domains_recon.sh`/
`url_recon.sh` at a specific point in the pipeline — not auto-executed on
source like `sources/*.sh`. This matters: a scanner can be invoked multiple
times in the same run against different URL files (see `url_recon.sh`'s loop
over `url_test.txt`/`robots_urls.txt`/`sitemap_urls.txt`), where a source
runs exactly once per recon.

### 12.2 Registration checklist

1. **Write `scans/<name>.sh`** following the skeleton above. If it reads a
   URL list, accept that list as `$2` (`urls_file`) — every existing caller
   passes it positionally, so a scanner that hardcodes `webapp_consolidated.txt`
   instead can't be reused against `robots_urls.txt`/`sitemap_urls.txt` the
   way `nuclei_scan`/`aquatone_screenshot`/`crawler_js` all are.
2. **Add `<name>.sh` to the scanner-sourcing loop in `collector`** (the
   `for scan in acunetix.sh nmap.sh nuclei.sh shodan.sh js_scans.sh takeover.sh; do`
   block, near the top-level script). This is the only place `scans/*.sh`
   files get sourced — like sources, omission here means the file exists
   but is never loaded.
3. **Call `<name>_scan` from `functions/domains_recon.sh` and/or
   `functions/url_recon.sh`** at the point in the pipeline that matches what
   it needs as input (port/IP scanners go in the infra phase; URL-based
   scanners go wherever `webapp_consolidated.txt` is already built). Gate the
   call behind a menu flag if it's optional/slow — follow the
   `webapp_scan_check`/`recon_check` pattern already used for
   `nuclei_scan`.
4. **If it introduces a new CLI flag**, wire it in `functions/menu.sh`
   (`check_argument()`'s options array **and** the `case` block that sets
   the corresponding `*_check="yes"` variable) — see `-ws|--webapp-scan` →
   `webapp_scan_check` for the existing pattern.
5. **If it needs a new binary**, add it to the `for binary in ...` list in
   `functions/check_binaries.sh` so a missing dependency fails fast with a
   clear message instead of a scanner silently no-op'ing.
6. **Tool parameters (timeouts, threads, CLI option arrays) go in
   `conf.d/functions.conf`**, never hardcoded in the scanner script — follow
   the alphabetized-by-section convention already there, with any array
   variable built from scalars placed last in its section.

### 12.3 Sequence — a new scanner, one run

```mermaid
sequenceDiagram
    autonumber
    participant Ctr as collector (top-level sourcing)
    participant Orc as domains_recon.sh
    participant Scn as scans/&lt;name&gt;.sh
    participant Cfg as conf.d/functions.conf
    participant Bin as &lt;name&gt; binary
    participant FS as report/scan/&lt;name&gt;/

    Ctr->>Scn: source scans/&lt;name&gt;.sh (sourcing-loop membership required)
    Note over Orc: later, same run — after webapp_consolidated.txt exists
    Orc->>Orc: [[ "${&lt;name&gt;_check}" == "yes" ]] && -s webapp_consolidated.txt
    Orc->>Scn: &lt;name&gt;_scan("${domain}", "${report_dir}/webapp_consolidated.txt")
    activate Scn
    Scn->>Cfg: read &lt;name&gt;_options[] (threads/timeouts/CLI flags)
    Scn->>Bin: invoke per-URL or per-target, throttled to &lt;name&gt;_total_processes
    Bin-->>Scn: findings / scan output
    Scn->>FS: write &lt;name&gt;_scan.result
    deactivate Scn
    Note over Orc: downstream: diff_artifacts() will diff this file<br/>against the previous run IF it's added to diff.sh's artifact list
```

## 13. Exposing a new artifact in the dashboard/MCP

A file your source or scanner writes under `report_dir` is **not**
automatically visible anywhere except on disk. Four independent exposure
paths exist, and a given artifact can be wired into any subset of them:

| Exposure path | What it does | Where to add it |
|---|---|---|
| LLM bundle (text) | Concatenates the file verbatim into `llm-prompt.txt` | `functions/llm_prompt.sh::build_llm_prompt()` — add an `llm_emit_artifact` call |
| LLM bundle (JSON) | Automatic — walks `report_dir` recursively | `functions/llm_json.sh::build_llm_json()` — usually nothing to do; add a `case` skip only if the file should be excluded |
| Dashboard / MCP (own artifact page) | Serves the file through a whitelisted route/tool | `ARTIFACT_KINDS` (or `RAW_FILES` for an unstructured dump) in **both** `support/web-report/app.py` and `support/mcp/collector-mcp.py` |
| Dashboard / MCP (merge into findings) | Shows up alongside nuclei findings in the existing Findings view/tool, instead of its own page — only worth it when your artifact is itself a list of findings with a severity concept | A `parse_<name>()` function mapping your file's own confidence/severity vocabulary onto `parse_nuclei()`'s dict shape (`template`/`proto`/`severity`/`url`/`extras`/`raw`), merged into `findings_all` inside `findings()`/`get_findings()` — again in **both** `app.py` and `collector-mcp.py`. `scans/takeover.sh`'s `domains_takeover.txt` is the one artifact wired this way today: `parse_takeover()` maps its STRONG/MEDIUM/WEAK confidence to high/medium/info, with zero template changes needed since both templates already render a generic list of these dicts |
| Diff vs. previous run | Produces a `*_diff.txt` + notifies on new lines | `functions/diff.sh::diff_artifacts()` — add a `diff_file` call |

### 13.1 Sequence — wiring a new artifact into both consumers

```mermaid
sequenceDiagram
    autonumber
    participant Dev as You (integration author)
    participant App as support/web-report/app.py
    participant MCPpy as support/mcp/collector-mcp.py
    participant User as Analyst (browser)
    participant Agent as MCP client

    Dev->>App: add ARTIFACT_KINDS["<slug>"] = {file, label, hint}
    Dev->>MCPpy: mirror the SAME entry (MCP.md: "manual step, flagged<br/>here so it isn't missed")
    Note over App,MCPpy: no shared import — each file keeps its own copy,<br/>by design (MCP server must run with no Flask context)

    User->>App: GET /targets/&lt;domain&gt;/&lt;run&gt;/artifact/&lt;slug&gt;
    App->>App: ARTIFACT_KINDS.get(slug) — 404 if missing
    App-->>User: rendered artifact (table/list per "hint")

    Agent->>MCPpy: get_artifact(domain, run_id, kind="<slug>")
    MCPpy->>MCPpy: ARTIFACT_KINDS.get(kind) — same whitelist, same 404 behavior
    MCPpy-->>Agent: JSON {kind, label, items}
```

### 13.2 What NOT to do

- **Don't** add a generic "serve any file under report_dir" route — the
  whitelist is deliberate (`app.py`'s own comment: "adding a new file type
  to the dashboard is an explicit decision rather than a generic file
  browser").
- **Don't** add the entry to only one of `app.py`/`collector-mcp.py` and
  assume the other will pick it up — there is no shared import between them
  on purpose, so the duplication is permanent, not a TODO.
- **Don't** forget the nuclei-format exception: if your scanner's output
  needs special parsing (like nuclei's `[template] [proto] [severity] url`
  line format), that parser is *also* duplicated between `app.py` and
  `collector-mcp.py` — mirror both the whitelist entry and the parser.

## 14. Adding a config section or secret

### 14.1 Config file responsibilities

| File | Carries | Gitignored? |
|---|---|---|
| `conf.d/operation.conf` | Runtime plumbing: colors, paths, DB location, web-report/MCP ports, Cloudflare tunnel toggle | No |
| `conf.d/functions.conf` | Per-tool parameters: timeouts, thread counts, curl profiles, CLI option arrays | No |
| `conf.d/apis-recon.conf` (+ `.example`) | Subdomain-discovery API keys | Yes (real file); `.example` ships with blank keys |
| `conf.d/apis-emails.conf` (+ `.example`) | Email-recon API keys | Yes (real file); `.example` ships with blank keys |

`collector`'s own bootstrap (top of the script) sources `operation.conf` and
`functions.conf` as **hard requirements** — missing either aborts
immediately — then falls back from `apis-*.conf` to `apis-*.conf.example`
with blank keys if the real file is absent, so recon still runs without any
OSINT API configured, just without that source's enrichment.

**Rule**: a new API key for a subdomain source goes in `apis-recon.conf`; a
new API key for email OSINT goes in `apis-emails.conf`; everything else
(timeouts, thread counts, a new scanner's CLI option array) goes in
`functions.conf`. Never put a secret in `functions.conf` or `operation.conf`
— only the two `apis-*.conf` files are gitignored.

### 14.2 Adding a notify provider

`notify_options` (built in `functions.conf` from `notify_config` +
`notify_recon_channel`) wraps
[`projectdiscovery/notify`](https://github.com/projectdiscovery/notify),
which is provider-agnostic — a new provider (Discord/Slack/Telegram/Teams/
Signal are already templated under `support/templates/alerts-notify/`) needs
only its own YAML filled in and pointed at by `notify_config`; no shell code
changes. Every integration that needs to alert the operator does so the same
way every existing one does:

```bash
echo "<message>" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
```

### 14.3 Sequence — config resolution at boot

```mermaid
sequenceDiagram
    autonumber
    participant Ctr as collector (entrypoint)
    participant Op as conf.d/operation.conf
    participant Fn as conf.d/functions.conf
    participant Ar as conf.d/apis-recon.conf
    participant ArEx as conf.d/apis-recon.conf.example
    participant Ae as conf.d/apis-emails.conf

    Ctr->>Op: source (hard requirement — exit 1 if missing)
    Note over Op: defines ${red}/${yellow}/${reset} used by every<br/>error message below, including for the other 3 files
    Ctr->>Fn: source (hard requirement — exit 1 if missing)
    Ctr->>Ar: [ -s apis-recon.conf ] ?
    alt file present
        Ctr->>Ar: source real keys
    else file absent
        Ctr->>ArEx: source blank-key template instead
        Ctr->>Ctr: warn — recon continues, minus that source's enrichment
    end
    Ctr->>Ae: same present/fallback logic as apis-recon.conf
```

## 15. Full combined flow — a new tool from source to dashboard

Putting §11–§13 together: a brand-new OSINT source (`sources/newsrc.sh`,
keyed, feeding subdomains) **and** a brand-new scanner
(`scans/newscan.sh`, consuming `webapp_consolidated.txt`, producing
findings) integrated end to end, from registration through a live run to
both the dashboard and an MCP client seeing the results.

```mermaid
sequenceDiagram
    autonumber
    participant Dev as Integration author
    participant Reg as Registration files<br/>(domains_sources.sh, files.sh,<br/>collector, domains_recon.sh,<br/>menu.sh, app.py, collector-mcp.py)
    participant Ctr as collector (container)
    participant Orc as functions/*.sh orchestrator
    participant NewSrc as sources/newsrc.sh
    participant NewScan as scans/newscan.sh
    participant Ext as External APIs
    participant FS as outputs/&lt;domain&gt;/
    participant DB as SQLite
    participant Dash as web-report
    participant MCP as collector-mcp.py
    participant User as Analyst
    participant Agent as MCP client

    rect rgba(154,107,0,0.10)
    Note over Dev,Reg: Registration (one-time, before any run)
    Dev->>Reg: sources/newsrc.sh + apis-recon.conf.example entry
    Dev->>Reg: domains_sources.sh: add newsrc.sh to source_files[]
    Dev->>Reg: files.sh::joining_subdomains(): add parser block → domains_found.tmp
    Dev->>Reg: scans/newscan.sh + functions.conf option array
    Dev->>Reg: collector: add newscan.sh to scanner sourcing loop
    Dev->>Reg: domains_recon.sh: call newscan_scan() after webapp_consolidated.txt exists
    Dev->>Reg: menu.sh: optional --new-scan flag → new_scan_check
    Dev->>Reg: app.py + collector-mcp.py: ARTIFACT_KINDS["new_findings"] (mirrored)
    end

    rect rgba(100,120,200,0.12)
    Note over Ctr,FS: Run — subdomain discovery picks up the new source automatically
    Ctr->>Orc: domains_recon() → subdomains_recon()
    Orc->>NewSrc: source + execute (array membership from registration)
    NewSrc->>Ext: curl with newsrc_api_key
    Ext-->>NewSrc: raw response
    NewSrc->>FS: tmp/newsrc_output.json
    Orc->>Orc: joining_subdomains() parses it → domains_found.tmp → domains_found.txt
    Orc->>Orc: organizing_subdomains(): resolves it like every other hostname
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,FS: Run — webapp discovery builds the shared input the new scanner needs
    Orc->>FS: build_consolidated_urls() → webapp_consolidated.txt
    Orc->>NewScan: [[ "${new_scan_check}" == "yes" ]] → newscan_scan(domain, webapp_consolidated.txt)
    NewScan->>FS: report/scan/newscan/newscan_scan.result
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,DB: Run — persistence picks up the new artifact wherever it was wired
    Orc->>FS: diff_artifacts() — if newscan_scan.result was added to diff.sh's list
    Orc->>FS: build_llm_prompt()/build_llm_json() — JSON bundle includes it automatically
    Orc->>DB: db_usage() — only if a new countable metric was added to the CSV/schema/stage table
    end

    rect rgba(14,116,144,0.10)
    Note over Dash,Agent: Post-run — both consumers serve it through the registered whitelist entry
    Orc->>Dash: start_web_report()
    Orc->>MCP: start_mcp_server()
    User->>Dash: GET .../artifact/new_findings
    Dash-->>User: rendered findings (ARTIFACT_KINDS lookup)
    Agent->>MCP: get_artifact(domain, run_id, "new_findings")
    MCP-->>Agent: JSON findings (mirrored ARTIFACT_KINDS lookup)
    end
```

This is the complete loop: nothing in this diagram is implicit or
auto-discovered — every arrow corresponds to one of the registration steps
in §11–§14, and skipping any single one of them (the array membership, the
parser block, the whitelist mirror) leaves that piece of the chain visibly
broken (the API call runs but nothing downstream sees it; the scanner runs
but no dashboard route serves its output) rather than failing loudly.
