## collector

collector is a Bash script that automates reconnaissance and information gathering during penetration tests and bug bounty hunting. It runs **exclusively inside a Docker container**.

This README covers day-to-day usage. Everything else — the full usage manual, the architecture/integration guide with sequence diagrams, and internal roadmap/notes — lives under [`docs/`](docs/):

| Doc | What it covers |
|---|---|
| [`docs/index.html`](docs/index.html) | Navigable index of everything below (PT-BR/EN-US toggle), with suggested reading order |
| [`docs/collector_how_works_en-us.md`](docs/collector_how_works_en-us.md) / [`pt-br`](docs/collector_how_works_pt-br.md) | Full usage manual: repo tree, execution flow, every variable |
| [`docs/collector_how_works_en-us.html`](docs/collector_how_works_en-us.html) / [`pt-br`](docs/collector_how_works_pt-br.html) | Browser version of the manual above, nice to view in a plain browser |
| [`docs/SEQUENCE-DIAGRAM-en-us.md`](docs/SEQUENCE-DIAGRAM-en-us.md) / [`pt-br`](docs/SEQUENCE-DIAGRAM-pt-br.md) | Architecture, sequence diagrams, and a guide for integrating new tools |
| [`docs/sequence-diagram-en-us.html`](docs/sequence-diagram-en-us.html) / [`pt-br`](docs/sequence-diagram-pt-br.html) | Browser version of the guide above, with inline diagrams |
| [`docs/TODO.md`](docs/TODO.md) | Roadmap and improvement backlog, with implementation notes per item |
| [`docs/CONTRIBUTING-en-us.md`](docs/CONTRIBUTING-en-us.md) / [`pt-br`](docs/CONTRIBUTING-pt-br.md) | Collaboration playbook: the extension-point contract as review checklist, done-criteria, and session handoff practices |
| [`docs/CONTRIBUTING-en-us.html`](docs/CONTRIBUTING-en-us.html) / [`pt-br`](docs/CONTRIBUTING-pt-br.html) | Browser version of the playbook above, nice to view in a plain browser |
| [`docs/securitytrails-rapid7-en-us.md`](docs/securitytrails-rapid7-en-us.md) / [`pt-br`](docs/securitytrails-rapid7-pt-br.md) | SecurityTrails, Rapid7 FDNS and collector compared: what each one is, storage cost to build an equivalent, and which one to use for pentesting |
| [`docs/dns-monitoring-modules-en-us.md`](docs/dns-monitoring-modules-en-us.md) / [`pt-br`](docs/dns-monitoring-modules-pt-br.md) | Implementation plan for the two per-domain cron modules: `-dh` DNS history and `-fs` FQDN snapshot |
| [`docs/domain-correlation-en-us.md`](docs/domain-correlation-en-us.md) / [`pt-br`](docs/domain-correlation-pt-br.md) | Horizontal domain correlation (hdc v2, `sources/hdc.sh`, runs on every recon): what the removed `hdc` did, why it broke, and the implemented scoring/adapters/dashboard across all TLDs |
| [`docs/hdc-recall-expansion-en-us.md`](docs/hdc-recall-expansion-en-us.md) / [`pt-br`](docs/hdc-recall-expansion-pt-br.md) | Implementation plan for hdc recall expansion: analytics/tag IDs, app stores, GitHub, ASN/inetnum/PTR, product/JS/Wayback crawl, dorks, paid providers and local datasets |

## Quick start

Build the image once (or use `collector-docker --image` for automated builds):

```bash
docker build --progress=plain -t collector:latest .
# or with collector-docker's image management subcommand (defaults to
# --progress=plain already, see BUILD_PROGRESS in the reference below)
./collector-docker --image build-only
```

Run a full recon + webapp discovery:

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection
```

Results are written to `/opt/collector/outputs/example.com/recon_YYYYMMDD/`.

## Execution methods

`collector-docker` is the only documented way to run collector — every example in this README uses it. It's a thin wrapper around `docker run` that injects the right volumes, resolves the dashboard port from `conf.d/operation.conf`, and manages the `--report-up`/`--shutdown` container lifecycle for you, so you never have to hand-assemble `-v` flags or remember which port mapping matches your config. For `-dl|--domain-list`, it goes further than just wrapping a single `docker run`: it orchestrates one container per target itself (see below), capped by `collector_domainlist_max_parallel`. **All scripts and configuration are mounted as read-only volumes from the host** (`collector`, `functions/`, `scans/`, `sources/`, `support/runtime/`, `support/templates/alerts-notify/`, `conf.d/`), meaning code changes are instantly available without rebuilding the Docker image. The image only needs rebuilding when binaries or system packages change (Dockerfile or `check_binaries.sh` modifications).

Running collector any other way (bare `docker run`, `docker compose`) is possible — `collector` is, underneath, just a container entrypoint — but isn't covered here: those paths need you to hand-manage volumes, the dashboard port, and container naming/lifecycle yourself, exactly the bookkeeping `collector-docker` exists to avoid. Running two of those by hand with mismatched settings is also the most common source of confusion reported with the dashboard, which is why this README no longer shows them as examples.

See [Docker Volume Strategy](support/docker/VOLUME_STRATEGY.md) for detailed documentation on how volumes are mounted and replicated from host to container.

The wrapper resolves its defaults with a hybrid strategy:

- Running from a repo checkout (i.e. `conf.d/` sits next to the script), defaults point at that checkout — `git clone` and run without any sudo or filesystem prep.
- Installed to `/usr/local/bin/` (no `conf.d/` next to the script), defaults fall back to `/opt/collector/`, the layout produced by `sudo install ...`.

Install it once and use it like a native command:

```bash
sudo install -m 0755 /opt/collector/collector-docker /usr/local/bin/collector-docker
sudo mkdir -p /opt/collector/{outputs,wordlists,support/database,support/web-report/run,support/mcp/run}
sudo cp -r /opt/collector/conf.d /opt/collector/conf.d
```

Override defaults via environment variables (`<root>` is the checkout directory or `/opt/collector`, per the rule above):

| Variable | Default |
|----------|---------|
| `COLLECTOR_IMAGE` | `collector:latest` |
| `COLLECTOR_PLATFORM` | overrides `collector_platform` from `conf.d/operation.conf` (default `auto` — follows the host's Docker architecture: `linux/arm64` on Apple Silicon/arm64 Linux, `linux/amd64` on x86_64) — passed to `docker build`/`docker run`; the Dockerfile selects Go/aquatone/cloudflared binaries by `TARGETARCH`, so the image builds and runs natively for the chosen platform |
| `DOCKERFILE` | `Dockerfile` — build context file used by `-i\|--image` subcommands |
| `BUILD_ARGS` | extra `docker build` arguments appended to `-i\|--image` builds |
| `BUILD_PROGRESS` | `plain` (verbose, every step shown; use `auto` for the interactive TTY UI) |
| `OUTPUTS_DIR` | `<root>/outputs` (mounted to `/opt/collector/outputs`) |
| `WORDLISTS_DIR` | `<root>/wordlists` (mounted to `/opt/collector/wordlists`) |
| `DATABASE_DIR` | `<root>/support/database` (mounted onto itself, `/opt/collector/support/database`) |
| `WEB_REPORT_RUN_DIR` | `<root>/support/web-report/run` (mounted onto itself, `/opt/collector/support/web-report/run`) |
| `MCP_RUN_DIR` | `<root>/support/mcp/run` (mounted onto itself, `/opt/collector/support/mcp/run`) |
| `CONF_D_DIR` | `<root>/conf.d` (mounted to `/opt/collector/conf.d`) |
| `ALERT_PROVIDER_TYPE` | `discord` (discord, slack, teams, telegram, signal) |
| `ALERT_PROVIDER_FILE` | `<root>/{type}-provider.yaml` (optional; if missing, uses template from image) |
| `WEB_REPORT_HOST_ADDRESS` | overrides `web_report_host_address` from `conf.d/operation.conf` for this invocation (see below) |
| `WEB_REPORT_HOST_PORT` | overrides `web_report_host_port` from `conf.d/operation.conf` for this invocation (see below) |
| `MCP_HOST_ADDRESS` | overrides `collector_mcp_host_address` from `conf.d/operation.conf` for this invocation — only takes effect with `-mu\|--mcp-up` |
| `MCP_HOST_PORT` | overrides `collector_mcp_host_port` from `conf.d/operation.conf` for this invocation — only takes effect with `-mu\|--mcp-up` |
| `COLLECTOR_CONTAINER_NAME` | `collector-reconnaissance` (shared by `--report-up` and `--mcp-up` alike) |
| `TZ` | overrides `collector_container_tz` from `conf.d/operation.conf` for this invocation — propagated as `-e TZ=...` into every container `collector-docker` launches (`-d`, `-dl`, the persistent dashboard/MCP container) |

Full timezone precedence: (1) the `TZ` environment variable at invocation time; (2) `collector_container_tz` in `conf.d/operation.conf` (pins every container's clock to that zone regardless of the host's own — see the current value set there); (3) auto-detected from the host's own `/etc/localtime` symlink target (works on both Linux and macOS); (4) if all three are empty, the container's own default (UTC).

**Every setting that changes how the dashboard is exposed lives in `conf.d/operation.conf`** — `collector-docker` reads it rather than hardcoding its own values; `127.0.0.1`/`8000` only kick in as a last-resort fallback if that file is missing or unreadable (a much rarer case than the normal operating default below — see the precedence note below the list):

- `web_report_container_port` (default `8000`) — the port gunicorn binds to *inside* the container. `collector-docker` reads this same file to build the `-p` mapping it publishes, so changing `web_report_container_port` alone is enough: the container-internal port and the published port always agree.
- `web_report_host_address` (default `0.0.0.0`) — the address `collector-docker` publishes the dashboard on, i.e. the host-side half of `-p`, and what the "dashboard is up" message prints. **This is the one setting that controls whether another machine can reach the dashboard.** It **defaults to `0.0.0.0`, published on every interface** — set it to `127.0.0.1` to restrict it to the machine running collector instead:

  ```bash
  # conf.d/operation.conf
  web_report_host_address="127.0.0.1"
  ```

  The printed dashboard URL always uses this same value, so it stays accurate automatically — no second variable to keep in sync. Note that `web_report_container_address` in the same file is a different, container-internal setting (gunicorn's own bind address inside the container's network namespace) and does not need to change for this.
- `web_report_host_port` (default `8001`) — the port published on the host side of `-p`; falls back to `web_report_container_port` if left unset, so changing just one keeps both in sync. Set it only if the externally-published port needs to differ from the container's internal `web_report_container_port`.

`WEB_REPORT_HOST_ADDRESS`/`WEB_REPORT_HOST_PORT` environment variables exist only to override the above for a single `collector-docker` invocation without editing the config file — they always win over `conf.d/operation.conf` when set, but `conf.d/operation.conf` is where the real default lives.

Full precedence, address and port alike: (1) the environment variable, if set; (2) the matching `conf.d/operation.conf` variable; (3) if `conf.d/operation.conf` can't be found or read, `collector-docker` falls back to a hardcoded `127.0.0.1`/`8000` so it still has something to publish. `docker-compose.yaml` has the same last-resort fallback baked into its `ports:` line (`${WEB_REPORT_HOST_ADDRESS:-127.0.0.1}:${WEB_REPORT_CONTAINER_PORT:-8000}`), since Compose's YAML can't execute shell logic to read `conf.d/operation.conf` itself — see the comment above that line for why both sides have to be kept in sync by hand via `.env`.

Neither is published unless `--report-up` is passed — the dashboard itself never starts without it (see [Dashboard control](#dashboard-control) below), so a plain recon run doesn't publish or need the port at all. When `--report-up` is passed and the published port is already bound (by an ongoing `--report-up` session, or any other listener), the wrapper fails fast with a clear message — naming `web_report_container_port`, not a hardcoded `8000` — instead of silently booting a persistent, unreachable container.

> **Running several targets at once?** `--report-up` names a single fixed container (`COLLECTOR_CONTAINER_NAME`, default `collector-reconnaissance`) and publishes a single fixed port — it isn't meant to run more than once at a time. Recon itself has no such limit: `collector-docker -d <target> --recon` (without `--report-up`) is safe to run in parallel for as many different domains as you want (the per-target lock, anonymous container, and WAL-mode results DB all make that safe — see [Common usage patterns](#common-usage-patterns)). Bring up one shared dashboard afterward (`collector-docker --report-up`, no target) to see all of them.

## Keeping collector up to date

`collector-docker --image <subcommand>` automates pulling changes and rebuilding the Docker image **only when necessary**. `update`/`build-only`/`pull`/`create` must run from inside the repo checkout (they need `.git` and the `Dockerfile` as build context); `rm`/`remove` only need Docker:

```bash
./collector-docker --image update              # git pull + conditional rebuild
./collector-docker --image pull                # git pull without building
./collector-docker --image build-only          # rebuild without pulling
./collector-docker --image update --force-build # rebuild even if no structural changes
./collector-docker --image create              # full clean rebuild: --no-cache --pull, ignores git
./collector-docker --image rm                  # remove the local image (docker rmi)
./collector-docker --image rm --force          # force removal even if a stopped container references it
```

The `update`/`pull` subcommands inspect changed files and only trigger an image rebuild when **structural files** change (Dockerfiles, `functions/check_binaries.sh`). Script-only changes are served instantly via volume mounts in `collector-docker`, so no rebuild is needed. `create` always rebuilds from scratch, ignoring both git and Docker's build cache — use it if you suspect a stale/corrupt image. `rm` (alias `remove`) just deletes the local image; run `--image create` or `--image build-only` afterwards to get it back.

Optional: install the `post-merge` git hook to auto-rebuild after every `git pull`:

```bash
git config core.hooksPath support/templates/githooks
# Now git pull automatically triggers rebuild when structural files change
```

The hook calls `collector-docker --image build-only` internally.

## Command reference

### Target selection (required — pick one)

| Flag | Description |
|------|-------------|
| `-d \| --domain <domain>` | Single target domain. |
| `-dl \| --domain-list <file>` | File with one domain per line (`#` for comments). |
| `-u \| --url <url>` | Single URL — skips infra/subdomain recon, runs webapp enum only. |
| `-dr \| --dry-run` | Run all pre-flight validations (config, locks, structure) and print a summary without executing any recon. Useful to confirm setup before a long run. |

### Recon

| Flag | Description |
|------|-------------|
| `-r \| --recon` | Passive + active subdomain discovery, DNS, infra enrichment (AS/IPs/netblocks), nmap, Shodan. Entry point for any new target. |

### Webapp discovery and vhost validation (requires `--recon` or existing `domains_alive.txt`)

| Flag | Description |
|------|-------------|
| `-wd \| --webapp-discovery` | Probes live hosts for active HTTP(S) services and builds `webapp_consolidated.txt`. Vhost discovery is **not** included unless `-vc` and/or `-vp` is also passed. |
| `-vc \| --vhost-check` | Runs `vhost_check` (curl+httpx dual-tool, STRONG/WEAK confidence) against candidates with prior evidence (`domains_without_resolution.txt`) to discover virtual hosts. STRONG hits get injected into `/etc/hosts` and scanned downstream. Requires `-wd`. Independent of `-vp` — use either or both. |
| `-vp \| --vhost-probe` | Runs `vhost_probe` (single-tool wordlist brute force, confirmed by reproducibility) against live IPs to discover virtual hosts with no prior evidence. Confirmed hits get injected into `/etc/hosts` and scanned downstream. Requires `-wd` and `-vpw`. Independent of `-vc` — use either or both. |
| `-vpw \| --vhost-probe-wordlist` | Wordlist `-vp` brute-forces vhost names from (sets `collector_vhost_probe_words`) — **required** with `-vp`, no config fallback. |
| `-wsd \| --webapp-short-detection` | Probes `webapp_http_ports` (`conf.d/functions.conf`) — ports whose protocol is fixed as plain HTTP by convention (80, 8080, ...). Use with `-wd`. |
| `-wld \| --webapp-long-detection` | Probes the full port list: `webapp_http_ports` + `webapp_tls_ports` + `webapp_multiple_ports` (`conf.d/functions.conf`) — the comprehensive, slower option. Use with `-wd`. |
| `-wcp \| --webapp-common-ports` | Probes the union of `webapp_http_ports` and `webapp_tls_ports` — the ports whose protocol is fixed by convention, HTTP or TLS. Use with `-wd`. |

### Webapp enumeration (requires existing `webapp_consolidated.txt` or combined with `--webapp-discovery`)

| Flag | Description |
|------|-------------|
| `-we \| --webapp-enum` | Directory and file brute-force with gobuster + dirsearch, robots.txt extraction, aquatone screenshots. |
| `-ww \| --webapp-wordlists <file[,file]>` | Extra wordlists for `-we`. |
| `-l \| --limit-urls <n>` | Limit enumeration to the top N URLs (used with `-d`). |
| `-p \| --proxy <ip:port>` | Routes every curl/httpx/gobuster/ffuf/git-dumper request of the run through the given proxy, to avoid/bypass WAF blocking (or to inspect collector's own traffic in Burp/mitmproxy). |

> **Wordlist paths are resolved inside the container.** `-ww` and `-s|--subdomain-brute` both pass paths straight through to a bash `[[ -s ... ]]` test that runs *inside* the container, so a host path like `~/my.txt` or `/home/leandro/lists/big.txt` won't work by itself. Stage the file under `${WORDLISTS_DIR}` on the host (default: `<root>/wordlists`, mounted at `/opt/collector/wordlists`) and pass the container path — e.g. `--webapp-wordlists /opt/collector/wordlists/big.txt`. Alternatively, override `WORDLISTS_DIR=<dir-that-contains-your-file>` when invoking `collector-docker` so the wrapper mounts that dir instead.

### Webapp crawler

| Flag | Description |
|------|-------------|
| `-wc \| --webapp-crawler` | Crawls JS files with katana and mines URL parameters with waybackurls. |
| `-wxc \| --webapp-xss-confirm` | **Opt-in, active exploitation**: confirms with dalfox/sqlmap the reflected-XSS/SQLi candidates `webapp_reflection_scan` already flagged. Only fires with `-wc`. |

### Webapp scan

| Flag | Description |
|------|-------------|
| `-ws \| --webapp-scan` | Nuclei scan against `webapp_consolidated.txt`. |

### Subdomain brute-force (optional, used with `--recon`)

| Flag | Description |
|------|-------------|
| `-s \| --subdomain-brute <file[,file]>` | Additional wordlists for DNS brute-force via gobuster + dnssearch. |

### DNS monitoring (per-domain, cron-friendly)

| Flag | Description |
|------|-------------|
| `-dh \| --dns-history` | Per-domain DNS history module (`functions/dns_history.sh`): resolves every name already known for the domain and keeps host + record history (first/last seen per run, new/gone) in `collector-results` (`monitor_runs`, `dns_history_hosts`, `dns_history_records`), with artifacts under `outputs/<domain>/history_YYYYMMDD/report/` (`dns_history_YYYYMMDD.txt`, `dns_history_changes.txt`). Only with `-d`; standalone (cron: `collector-docker -d example.com -dh`) or combined with `-r` (then it runs inside the recon, right after `joining_subdomains` and before resolution, seeding `domains_found.txt`). |
| `-fs \| --fdns-snapshot` | Per-domain FDNS snapshot module (`functions/fdns_snapshot.sh`): builds the name universe (history + last recon lists + crt.sh + `dns_wordlists` + NSEC walk/zone transfer), probes the zone wildcard with random labels, resolves everything into `fdns_snapshots` and writes `outputs/<domain>/fdns_YYYYMMDD/report/fdns_snapshot.tsv`, `fdns_snapshot_all.tsv` and `fdns_snapshot_diff.txt` (new/gone vs previous snapshot). Only with `-d`; standalone or combined with `-r` (then it runs inside the recon, right after `joining_subdomains` and before resolution, seeding `domains_found.txt`). |

See [`docs/dns-monitoring-modules-pt-br.md`](docs/dns-monitoring-modules-pt-br.md) (EN: [`en-us`](docs/dns-monitoring-modules-en-us.md)) for the data model, cron recipe and worked example.

### Scope filtering

| Flag | Description |
|------|-------------|
| `-ed \| --exclude-domains <d1,d2>` | Comma-separated subdomains to exclude from results. Used with `-d`. |
| `-el \| --exclude-domain-list <file>` | File of subdomains to exclude. Used with `-d` or `-dl`. |
| `-dd \| --delete-domains <d1,d2>` | Deletes one or more domains from `collector-results` (`targets`, `recon_runs`, `findings`, `assets`, `search_index`, `monitor_runs`, `dns_history_hosts`, `dns_history_records`, `fdns_snapshots`) and removes `outputs/<domain>/` completely. Comma-separated domains; may be repeated. Must be used alone. |

### Dashboard control

The web-report dashboard **never starts unless you explicitly ask for it** with `-ru|--report-up`. It is not automatic at the end of a recon — `collector` runs as the container's PID 1, so a dashboard left running in the background would be killed the instant the recon finishes and PID 1 exits (the kernel tears down the whole PID namespace the moment its init process dies). `--report-up` keeps the container itself alive for exactly as long as the dashboard should stay up.

| Flag | Description |
|------|-------------|
| `-ru \| --report-up` | Requests the dashboard. **Alone** (no target flag): opens the dashboard against the existing `outputs/` directory (queries use SQLite `mode=ro`; the only write path is the explicit domain-delete action) and exits when stopped — skips recon entirely; requires `collector-results` (in `support/database/`) from a previous run, and fails with a clear message if that file doesn't exist yet. **Combined** with a target flag and `--recon` (e.g. `-d target.com --recon --report-up`): runs the recon first, then brings the dashboard up and keeps the container running afterward. Either way, Ctrl-C or `--shutdown` (from another shell) stops it. |
| `-mu \| --mcp-up` | Requests the [MCP server](support/mcp/MCP.md) (`collector-mcp.py`) as a long-lived `streamable-http` service, managed the same way as the dashboard above. **Alone** (no target flag): starts it and keeps the process alive until stopped. **Combined** with a target flag and `--recon`: runs the recon first, then starts the server (after `--report-up`'s own dashboard, if both are passed) and keeps the container running afterward. Requires `collector_mcp_transport="streamable-http"` in `conf.d/operation.conf` — fails with a clear message otherwise (the default `stdio` transport has no network port for a background/foreground service to bind). Ports follow the same container-vs-host split as the dashboard: `collector_mcp_container_port` (default `8010`) is the port `collector-mcp.py` binds to *inside* the container; `collector_mcp_host_address`/`collector_mcp_host_port` are what gets published and printed in the "MCP server is up" message — `collector_mcp_host_port` defaults to `collector_mcp_container_port`, so changing one alone keeps both in sync. |
| `-w \| --watch` | Native continuous-monitoring daemon, used **only** with `-ru\|--report-up` alone (no target flag): periodically re-runs recon for every target already in the `targets` table, every `watch_interval_hours` (default 24 in `conf.d/operation.conf`), reusing each target's own last recon flags. |
| `-sd \| --shutdown [scope]` | Stop what's up, scoped by an optional argument: `recon\|url\|report\|mcp\|domain-list\|all` (default `all` when omitted — today's full teardown, unchanged). **Must be used alone**: passing any other flag alongside it is rejected with a usage error (checked both by `collector-docker` and by `collector` itself). `all`/no scope stops **everything** in the persistent container (dashboard and/or MCP, however started) — sends SIGTERM to each running service, waits 5 s, then SIGKILLs if needed; no-op for a service that wasn't running; via `collector-docker` it's the equivalent of `docker stop collector-reconnaissance`. `report`/`mcp` stop just that one service inside the persistent container (via `docker exec ... collector --report-down`/`--mcp-down`, internal-only flags not listed in `--help`), leaving the other running. `recon`/`url`/`domain-list` remove only the matching `-d`/`-u`/`-dl` containers, found by a `collector.scope` Docker label `collector-docker` attaches at launch — containers launched before this label existed aren't matched by these three scopes (or the label half of `all`), only by the persistent container's fixed name (`report`/`mcp`/`all`). |

Via `collector-docker`, `--report-up`/`--mcp-up` also change how the container itself runs: it's started detached (`docker run -d`, not attached) and **without** `--rm` (so it persists until stopped), with whichever port(s) were requested published (`web_report_host_address:web_report_host_port` and/or `collector_mcp_host_address:collector_mcp_host_port`). Both flags share the same persistent container (named `collector-reconnaissance`, like a plain `--report-up`) when passed together — one container, both ports. Without either flag, nothing changes from a plain recon: attached, `--rm`, no port published. Recon progress isn't streamed to your terminal in the detached case since the container runs detached — follow it with `docker logs -f collector-reconnaissance` or the run's own log file under `outputs/`.

> **On stopping recon runs:** collector runs in a one-shot container, so the right way to abort an in-flight recon is `docker stop <container>` on the host. To wipe artifacts, `rm -rf` the target's directory under `outputs/`. Per-target `flock` already prevents concurrent runs against the same domain.

## Common usage patterns

Full recon + webapp discovery (short port list, no vhost):

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection
```

Full recon + webapp discovery + vhost validation (short port list, both `-vc` and `-vp`):

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection \
  --vhost-check --vhost-probe --vhost-probe-wordlist /opt/collector/support/runtime/wordlists/vhost-probe-names.txt
```

Full recon + webapp discovery + enum + scan in one shot (with vhost):

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection \
  --vhost-check --vhost-probe --vhost-probe-wordlist /opt/collector/support/runtime/wordlists/vhost-probe-names.txt \
  --webapp-enum --webapp-wordlists /opt/collector/wordlists/common.txt --webapp-scan
```

Standalone webapp enum on a previously recon'd target:

```bash
collector-docker -d example.com --webapp-enum --webapp-wordlists /opt/collector/wordlists/common.txt
```

Standalone webapp scan on a previously recon'd target:

```bash
collector-docker -d example.com --webapp-scan
```

Standalone JS crawler:

```bash
collector-docker -d example.com --webapp-crawler
```

List of targets — the way to scale collector across many domains at once: runs each one in its own real, independent `collector-dl-<domain>` container, in parallel, capped by `collector_domainlist_max_parallel` in `conf.d/operation.conf` (default `10`; `collector-docker --shutdown` stops/removes any left running):

```bash
collector-docker -dl /opt/collector/outputs/targets.list --recon --webapp-discovery --webapp-short-detection
```

> **Warning:** going above `collector_domainlist_max_parallel=10` commonly causes slowness and freezing — every container runs its own heavy tools (nmap, nuclei, ~60 internally-parallel OSINT sources) and they all compete for the same host CPU, network, and Docker daemon. Raise it gradually and watch host load.

Before launching anything, `-dl` validates every target's DNS (A record): non-resolving domains are not run and are saved to `<stem>.skipped`, while resolving ones go to `<stem>.valid` and are the only ones started. If `<stem>.valid` or `<stem>.skipped` already exist, `-dl` refuses to start and prints the `rm -f` command — remove them before validating that list again. Only real container failures end up in `<stem>.failed` (a sibling ready for direct retry via `collector-docker -dl <stem>.failed ...`). While it runs, the terminal shows a frame refreshed every ~2s (the invoking command + banner, `Started:`/running/queued/done lists) instead of N raw container logs, swapping to `Finished:`/`Total duration:` once it's done. Ctrl-C is two-stage: the first press stops launching new targets and lets whatever's already running finish in the background, with a 5-second window to press it again — a second press within that window force-removes only that invocation's containers immediately. Scope a shutdown to just these containers with `collector-docker --shutdown domain-list` (plain `--shutdown` tears down everything else too).

Single URL (no subdomain/infra discovery):

```bash
collector-docker -u https://opt/collector.example.com --webapp-wordlists /opt/collector/wordlists/common.txt
```

Multiple targets in parallel — safe without `--report-up` (lock is per-domain, each run gets its own anonymous container, and the shared SQLite results DB is WAL-mode, so concurrent writes from different domains don't collide). Only bring up the dashboard once things have run — never add `--report-up` to more than one of these at a time, since it names a single fixed container and publishes a single fixed port:

```bash
collector-docker -d example-a.com --recon &
collector-docker -d example-b.com --recon &
collector-docker -d example-c.com --recon &
wait
collector-docker --report-up   # one shared dashboard, shows every domain above once it's ingested
```

Pre-flight check (dry run) — validates config and parameters without running anything:

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection --dry-run
```

## Unattended execution

Drop-in scheduling files are in `support/templates/`:

- `support/templates/cron/collector` — daily light recon + weekly heavy run via cron (`/etc/cron.d/collector`)
- `support/templates/systemd/collector@` — same cadence as systemd template units (`collector@<domain>.timer`)
- `support/templates/alerts-notify/` — multi-provider alert configuration templates for [notify](https://github.com/projectdiscovery/notify):
  - **Discord** — `discord-provider.yaml`
  - **Slack** — `slack-provider.yaml`
  - **Microsoft Teams** — `teams-provider.yaml`
  - **Telegram** — `telegram-provider.yaml`
  - **Signal** — `signal-provider.yaml`
  
  Templates are baked into the Docker image at `/opt/collector/support/templates/alerts-notify/`. To use a custom provider:
  1. Copy the template: `cp support/templates/alerts-notify/{provider}-provider.yaml ./{provider}-provider.yaml`
  2. Fill in webhook URLs or credentials
  3. Configure in `conf.d/functions.conf`: `notify_config="/opt/collector/support/templates/alerts-notify/{provider}-provider.yaml"`
  4. Run: `collector-docker -d example.com --recon`
  
  Or override via environment: `ALERT_PROVIDER_TYPE=slack ALERT_PROVIDER_FILE=./slack-provider.yaml collector-docker ...`
  
  See `support/templates/alerts-notify/README.md` for detailed setup guides for each provider.

Both use `collector-docker` — each run fires an ephemeral container. Results persist via the `/opt/collector/outputs` volume. Per-target `flock` prevents overlapping runs for the same domain when triggered by cron or timers.

## Tests and CI

Automated checks live in `tests/` — pure bash, bash 3.2 / Linux compatible, no Docker daemon and no network; every test writes only to a per-test `mktemp -d` (never `outputs/` or `support/database`):

```bash
bash tests/run_tests.sh                        # whole suite
bash tests/run_tests.sh tests/test_cli.sh      # one file
```

Coverage: `collector-docker` help/validation with a stub `docker`, the option registry in `functions/menu.sh` + usage text, `check_parameter_conflicts` rules, config defaults, results schema/DB helpers (`db_delete_domains`, FK cascade), DNS monitoring helpers (`-dh`/`-fs` run dirs, recon seeding, run summary), diff/utils helpers, and a bash 3.2 portability gate for the host-sourced files.

`.github/workflows/ci.yml` runs on every push/PR: `bash -n` over all scripts + `conf.d/*.conf`, shellcheck (production `--severity=error` excluding the pre-existing `SC2145,SC2068,SC2261`; tests `--severity=warning`), and the suite on Linux plus a `macos-latest` job under `/bin/bash` 3.2.

## APIs and tools used

**Subdomain sources (partial list — the full inventory is the 67 modules under `sources/`):** alienvault, builtwith, certspotter, commoncrawl, crt.sh, dnsdumpster, hackertarget, rapiddns, securitytrails, shodan, virustotal, webarchive, whoisxmlapi

**Recon tools:** amass, dnssearch, gobuster, subfinder, tlsx, waybackurls

**Infrastructure:** nmap, shodan

**Webapp discovery:** httpx, chromium

**Webapp enumeration:** dirsearch, ffuf, gobuster, git-dumper

**Webapp crawler:** katana, waybackurls (sitemap.xml expansion built in)

**Webapp scan:** nuclei

**Screenshots:** aquatone

**Email recon:** Hunter.io, IntelX (phonebook target=2), Lampyre, Snov.io (API-based) + page/JS crawl of `webapp_consolidated.txt`

**Reporting:** sqlite3, Flask, gunicorn, HTMX

## Main features

- Per-run dated folder (`recon_YYYYMMDD`) with logs, tmp, and structured report tree
- Subdomain discovery via passive sources + active DNS bruteforce
- Infrastructure enrichment: AS / IPv4 / IPv6 / netblocks / nmap / Shodan
- vhost discovery, two independent opt-ins: `-vc|--vhost-check` runs `vhost_check` (parallel curl + httpx, STRONG vs. WEAK confidence) against candidates with prior evidence; `-vp|--vhost-probe` (requires `-vpw|--vhost-probe-wordlist`) runs `vhost_probe` (single-tool wordlist brute force, with reproducibility confirmation) against a generic wordlist. Use either or both — both feed the same automatic `/etc/hosts` injection inside the container once confirmed, so all tools resolve vhosts transparently — whether or not the vhost also has public DNS. `vhost_probe` has an optional `ffuf`-backed mode for orders-of-magnitude faster probing (set `vhost_use_ffuf=yes` in `conf.d/functions.conf`)
- `-dr|--dry-run` pre-flight validation mode — confirm config and parameters before a long run
- Per-artifact diff vs. previous run — only deltas pushed to notify channel
- Email harvesting from APIs + page/JS crawl filtered to the target domain
- JS scraping and parameter mining with sink classification (SQLi/XSS/SSRF/XXE/CMD/...); secret-hunting file types are configurable (`collector_secrets_scan_extensions` in `conf.d/functions.conf`), not hardcoded to `*.js`
- JWT algorithm-confusion forging: when a found RS256/ES256 JWT's signing host exposes its own JWKS, `jwt_analyze` converts it to a PEM and forges a working HS256 token — a real forgery proof, not just a "JWKS exposed" note (`webapp_jwt_forged_tokens.txt`)
- Single LLM prompt bundle per run: `llm-prompt.txt` — all artifacts included, ready to paste into any LLM for follow-up analysis
- SQLite ingestion: each run upserted into `collector-results` (idempotent, WAL, FK-protected), plus an FTS5 `search_index` table backing the dashboard's cross-target `/search`
- Flask + HTMX web UI at `http://0.0.0.0:8001` by default, on-demand via `-ru|--report-up` (never automatic — see [Dashboard control](#dashboard-control)) — queries open SQLite with `mode=ro`; the only write path is the explicit domain-delete action (`-dd|--delete-domains` / dashboard delete)
- Cloudflare quick-tunnel (opt-in via `cloudflare_tunnel="yes"` in `conf.d/operation.conf`) for remote dashboard access, only meaningful when `--report-up` is combined with a recon
- Per-target flock so concurrent runs for the same domain abort instead of corrupting state
- [`exploits/`](exploits/): standalone, manual, active-confirmation scripts for specific known vulnerability classes (e.g. the AEM `/libs/opensocial|shindig/proxy` SSRF) — deliberately **not** wired into the pipeline or reachable from any flag; run by hand, by an operator already authorized to test the target, after collector's own recon flagged the finding. See [`exploits/README.md`](exploits/README.md) for the rationale.

## Output layout

```
<domain>/
└── recon_YYYYMMDD/
    ├── log/recon_YYYYMMDD.log
    ├── tmp/                                       intermediate files
    └── report/
        ├── <domain>_history.csv                   per-run trend log
        ├── domains_found.txt                      all discovered subdomains
        ├── domains_diff.txt                       delta vs. previous run
        ├── domains_alive.txt                      subdomains that resolve
        ├── domains_without_resolution.txt         candidates for vhost probing
        ├── domains_excluded.txt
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
        ├── webapp_jwt_forged_tokens.txt           forged HS256 tokens, one per RS256/ES256 JWT whose
        │                                          signing host exposed its own JWKS (algorithm-confusion proof)
        ├── webapp_js_params.txt                   param names + DOM sinks (SQLi/XSS/SSRF/...)
        ├── llm-prompt.txt                         LLM bundle: all artifacts
        ├── scan/
        │   ├── nmap/nmap_scan.txt
        │   ├── nuclei/nuclei_scan.result
        │   ├── nuclei/nuclei_scan_diff.txt
        │   ├── nuclei/nuclei_web_fuzzing.result
        │   └── shodan/shodan_scan.txt
        └── webapp/
            ├── aquatone/                          screenshots
            ├── enum/                              gobuster + dirsearch output
            ├── javascript/                        downloaded JS files
            ├── params/                            katana + waybackurls output
            └── tech/                              response headers / fingerprinting
```

## Results database (SQLite)

After every run, `db_usage()` upserts the latest row into `support/database/collector-results` (path resolved from `collector_db` in `conf.d/operation.conf`; lives on its own volume — `DATABASE_DIR` — independent of `outputs/`, since it isn't per-run recon output, and shared by the web-report dashboard and collector-mcp.py). Schema: `targets(domain PK)` + `recon_runs(domain, run_id, ...)` with composite PK, `latest_run` view, plus a `search_index` FTS5 virtual table (one row per line of every `*.txt` artifact, latest run per domain only) that backs the dashboard's `/search` route. Ingestion is idempotent — re-importing the same `run_id` only writes on payload change.

```bash
# Access from outside the container
sqlite3 /opt/collector/support/database/collector-results \
  "SELECT domain, run_date, findings_critical, findings_high, js_secrets FROM latest_run ORDER BY findings_critical DESC;"

sqlite3 /opt/collector/support/database/collector-results \
  "SELECT run_date, subdomains, webapp_consolidated, findings_critical FROM recon_runs WHERE domain='example.com' ORDER BY run_date DESC LIMIT 10;"
```

## Web UI

Flask + HTMX dashboard at `http://0.0.0.0:8001` by default — **on-demand only**, via `-ru|--report-up` (see [Dashboard control](#dashboard-control) for the full flag reference). It never starts automatically: a plain recon doesn't publish the port or touch the dashboard at all. Add `--report-up` to any recon invocation to bring it up afterward, in the same container — `collector-docker` figures out the port mapping for you (derived from `conf.d/operation.conf`, see below):

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection --report-up
```

Each target page also carries a **DNS monitor** section (`/targets/<domain>/monitor`) with the `-dh`/`-fs` module runs, host/record history (active vs gone) and FDNS snapshots.

The Dashboard `Targets — latest run` table lets you select one or more domains and delete them after confirmation; deletion removes every DB row for the domain and its complete `outputs/<domain>/` directory (the same action as `-dd|--delete-domains` on the CLI).

Reopening the dashboard from an earlier scan (no new recon):

```bash
collector-docker --report-up           # detached, port published, persists until stopped
collector-docker --shutdown            # stop from another shell
```

Or bring it up at the end of a fresh recon, same container:

```bash
collector-docker -d example.com --recon --report-up
collector-docker --shutdown            # stop when done
```

`--report-up` names its container `collector-reconnaissance` (override with `COLLECTOR_CONTAINER_NAME=<name>`) and refuses to start when one is already running. Passed alone, it requires `collector-results` to exist in the `support/database/` directory — otherwise it aborts with a clear message rather than serving an empty dashboard.

Or set `cloudflare_tunnel="yes"` in `conf.d/operation.conf` for an ephemeral `https://*.trycloudflare.com` URL (only meaningful when `--report-up` is combined with a recon, since that's the only background-dashboard case; `--report-up` alone doesn't publish a tunnel).

Both Docker images also carry a Docker-native `HEALTHCHECK` (`--interval=30s --timeout=5s --start-period=15s --retries=3`, running `support/runtime/scripts/web_report_healthcheck.sh`). Since most containers this image runs are plain recon with no `-ru|--report-up`, the probe treats a missing dashboard pidfile as "nothing to check" and reports healthy — only a container that actually started gunicorn gets its `/health` curled, and only that one can go `unhealthy`. Status shows up in `docker ps`/`docker inspect`, not in any `collector-docker` command.

## Screenshots

![demo\_01.png](https://raw.githubusercontent.com/skateforever/collector/main/demo/demo_01.png)
![demo\_02.png](https://raw.githubusercontent.com/skateforever/collector/main/demo/demo_02.png)

## Thanks

[Alfredo Casanova](https://github.com/atcasanova) — bash code corrections.
[Caue Bici](https://github.com/caueobici) — code review and Python help.
[Enderson Maia](https://github.com/endersonmaia) — Dockerfile and shellcheck.
[Henrique Galdino](https://github.com/Achilles0x0) — curl options.
[Icaro Torres](https://github.com/icarot) — diff-based execution idea.
[Manoel Abreu](https://github.com/manoelt) — git-dumper integration idea.
[Rener aka gr1nch](https://github.com/renergr1nch/splitter) — splitter tool.
[Ulisses Alves](https://github.com/ualvesdias) — code review and Python help.

**Warning:** collector generates a substantial amount of traffic. Use only against targets you have explicit authorization to test.
