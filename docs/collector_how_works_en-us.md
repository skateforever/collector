# Usage manual — collector

## 1. What collector is and its focus as an offensive tool

`collector` is a Bash script that automates the reconnaissance and information-gathering phase during penetration tests and bug bounty engagements. It runs **exclusively inside a Docker container**, which isolates dependencies (Go, Python, Chromium, nmap, etc.) and guarantees each run starts from a clean, reproducible environment.

The offensive focus is to chain into a single pipeline the steps an attacker would normally execute manually at the start of an external-perimeter test:

- passive and active subdomain enumeration across ~60 OSINT sources (crt.sh, securitytrails, shodan, virustotal, alienvault, commoncrawl, dnsdumpster, rapiddns, hackertarget, whoisxmlapi, and others);
- target-infrastructure enrichment (ASN, IPv4/IPv6 blocks, DNS records, zone transfer);
- port scanning with nmap and Shodan;
- live HTTP(S) service discovery with `httpx` and vhost discovery (arbitrary `Host` header), two independent flags: `-vc|--vhost-check` (`vhost_check`, STRONG/WEAK confidence via curl+httpx) and `-vp|--vhost-probe` (`vhost_probe`, generic wordlist with reproducibility confirmation, requires `-vpw|--vhost-probe-wordlist`) — use either or both; confirmed hits from either auto-inject into the container's `/etc/hosts`;
- directory and file brute-force with `gobuster` + `dirsearch`, `robots.txt` and `sitemap.xml` capture, screenshots with `aquatone`;
- JS crawling with `katana` + `waybackurls`, de-obfuscation and pretty-printing of every downloaded bundle, parameter mining, sink classification (SQLi/XSS/SSRF/XXE/CMD), hardcoded-secret hunting (API keys, JWTs, tokens) and static reconstruction of the app's API surface into an OpenAPI 3.0 spec + Postman collection;
- target email harvesting via Hunter.io, IntelX, Lampyre, Snov.io and a crawl of the consolidated URL list;
- subdomain-takeover detection (`scans/takeover.sh`'s `takeover_scan`: runs for every `--recon`, right after `infra_data`; CNAME-chain matching against known-provider fingerprints via `subjack`/`subzy`/nuclei's takeover templates, confidence-tiered STRONG/MEDIUM/WEAK, active confirmation for S3/HTTP);
- web vulnerability scanning with `nuclei`;
- per-artifact diff between runs (only deltas are pushed to the notification channel);
- packaging of all artifacts into a single `llm-prompt.txt` ready for LLM follow-up analysis;
- idempotent ingestion into SQLite and a Flask + HTMX dashboard for later queries (read paths open SQLite with `mode=ro`; the only write is the explicit domain delete, via `-dd|--delete-domains` or the dashboard's delete action).

In short: `collector` is the automated **attack-surface discovery** stage, designed to hand the operator a solid, organized baseline before the exploitation phase.

## 2. Repository tree

```
collector/
├── Dockerfile                          symlink → Dockerfile-debian (default image)
├── Dockerfile-debian                   official image (python:3.12-slim + Go + Chromium)
├── Dockerfile-archlinux                alternative Arch-based image
├── docker-compose.yaml                  ready-to-use service: volumes pre-configured,
│                                        -p needs -P|--service-ports with `run` (never automatic)
├── README.md                           full documentation
│
├── docs/                               extended documentation (everything but README.md)
│   ├── TODO.md                         roadmap and improvement backlog, with implementation notes per item
│   ├── collector_how_works_en-us.md    this file
│   ├── collector_how_works_pt-br.md    Portuguese mirror of this file
│   ├── SEQUENCE-DIAGRAM-en-us.md       architecture, sequence diagrams & integration guide (Mermaid)
│   ├── SEQUENCE-DIAGRAM-pt-br.md       Portuguese mirror
│   ├── sequence-diagram-en-us.html     browser version of the guide above (inline SVG)
│   ├── sequence-diagram-pt-br.html     Portuguese mirror
│   ├── securitytrails-rapid7-en-us.md  SecurityTrails, Rapid7 FDNS and collector: what each one is and which to use for pentesting
│   ├── securitytrails-rapid7-pt-br.md  Portuguese mirror of the document above
│   ├── dns-monitoring-modules-en-us.md plan for the per-domain DNS monitoring modules (-dh and -fs) meant for cron
│   ├── dns-monitoring-modules-pt-br.md Portuguese mirror of the plan above
│   ├── domain-correlation-en-us.md     horizontal domain correlation (hdc): what it was, why it broke, and what works today
│   └── domain-correlation-pt-br.md     Portuguese mirror of the document above
│
├── collector                           main Bash script (container entrypoint)
├── collector-docker                    host wrapper: injects -v always, -p only with --report-up,
│                                        plus `-i|--image` subcommands (update/pull/build-only/create/rm)
├── conf.d/                             config, split by concern:
│   ├── operation.conf                  runtime plumbing (colors, paths, DB, support/web-report)
│   ├── functions.conf                  per-tool parameters (timeouts, threads, port lists)
│   ├── apis-recon.conf.example         subdomain-discovery API keys (template, tracked)
│   ├── apis-recon.conf                 same, with real keys (gitignored)
│   ├── apis-emails.conf.example        email-recon API keys (template, tracked)
│   └── apis-emails.conf                same, with real keys (gitignored)
│
├── functions/                          Bash modules loaded by collector
│   ├── utils.sh                        banner, reset_vars, redact_secrets
│   ├── check_binaries.sh               verifies required binaries are present in PATH
│   ├── check_execution.sh              flag validation + collector_acquire_lock (per-target flock)
│   ├── check_structure.sh              builds the per-run directory tree (recon_YYYYMMDD/…)
│   ├── menu.sh                         CLI parser and domain validation
│   ├── usage.sh                        help screen
│   ├── message.sh                      start/finished/failed messages and notify integration
│   ├── domains_sources.sh              orchestrates calls to every module under sources/
│   ├── domains_recon.sh                main pipeline for -d/-dl (recon + webapp + scan)
│   ├── url_recon.sh                    alternative pipeline for -u (webapp only)
│   ├── files.sh                        joining/organizing subdomains + build_consolidated_urls (URL merge, /etc/hosts injection)
│   ├── diff.sh                         computes per-artifact deltas vs. previous run
│   ├── infra.sh                        ASN/IPv4/IPv6/netblocks + zone transfer
│   ├── emails_recon.sh                 email harvesting via APIs + crawl
│   ├── github_recon.sh                 github_repos_scan_and_wordlist + github_secrets_scan +
│   │                                   github_wordlist_build (item 1.8 — called right after
│   │                                   subdomains_recon() returns; lives in functions/, not
│   │                                   sources/, because a function defined inside sources/github.sh's
│   │                                   `( source ... ) &` subshell wouldn't survive it)
│   ├── webapp_discovery.sh             httpx + port list + webapp_consolidated.txt
│   ├── webapp_enum.sh                  gobuster + dirsearch + aquatone + robots/sitemap
│   ├── webapp_crawler.sh               katana + waybackurls + JS and parameter extraction
│   ├── git.sh                          git-dumper for exposed .git/ repositories
│   ├── web_report.sh                   Flask/gunicorn dashboard lifecycle (on-demand via --report-up, background or foreground)
│   ├── mcp_server.sh                   collector-mcp.py lifecycle (on-demand via --mcp-up/--shutdown, same background/foreground shape as web_report.sh)
│   ├── cloudflare_tunnel.sh            cloudflared quick-tunnel for the dashboard (opt-in)
│   ├── db_usage.sh                     idempotent SQLite ingestion of the per-run history CSV
│   ├── llm_prompt.sh                   build_llm_prompt + llm_emit_artifact (LLM bundle builder)
│   ├── llm_json.sh                     build_llm_json (collector-report-<target>.json for LLM/API consumption)
│   ├── dns_history.sh                  -dh module: per-domain DNS history (hosts + records, first/last seen in monitor_runs)
│   └── fdns_snapshot.sh               -fs module: per-domain FDNS snapshot (universe + wildcard + diff)
│
├── scans/                              scanners invoked by the recon pipelines
│   ├── nmap.sh                         port scan
│   ├── shodan.sh                       Shodan API enrichment
│   ├── nuclei.sh                       web vulnerability scan
│   ├── acunetix.sh                     optional Acunetix integration (placeholder, not wired in)
│   ├── takeover.sh                     subjack + subzy + custom fingerprints, called for every --recon
│   ├── graphql_introspection.sh        graphql_introspection_scan (POST introspection query exposed → webapp_graphql_introspection.txt)
│   ├── mcp_exposure_scan.sh            mcp_exposure_scan (POST /mcp JSON-RPC probe for exposed MCP servers → mcp_exposure_findings.txt)
│   ├── s3_bucket_scan.sh               s3_bucket_scan (bucket enumeration + public-access check → s3_buckets_found.txt)
│   └── js_scans.sh                     beautify_js_files + deobfuscate_js_files + scan_js_api + scan_js_secrets + scan_js_params
│
├── sources/                            ~60 OSINT modules — one file per source/technique
│   ├── alienvault.sh, crt.sh, certspotter.sh, securitytrails.sh, virustotal.sh,
│   ├── shodan.sh, censys.sh, fofa.sh, netlas.sh, leakix.sh, urlscan.sh,
│   ├── amass.sh, subfinder.sh, sublist3r.sh, tlsx.sh, waybackurls.sh, urlfinder.sh,
│   ├── katana.sh, spider.sh, robots-sitemap.sh,
│   ├── bruteforce.sh, ns-brute.sh, nsec-walk.sh, ptr-sweep.sh, asn-sweep.sh,
│   ├── caa-enum.sh, dns-mining.sh, srv-enum.sh, zonetransfer.sh,
│   ├── vhost-check.sh, vhost-probe.sh,
│   ├── hdc.sh                          horizontal domain correlation (hdc v2, runs on every recon, no flag: RDAP/CNPJ/DNS/CT/web/permutations + adapters → domains_correlation_* + correlated_domains)
│   └── …  (each file exposes a function, invoked by domains_sources.sh)
│
├── support/
│   ├── runtime/                        assets read at execution time
│   │   ├── wordlists/                  vhost-probe-names.txt, user-agents.txt,
│   │   │                               takeover-fingerprints.txt, 403-bypass-headers.txt,
│   │   │                               jwt-common-secrets.txt
│   │   ├── patterns/                   regexes for secrets and sensitive parameter names
│   │   ├── prompts/                    header for llm-prompt.txt
│   │   ├── schema/                     SQL schema for collector-results
│   │   └── scripts/                    hdc_permute.py / hdc_helper.py / favicon_mmh3.py (horizontal correlation candidate generator and parsers) +
│   │                                   web_report_healthcheck.sh (the image's Docker
│   │                                   HEALTHCHECK probe — only reports unhealthy if the
│   │                                   dashboard was actually requested via -ru|--report-up
│   │                                   and its /health fails to answer) +
│   │                                   js_deobfuscator.py (reverses JS obfuscation) +
│   │                                   js_api_extractor.py (reconstructs API calls into
│   │                                   OpenAPI 3.0 YAML + Postman Collection v2.1) +
│   │                                   jwt_forge_confusion.py (JWK→PEM conversion + HS256
│   │                                   token forge for jwt_analyze()'s algorithm-confusion branch) +
│   │                                   gen_backup_names.py (emits backup-filename candidates for
│   │                                   webapp_enum's wordlist) + whois_bulk_asn.py (bulk IP→ASN
│   │                                   lookup via whois.cymru.com, called by infra_data()) +
│   │                                   import_secret_rules.py (manual curation: converts
│   │                                   gitleaks' public ruleset into secrets-imported.txt)
│   ├── docker/                         Docker configuration and volume strategy
│   │   ├── docker.env.template         template for environment variables (Docker Compose)
│   │   └── VOLUME_STRATEGY.md          detailed documentation on volumes (code replication)
│   ├── mcp/                            MCP server over collector-results — see MCP.md
│   │   ├── collector-mcp.py            read-only tools: targets, runs, artifacts, findings, diffs
│   │   ├── MCP.md                      setup, tool reference, container/host path rewrite
│   │   └── requirements.txt            mcp SDK (<2, FastMCP)
│   ├── database/                       volume (DATABASE_DIR) — collector-results (SQLite),
│   │                                   shared by web-report AND collector-mcp.py
│   ├── web-report/                     dashboard (Flask + HTMX + gunicorn) — read-only queries
│   │                                   (mode=ro) + the explicit domain-delete action
│   │   ├── app.py                      routes, reads collector-results
│   │   ├── requirements.txt            flask, gunicorn
│   │   └── templates/                  index, target, runs, findings, diff, artifact, raw
│   └── templates/                      drop-ins for automation
│       ├── cron/collector              daily/weekly cron
│       ├── systemd/collector@          systemd timer template
│       ├── githooks/post-merge         auto-rebuild hook for `git config core.hooksPath` (§5.0)
│       ├── gcp-terraform/main.tf       Terraform module for a GCP VM running collector
│       └── alerts-notify/              alert provider templates (Discord, Slack, Teams, Telegram, Signal)
│           ├── discord-provider.yaml
│           ├── slack-provider.yaml
│           ├── teams-provider.yaml
│           ├── telegram-provider.yaml
│           ├── signal-provider.yaml
│           ├── README.md               setup guide for each provider
│           └── MIGRATION.md            migration guide from legacy notify system
│
├── tests/                              automated suite in pure bash (bash 3.2/Linux, no Docker and no network)
│   ├── run_tests.sh                    runner — `bash tests/run_tests.sh [tests/test_X.sh ...]`
│   ├── lib.sh                          helpers (t_fail/assert_eq/assert_contains/assert_rc/t_tmpdir/load_env/t_db_env)
│   └── test_*.sh                       test_cli, test_config, test_execution, test_monitor, test_portability, test_utils
├── .github/workflows/ci.yml            CI (GitHub Actions): bash -n, shellcheck and the suite on ubuntu-latest, Arch (container) and macOS 3.2
│
├── exploits/                            standalone, manual, active-confirmation scripts —
│                                        NOT sourced by collector, not reachable from any flag
│                                        (see exploits/README.md for the full rationale)
│   ├── aem_dam_ssrf_proxy.sh            confirms the AEM /libs/opensocial|shindig/proxy SSRF
│   │                                   (CVE-2018-12809 and correlated findings)
│   └── README.md                        why this lives outside functions/ + scans/ + sources/
│
└── demo/                               promo screenshots
```

## 3. Execution flow

The container entrypoint is the `collector` script. The flow is, in short:

1. **Bootstrap.** `collector` loads `functions/utils.sh` (banner, helpers, global-variable reset) and then `source`s `conf.d/operation.conf` and `conf.d/functions.conf` (required) followed by `conf.d/apis-recon.conf` and `conf.d/apis-emails.conf` — falling back to their `.example` templates if the real, gitignored files don't exist — to inherit timeouts, threads, short/long port lists and API keys.
2. **Module loading.** Every essential file under `functions/` (`menu.sh`, `usage.sh`, `check_*`, `domains_*`, `url_recon.sh`, `webapp_*`, `emails_recon.sh`, `github_recon.sh`, `git.sh`, `diff.sh`, `files.sh`, `infra.sh`, plus the web-report/dashboard modules `cloudflare_tunnel.sh`, `web_report.sh`, `mcp_server.sh`, `db_usage.sh`, `llm_prompt.sh`, `llm_json.sh`, `dns_history.sh`, `fdns_snapshot.sh`) and `scans/` (`acunetix.sh`, `nmap.sh`, `nuclei.sh`, `shodan.sh`, `takeover.sh`, `js_scans.sh`, `graphql_introspection.sh`, `s3_bucket_scan.sh`, `mcp_exposure_scan.sh`) is sourced in sequence — into the main shell, once, up front, which is exactly why `github_recon.sh` has to be a `functions/` file and not part of `sources/github.sh`: its functions are called *after* `subdomains_recon()`'s per-source `( source ... ) &` subshells have already exited, and a function defined inside one of those subshells doesn't survive it.
3. **Validation.** `check_container` confirms execution is happening inside Docker (the script aborts otherwise); `check_binaries` validates the presence of the required tools in PATH.
4. **CLI parsing.** `menu "$@"` processes the flags (`-d`, `-dl`, `-u`, `-r`, `-wd`, `-we`, `-ws`, `-wc`, `-vc`, `-dr`, etc.). `validate_domain` applies a strict regex to each target. With no arguments, `usage` is shown.
5. **Coherence.** `check_execution` validates invalid flag combinations, `check_parameter_conflicts` rejects mutually exclusive ones, `check_directory_permission` ensures `/opt/collector/outputs` is writable.
6. **Per-target lock.** `collector_acquire_lock "${domain}"` uses `flock` to prevent concurrent runs against the same domain (so the `*_diff.txt` artifacts stay consistent).
7. **Directory tree.** `create_directory_structure` builds `outputs/<domain>/recon_YYYYMMDD/{log,tmp,report/{scan/{nmap,nuclei,shodan},webapp/{aquatone,enum,javascript,params,tech}}}`. In "reuse" mode (running `-we`/`-ws`/`-wc` without `-r`), it picks the most recent recon_dir that has a `domains_alive.txt`.
8. **Dry-run exit.** If `-dr` (or `--dry-run`) is passed, the script prints a pre-flight summary (target, IPv4 regex, timeouts, wordlists, port list, proxy, Shodan) and exits 0 without executing recon.
9. **Mode routing.** `domains_recon` (for `-d`/`-dl`) or `url_recon` (for `-u`) decides which subset of the pipeline to execute based on the flags present. The full happy-path for `-d --recon --webapp-discovery --vhost-check --vhost-probe --vhost-probe-wordlist <file> --webapp-enum --webapp-crawler --webapp-scan` is:
   1. `subdomains_recon` — fans out all `sources/` modules in parallel (OSINT APIs + optional DNS bruteforce + amass/subfinder/tlsx);
   2. `joining_subdomains` — `files.sh` consolidates every raw output under `tmp/` into a single deduplicated `domains_found.txt` filtered to the root domain;
   3. `diff_domains` — produces `domains_diff.txt` (delta vs. previous run);
   4. `organizing_subdomains` — splits into `domains_alive.txt` (DNS-resolving) vs. `domains_without_resolution.txt` (vhost candidates), builds `domains_aliases.txt`, `domains_thirdpart.txt`, `domains_excluded.txt`;
   5. `infra_data` — collects ASN, IP blocks, IPv4/IPv6 (internal vs. external), attempts a zone transfer;
   6. `takeover_scan` — subdomain-takeover check against `domains_without_resolution.txt`: CNAME-chain resolution + known-provider fingerprint matching, `subjack`/`subzy`, and nuclei's takeover templates, with active S3/HTTP confirmation where possible; writes `domains_takeover.txt` (STRONG/MEDIUM/WEAK) and notifies the `critical`/`high` channels directly. Runs here, before `vhost_check` below, since `vhost_check` prunes confirmed vhosts out of `domains_without_resolution.txt`;
   7. `asn_sweep` + `ptr_sweep` — sweep the ASN/netblock and reverse `/24` (PTR) of **every** infrastructure IP in `infra_ipv4.txt` (not just the root domain's own IP, like before); dedup by ASN/block plus a safety cap (`asn_max_targets`/`ptr_max_blocks`) keep this from ballooning the run time. Since `joining_subdomains` already ran (step 2), fresh hits get merged straight into `domains_found.txt` and re-resolved right here, the same pattern `spider_src` uses;
   8. `nmap_scan` + `shodan_scan` — port scan on the external IP set;
   9. `webapp_alive` — `httpx` against `domains_alive.txt` across the port list (`webapp_http_ports` with `-wsd`; the full `webapp_http_ports`+`webapp_tls_ports`+`webapp_multiple_ports` union with `-wld`; or just the `webapp_http_ports`+`webapp_tls_ports` union with `-wcp`);
   10. `vhost_check` **(only when `-vc|--vhost-check` is passed)** + `vhost_probe` **(only when `-vp|--vhost-probe` is passed, requires `-vpw|--vhost-probe-wordlist`)** — two independent gates, use either or both, to discover vhosts served by external IPs. `vhost_check` tests candidates with prior evidence (curl+httpx, classifies STRONG/WEAK); `vhost_probe` tests a generic wordlist with no prior evidence (single-tool, confirms via reproducibility). Confirmed hits from either — STRONG from `vhost_check`, or any confirmed `vhost_probe` hit — write into `etc_hosts_file.txt` and get injected into the container's `/etc/hosts` so every downstream tool resolves them transparently, with or without public DNS. `vhost_check` WEAK stays in `vhost_subdomains_weak.txt` only, for manual review. When `vhost_use_ffuf=yes` in `conf.d/functions.conf`, `vhost_probe` delegates to `ffuf` for significantly faster wordlist-based discovery;
   11. `build_consolidated_urls` — produces `webapp_consolidated.txt` (every live HTTP(S) URL, DNS + STRONG vhosts);
   12. `webapp_tech` — captures response headers for fingerprinting (in `report/webapp/tech/`);
   13. `emails_recon` — Hunter.io + IntelX (phonebook target=2) + Lampyre + Snov.io + page/JS crawl of the consolidated list;
   14. `crawler_js` + `crawler_params` — katana + waybackurls extract JS and parameters and recursively expand `sitemap.xml`. `crawler_js` then runs every downloaded `.js` through a post-process chain: `beautify_js_files` pretty-prints it and moves it to `<name>.beautify.js` (kept as a permanent audit copy, still obfuscated); `deobfuscate_js_files` reverses hex/unicode escapes, base64, the Dean Edwards packer and javascript-obfuscator's string-array encoding, creating the final `<name>.js` from that copy; `scan_js_api` reconstructs the app's API calls (method/url/body) into a text report, an OpenAPI 3.0 YAML and a Postman Collection v2.1; `scan_js_secrets` searches the de-obfuscated JS for hardcoded secrets — the file types it (and `scan_js_params`) grep for come from the `collector_secrets_scan_extensions` array in `conf.d/functions.conf` — by default already a ten-extension array (`*.js`, `*.py`, `*.env`, `*.yml`, `*.yaml`, `*.json`, `*.ts`, `*.properties`, `*.xml`, `*.config`), not a hardcoded `*.js` — meant to cover both `webapp_js_dir` (browser-downloaded JS, almost always plain `.js`) and a full git clone (`github_repos_scan_and_wordlist()` below, where a secret commonly sits outside a `.js` file). For every JWT `scan_js_secrets` finds, `jwt_analyze` (`scans/js_scans.sh`) decodes it and, for an RS256/ES256 token whose signing host exposes its own JWKS, calls `jwt_forge_confusion.py` (`collector_jwt_forge_script` in `conf.d/operation.conf`) to convert that JWKS to a PEM and forge a working HS256-signed token with it — a real algorithm-confusion proof, not just a "JWKS was found" note — written to `webapp_jwt_forged_tokens.txt` for manual confirmation against whatever endpoint actually consumes the JWT (no request is made against the target itself). `crawler_params` then classifies discovered parameters by sink (`scan_js_params`);
   15. `nuclei_scan` — vulnerability scan against the consolidated list;
   16. `webapp_enum` — gobuster + dirsearch against the consolidated list, `robots.txt`, `sitemap.xml`; `aquatone_screenshot` for each batch; `git_rebuild` (git-dumper) if exposed `.git/` directories are found;
   17. `diff_artifacts` — generates `*_diff.txt` for each relevant artifact;
   18. `build_llm_prompt` — concatenates every artifact into `llm-prompt.txt` with an instruction header;
   19. `build_llm_json` — walks `report_dir` recursively and packs every file into `collector-report-<target>.json` (structured, machine-parseable sibling to `llm-prompt.txt` — same run, raw output, JSON shape for an API call instead of a pasted text file);
   20. `record_history` — appends a row to `<domain>_history.csv` (trend log);
   21. `db_usage` — idempotent upsert of the run into `collector-results` (SQLite, WAL, FKs);
   22. `run_summary` — prints a human-readable tally (subdomains found/alive, unique IPs, web apps, nuclei findings, duration) and pushes the same summary to the notify channel;
   23. `start_web_report` — starts (or reuses) gunicorn on port 8000 (container-internal; published on 8001 by default via `-ru|--report-up`, see §5.6); optionally brings up a Cloudflare tunnel if `cloudflare_tunnel="yes"`;
   24. `start_mcp_server` — starts (or reuses) `collector-mcp.py` over `streamable-http` on port 8010, when `-mu|--mcp-up` was passed (see §5.7);
   25. `message "${domain}" finished` — sends a final notification via `notify` (Slack/Discord/Telegram/etc., per the `<provider>-provider.yaml` pointed at by `notify_config` in `conf.d/functions.conf`).

For `-u <url>`, the pipeline is reduced to webapp_enum + robots + sitemap + crawler + nuclei + aquatone — no subdomain recon, no infrastructure, no nmap/Shodan.

## 4. Expected artifacts and what each one carries

Every final artifact lives under `outputs/<domain>/recon_YYYYMMDD/`:

`log/recon_YYYYMMDD.log` — full execution log (stderr + stdout from the tools), useful for debugging and auditing.

`tmp/` — raw intermediate outputs from each source (crt.sh JSON, dnsrepo HTML, etc.). Can be `tail`'ed during execution; it is the material `joining_subdomains` consolidates.

### Subdomains and DNS
`report/domains_found.txt` — every subdomain discovered, deduplicated and filtered to the root domain.
`report/domains_diff.txt` — only the delta vs. the previous run (feeds the notification).
`report/domains_alive.txt` — subdomains that resolve in DNS; the basis for `webapp_alive`.
`report/domains_without_resolution.txt` — vhost candidates (do not resolve but show up in sources); also `takeover_scan`'s input.
`report/domains_excluded.txt` — items filtered out via `-ed`/`-el`.
`report/domains_takeover.txt` — subdomain-takeover candidates from `domains_without_resolution.txt` (TAB-separated: `vhost cname_chain provider confidence fpr`), confidence STRONG/MEDIUM/WEAK; STRONG notifies the `critical` channel, MEDIUM/WEAK notify `high`.
`report/domains_aliases.txt` — detected CNAMEs (useful for takeover).
`report/domains_thirdpart.txt` — hosts pointing at third-party infra (CDN, SaaS).
`report/zone_transfer.txt` — AXFR result (empty if the server refuses, which is the expected outcome).

### Infrastructure
`report/domains_infrastructure.txt` — consolidated view of the target's infra.
`report/domains_internal_ipv4.txt` / `domains_external_ipv4.txt` / `domains_external_ipv6.txt` — IPs split by context (with `hostname<TAB>ip` mapping).
`report/infra_as.txt` — target ASNs.
`report/infra_ipv4.txt` / `infra_ipv4_diff.txt` / `infra_ipv6.txt` / `infra_blocks.txt` — unique IPs and netblocks (with diff).

### Web
`report/webapp_consolidated.txt` — **the central artifact**: the list of every live HTTP(S) URL (DNS resolution + validated STRONG vhosts). It is the input for gobuster, dirsearch, nuclei, katana and aquatone.
`report/webapp_consolidated_diff.txt` — between-runs delta (operator's focus).
`report/etc_hosts_file.txt` — `ip<TAB>hostname` map injected into the container's `/etc/hosts`. Carries `vhost_check` **STRONG** hits **and** confirmed `vhost_probe` hits (same bar: cleared the multi-sample baseline + reproducibility check). `vhost_check` WEAK never lands here — it's single-tool confidence (curl and httpx disagree), not dual.
`report/vhost_subdomains_strong.txt` / `vhost_subdomains_weak.txt` / `vhost_subdomains_diff.txt` — `vhost_check` hits, classified by confidence (STRONG = curl and httpx agree; WEAK = only one of them does) plus the STRONG delta between runs. WEAK is deliberately kept out of the automated pipeline — never injected into `/etc/hosts`, never feeds `webapp_consolidated.txt` — but is persisted for manual review instead of being computed and thrown away.
`report/vhost_probe_hits.txt` — confirmed `vhost_probe` hits, in the same layout as `vhost_subdomains_strong/weak.txt` (`scheme://host<TAB>ip:port<TAB>Size: N<TAB>Hash: X<TAB>tag`), with the tag always `CONFIRMED` — no real confidence tier (single-tool, no curl+httpx consensus to split on — it's either confirmed by reproducibility or it isn't in this file). Also feeds `etc_hosts_file.txt`/`vhost_urls.txt`, so it's testable even without public DNS.
`report/robots_urls.txt` — URLs extracted from the harvested `robots.txt` files.
`report/sitemap_urls.txt` — URLs harvested recursively from `sitemap.xml`/`sitemapindex`.
`report/webapp_js_secrets.txt` — secrets, tokens, JWTs and API keys found in the de-obfuscated JS.
`report/webapp_jwt_forged_tokens.txt` — for every RS256/ES256 JWT where `jwt_analyze` found the signing host's own JWKS: the original (truncated) JWT, tab-separated from the HS256 token `jwt_forge_confusion.py` forged from that JWKS via JWK→PEM conversion — an algorithm-confusion attack proof, ready for manual confirmation. Only written when forging succeeds; a found-but-unforgeable JWKS stays a candidate note in `log/recon_YYYYMMDD.log` instead.
`report/webapp_js_params.txt` — discovered parameters + sink classification (SQLi, XSS, SSRF, XXE, CMD, etc.).
`report/webapp_js_api.txt` — API calls (method/url/body) reconstructed from the JS, as raw source text — a static best-effort for manual triage, never a resolved/verified value.
`report/webapp_js_api_openapi.yaml` — the same reconstructed calls as an OpenAPI 3.0 document; every operation carries an `x-source` extension pointing back at the file:line it came from.
`report/webapp_js_api_postman_collection.json` — the same reconstructed calls as a Postman Collection v2.1, with the target as a `{{baseUrl}}` collection variable — import and run with no setup.

### Emails
`report/email_recon.txt` / `email_recon_diff.txt` — target email addresses (APIs + crawl), filtered by the root domain.

### Scans
`report/scan/nmap/nmap_scan.txt` — nmap output against the external IP set.
`report/scan/shodan/shodan_scan.txt` — Shodan API enrichment (ports, banners, CVEs).
`report/scan/nuclei/nuclei_scan.result` — nuclei findings against `webapp_consolidated.txt`.
`report/scan/nuclei/nuclei_scan_diff.txt` — finding delta between runs.
`report/scan/nuclei/nuclei_web_fuzzing.result` — fuzzing-template-specific output.

### Webapp enum
`report/webapp/aquatone/` — HTML+PNG screenshots of every live URL (quick view of the surface).
`report/webapp/enum/` — raw gobuster and dirsearch output per host.
`report/webapp/javascript/` — one `<name>.js` (de-obfuscated, final) + `<name>.beautify.js` (pretty but still obfuscated, permanent audit copy) per downloaded file. `<name>.js` is the input for `webapp_js_secrets`/`webapp_js_params`/`webapp_js_api`; `*.beautify.js` is excluded from all three.
`report/webapp/params/` — raw katana and waybackurls output.
`report/webapp/tech/` — response headers for fingerprinting (Server, X-Powered-By, etc.).

### Synthesis and persistence
`report/llm-prompt.txt` — single bundle with every artifact above plus an instruction header; ready to paste into any LLM for follow-up analysis.
`<domain>_history.csv` (inside this `report/`) — one row per run, feeds the trend view in the dashboard.
`support/database/collector-results` (its own volume, `DATABASE_DIR`, shared by web-report and collector-mcp.py) — SQLite with `targets(domain PK)` + `recon_runs(domain, run_id, ...)` + `latest_run` view, plus a `search_index` FTS5 virtual table (one row per line of every `*.txt` file under a run's `report_dir`, populated by `ingest_search_index()` in `db_usage.sh`) that backs the dashboard's `/search` route — only the latest run per domain stays indexed, same scope the route always had. Idempotent: re-running the same `run_id` only writes when the payload changes. The monitoring modules (`-dh`/`-fs`) write their own tables into the same database — `monitor_runs` (module run registry, kept apart from `recon_runs` so it never becomes `latest_run`), `dns_history_hosts`, `dns_history_records` and `fdns_snapshots` — without going through `db_usage()`'s CSV path (details in `docs/dns-monitoring-modules-en-us.md`).

## 5. How to run collector

### 5.0. Keeping collector up to date

`collector-docker --image <subcommand>` automates pulling changes and rebuilding the Docker image **only when necessary**:

```bash
./collector-docker --image update              # git pull + conditional rebuild
./collector-docker --image pull                # git pull without building
./collector-docker --image build-only          # rebuild without pulling
./collector-docker --image update --force-build # rebuild even if no structural changes
./collector-docker --image create              # full clean rebuild: --no-cache --pull, ignores git
./collector-docker --image rm                  # remove the local image (docker rmi)
./collector-docker --image rm --force          # force removal even if a stopped container references it
```

The `update`/`pull` subcommands inspect changed files and only trigger an image rebuild when **structural files** change (Dockerfiles, `functions/check_binaries.sh`). Script-only changes are served instantly via volume mounts in `collector-docker`, so no rebuild is needed. `create` always rebuilds from scratch, ignoring both git and Docker's build cache. `rm` (alias `remove`) just deletes the local image.

Optional: install the `post-merge` git hook to auto-rebuild after every `git pull`:

```bash
git config core.hooksPath support/templates/githooks
# Now git pull automatically triggers rebuild when structural files change (via collector-docker --image build-only)
```

**Important note:** `collector-docker` mounts scripts (`collector`, `functions/`, `scans/`, `sources/`, `support/runtime/`) as read-only volumes from the host. This means code changes are instantly available without rebuilding the Docker image. The image only needs rebuilding when binaries or system packages change.

The image builds and runs natively for the host's architecture: `collector_platform` in `conf.d/operation.conf` (default `auto`, resolved from the host to `linux/arm64` or `linux/amd64`; override per invocation with the `COLLECTOR_PLATFORM` environment variable) is passed to `docker build`/`docker run`, and the Dockerfiles pick the Go/aquatone/cloudflared binaries by `TARGETARCH`.

### 5.1. Pre-flight validation (dry run)

Before kicking off a long-running pipeline, use `-dr` (or `--dry-run`) to validate that config, locks, and directory permissions are in order:

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection -dr
```

This executes every pre-flight check (CLI parsing, domain validation, directory creation, lock acquisition) and prints a summary of resolved parameters. It exits 0 on success without generating any traffic.

The examples below use the `collector-docker` wrapper exclusively, which automatically injects the volumes (`outputs`, `wordlists`, `conf.d/`) — and `-p 0.0.0.0:8001:8000` (host-port:container-port, per `conf.d/operation.conf`'s defaults), but **only** when `-ru|--report-up` is present (the dashboard never starts otherwise, see §5.6). Running collector via a bare `docker run`/`docker compose` instead is possible — `collector` is, underneath, just a container entrypoint — but means hand-managing every volume, the dashboard port, and container naming/lifecycle yourself, which is exactly the bookkeeping `collector-docker` exists to remove; this guide no longer shows that path, since mismatched hand-assembled flags were the most common source of dashboard confusion reported.

The wrapper also injects the timezone automatically, as `-e TZ=...` on every container it launches (`-d`, `-dl`, the persistent dashboard/MCP container). Priority: the `TZ` environment variable at invocation time > `collector_container_tz` in `conf.d/operation.conf` (pins every container's timezone regardless of the host's own clock — check the file for the current value) > auto-detected from the host's `/etc/localtime` (reads the symlink target, works on both Linux and macOS). If all three are empty, it falls back to the container's own default (UTC) — same as always, not a new failure mode.

### 5.2. Chained Steps (with explicit dependency)

The most complete command possible in a single call — the whole pipeline against one target, end to end — is:

```
collector-docker -d domain.com -r -wd -wsd -vc -vp -vpw wordlist_vhost.txt -we -ww wordlist_dirs.txt -wc -wxc -ws
```

Before seeing how it splits into stages, it's worth breaking that line down flag by flag, in the order they appear — each one adds exactly one capability on top of the previous one (table **A**, in §5.9 below, details for every flag exactly which functions and files it adds; the summary here is just enough to understand the command):

- `-d domain.com` — the target domain.
- `-r` — pure recon: discovers subdomains, infrastructure, ASN/IPs, and runs nmap/Shodan. The starting point; nothing after it works without it (or without a `domains_alive.txt` from an earlier run).
- `-wd -wsd` — discovery of live web apps on the short HTTP port list. Produces `webapp_consolidated.txt`, the file almost every later stage depends on.
- `-vc -vp -vpw wordlist_vhost.txt` — vhost validation: `-vc` cross-validates curl+httpx against every IP in `infra_ipv4.txt`; `-vp` tests a generic wordlist (hence requiring `-vpw`). Two independent flags, used together here.
- `-we -ww wordlist_dirs.txt` — directory/file enumeration (gobuster + dirsearch) against `webapp_consolidated.txt`; requires a wordlist via `-ww`.
- `-wc` — JS crawler and parameter mining, including secret/JWT detection and API reconstruction.
- `-wxc` — active confirmation (dalfox/sqlmap) of the XSS/SQLi candidates the crawler already flagged; only has an effect paired with `-wc`.
- `-ws` — vulnerability scan (nuclei) against the consolidated list.

That same pipeline can be split into separate stages — for example, to review one stage's findings before deciding to run the next, or to run them in different time windows:

| # | Command | Depends on | Error if the dependency is missing |
|---|---|---|---|
| 1 | `collector-docker -d domain.com -r` | nothing — this is the starting point | — |
| 2 | `collector-docker -d domain.com -wd -wsd -vc -vp -vpw wordlist_vhost.txt` | `domains_alive.txt` from stage 1 | *"The -wd\|--webapp-discovery option requires -r\|--recon to discover alive domains first..."* |
| 3 | `collector-docker -d domain.com -we -ww wordlist_dirs.txt` | `webapp_consolidated.txt` from stage 2 | *"The -we\|--webapp-enum option requires -wd\|--webapp-discovery to discover web applications first..."* |
| 4 | `collector-docker -d domain.com -wc -wxc` | `webapp_consolidated.txt` from stage 2 (not stage 3) | *"The -wc\|--webapp-crawler option requires -wd\|--webapp-discovery to discover web applications first..."* |
| 5 | `collector-docker -d domain.com -ws` | `webapp_consolidated.txt` from stage 2 (not stage 3 or 4) | *"The -ws\|--webapp-scan option requires -wd\|--webapp-discovery to discover web applications first..."* |

**Each stage depends on the previous one having run against the same target — that's a data dependency, not a bug.** Each one checks whether the file it needs already exists in that target's most recent run (`create_directory_structure` automatically picks the most recent `recon_*/` that has the right file — see §3, step 7). Skipping a stage (for example, running stage 3 without ever having run stage 2 first) **does not hang or silently fail** — collector prints the exact error message from the column above and stops, before attempting anything. Running out of order isn't "collector doesn't work," it's the dependency check doing exactly what it's supposed to do.

Two caveats about splitting it into stages this way:

- **Stage 2 can't be split any further** — `-vc`/`-vp` require the **flag** `-wd` present in that same call (not an already-existing `webapp_consolidated.txt`), unlike stages 3-5. There's no way to run vhost discovery in a separate call reusing a previous `-wd`; they always have to go together.
- **Running stages 4/5 separately from 3 covers fewer URLs than running them together.** `-wc`/`-ws` alone only process `webapp_consolidated.txt`; they don't pick up the URLs stage 3 (`-we`) discovered via `robots.txt`/`sitemap.xml` (`robots_urls.txt`/`sitemap_urls.txt`). For full coverage including those URLs, run `-wc`/`-ws` **together** with `-we` in the same call: `collector-docker -d domain.com -we -ww wordlist_dirs.txt -wc -wxc -ws`.

### 5.3. Basic reconnaissance commands

Pure recon — only discovers subdomains, infra, ASN, IPs and runs nmap/Shodan. No HTTP traffic:

```bash
collector-docker -d example.com --recon
```

What you get: `domains_found.txt`, `domains_alive.txt`, `domains_without_resolution.txt`, `infra_*.txt`, `scan/nmap/nmap_scan.txt`, `scan/shodan/shodan_scan.txt`, `email_recon.txt`. A good first step to map the perimeter without generating noisy HTTP traffic.

Recon + web application discovery using the fixed-plain-HTTP port list (defined in `conf.d/functions.conf` as `webapp_http_ports`):

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection
```

What you get: everything from the previous command plus `webapp_consolidated.txt` (live HTTP(S) URLs) and `webapp/tech/` with fingerprinting headers. This is the typical entry point for any new target. **Note:** vhost discovery (`vhost_subdomains_strong.txt`, `etc_hosts_file.txt`) requires adding `-vc|--vhost-check` and/or `-vp|--vhost-probe` (the latter also needs `-vpw|--vhost-probe-wordlist`) — two independent flags, see below.

Recon + web application discovery **with vhost validation** (both `-vc` and `-vp` — either works alone too):

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection \
  --vhost-check --vhost-probe --vhost-probe-wordlist /opt/collector/support/runtime/wordlists/vhost-probe-names.txt
```

What you get: everything above plus `vhost_subdomains_strong.txt`, `vhost_subdomains_weak.txt` (from `-vc`), `vhost_probe_hits.txt` (from `-vp`), `etc_hosts_file.txt`. `vhost_check` probes every IP in `infra_ipv4.txt` using dual-tool (curl + httpx) cross-validation; `vhost_probe` tests a generic wordlist with a single tool (or `ffuf`, if enabled), confirming via reproducibility. STRONG (vhost_check) and any confirmed hit (vhost_probe) get injected into `/etc/hosts` and feed `webapp_consolidated.txt`; WEAK (vhost_check) is persisted for manual review only.

### 5.4. Intermediate commands

Directory and file enumeration against an existing recon (reuses the most recent `recon_YYYYMMDD/`):

```bash
collector-docker -d example.com --webapp-enum \
  --webapp-wordlists /opt/collector/wordlists/common.txt
```

What you get: `webapp/enum/` (gobuster + dirsearch), `robots_urls.txt`, `sitemap_urls.txt`, `webapp/aquatone/` (screenshots) and, if any `.git/` is exposed, `git-dumper` rebuilds the repository.

> **Wordlist paths are resolved inside the container.** The argument to `--webapp-wordlists` (and to `-s|--subdomain-brute`) is validated by a bash `[[ -s ... ]]` test that runs *inside* the container — so a plain host path like `~/my.txt` fails even though the file exists on the host. Stage the wordlist under `${WORDLISTS_DIR}` (default: `<root>/wordlists`, mounted at `/opt/collector/wordlists`) and pass the container-side path (as in the example above), or override `WORDLISTS_DIR=<dir-that-contains-your-file>` when invoking `collector-docker` so the wrapper mounts that directory instead.

JS crawler and parameter mining (also reuse):

```bash
collector-docker -d example.com --webapp-crawler
```

What you get: `webapp/javascript/` (de-obfuscated JS as `<name>.js`, plus the still-obfuscated `<name>.beautify.js` audit copy), `webapp/params/` (katana + waybackurls output), `webapp_js_secrets.txt` (hardcoded keys/tokens/JWTs) + `webapp_jwt_forged_tokens.txt` (forged HS256 tokens for any JWT whose RS256/ES256 signing host exposed its own JWKS), `webapp_js_params.txt` (parameters with sink classification), `webapp_js_api.txt` + `webapp_js_api_openapi.yaml` + `webapp_js_api_postman_collection.json` (the app's API calls reconstructed from the JS — import the Postman collection directly, or the OpenAPI spec into any client). Focus on finding injection vectors and mapping the API surface for the exploitation phase.

Standalone vulnerability scan (also reuse):

```bash
collector-docker -d example.com --webapp-scan
```

What you get: `scan/nuclei/nuclei_scan.result` and `nuclei_scan_diff.txt` against `webapp_consolidated.txt`.

Recon against a list of targets, in parallel (cron/mass scheduling) with scope filtering — **this is the right way to scale collector against multiple domains at once**, instead of firing off several manual `-d` runs:

```bash
collector-docker -dl /opt/collector/outputs/targets.list \
  --recon --webapp-discovery --webapp-short-detection \
  -el /opt/collector/outputs/exclude.list
```

What you get: the full pipeline per target, with an independent lock per domain and each target writing into its own `outputs/<domain>/recon_YYYYMMDD/`. `collector-docker` runs each target in its own **real, independent Docker container** (`collector-dl-<domain>`), not inside one container — and it's precisely because these are real containers, not threads in a script, that `-dl` scales: the degree of parallelism is controlled by `collector_domainlist_max_parallel` in `conf.d/operation.conf` (default `10`), lower it to `1` (serial) if the target's OSINT API rate limits require it, or raise it past `10` with caution (see the warning below). While it runs, the terminal shows a frame that refreshes every ~2s with what's running/queued/done instead of N containers' raw logs; follow a specific target with `docker logs -f collector-dl-<domain-with-hyphens>` (progress narration) or `tail -f outputs/<domain>/recon_*/log/recon_*.log` (full log). `collector-docker --shutdown domain-list` (or plain `--shutdown`, which also tears down everything else) stops and removes any still-running `collector-dl-*`, including after a Ctrl-C mid-list.

> **Warning:** above **10 parallel containers** (`collector_domainlist_max_parallel` > 10) it's common to see slowness and freezing. Each container runs heavy tools on its own (nmap, nuclei, `subdomains_recon()`'s ~60 OSINT sources already parallelized internally, etc.), and all of them compete for the same CPU, network, and Docker-daemon resources on the host running `collector-docker`. Raise this value incrementally and watch the machine's load before going past that threshold.

Before launching anything, `-dl` validates every target's DNS (A record): non-resolving domains are not run and are saved to `<stem>.skipped`, while resolving ones go to `<stem>.valid` and are the only ones started. If `<stem>.valid` or `<stem>.skipped` already exist, `-dl` refuses to start and prints the `rm -f` command — remove them before validating that list again. Only real container failures end up in `<stem>.failed` (a sibling ready for direct retry via `collector-docker -dl <stem>.failed ...`), and a failed target's newest `recon_YYYYMMDD/` directory is renamed `recon_YYYYMMDD.failed/` so it can't be mistaken for a good run.

While the list runs, the frame (refreshed every ~2s) prints the invoking command and collector's own banner at the top, followed by `Started: <timestamp>` and the "Running"/"Queued"/"Completed" lists; once it finishes, the same frame swaps the live status line for `Finished: <timestamp>` and `Total duration: <Xh Ym Zs>`. Any domain that fails (a non-zero exit code, or a container status that couldn't be confirmed after 3 consecutive `docker inspect` attempts — a Docker daemon under heavy load can return an empty read for a container that's still genuinely running) lands in the final summary **and** gets written to `<list-file-without-extension>.failed`, a sibling of the original list ready for a direct retry: `collector-docker -dl <list-file-without-extension>.failed ...`. Ctrl-C has two stages: the first signals "stop launching new targets" and lets whatever's already running finish on its own in the background, with a 5-second window to press it again; a second Ctrl-C within that window force-`docker rm -f`s only the containers from that specific invocation right away, without waiting for anything (and without writing a `.failed` file for that interruption).

Single URL (no subdomain recon, no nmap/Shodan, no vhost discovery):

```bash
collector-docker -u https://app.example.com \
  --webapp-wordlists /opt/collector/wordlists/common.txt
```

What you get: the full webapp pipeline (enum + robots + sitemap + crawler + nuclei + aquatone) limited to the given URL. Ideal for scopes restricted to a single application.

Two more flags narrow or redirect traffic rather than adding a pipeline stage: `-l|--limit-urls <n>` caps how many URLs `webapp_enum` actually tests (`functions/webapp_enum.sh`'s loop breaks once `urls_tested` reaches `limit_urls`) — useful to sanity-check a wordlist against a handful of URLs before committing to the full `webapp_consolidated.txt`. `-p|--proxy <ip:port>` routes every curl/httpx/gobuster/ffuf/git-dumper request made during the run (`webapp_discovery.sh`, `webapp_enum.sh`, `git.sh`) through that proxy — useful for inspecting collector's own traffic in Burp/mitmproxy or for staying on a controlled egress path.

### 5.5. Full collector command

End-to-end pipeline — recon + web discovery + vhost + enumeration + crawler + vulnerability scan — in a single shot:

```bash
collector-docker -d example.com \
  --recon \
  --webapp-discovery --webapp-short-detection \
  --vhost-check --vhost-probe --vhost-probe-wordlist /opt/collector/support/runtime/wordlists/vhost-probe-names.txt \
  --webapp-enum --webapp-wordlists /opt/collector/wordlists/common.txt \
  --webapp-crawler \
  --webapp-scan
```

What you get: **every** artifact described in section 4, including `llm-prompt.txt`, an updated `<domain>_history.csv`, and ingestion into `collector-results`. Add `--report-up` to this command if you also want the dashboard up afterward (see below) — it's typically left off for the cron/systemd (weekly) invocation, where only the per-artifact diff needs to hit the notification channel.

### 5.6. The dashboard — on-demand only, via `--report-up`

The dashboard never starts on its own. `collector` runs as the container's PID 1, so a dashboard merely left running in the background would be killed the instant the recon finishes and PID 1 exits — the kernel tears down the whole PID namespace the moment its init process dies, independent of `docker run --rm`. So the dashboard only ever comes up when `-ru|--report-up` is explicitly passed, and when it is, the container itself stays alive (detached, no `--rm`, port published) for exactly as long as the dashboard should keep serving:

```bash
# Dashboard alone, reading an earlier scan's results (no new recon):
collector-docker --report-up          # detached, http://0.0.0.0:8001, persists until stopped
collector-docker --shutdown           # stop from another shell

# Or combined with a fresh recon, same container:
collector-docker -d example.com --recon --report-up
collector-docker --shutdown           # stop when done
```

`--report-up` alone requires a `collector-results` inside `support/database/` (it aborts with a clear message otherwise, before even starting a container); combined with a recon, that recon is what creates the DB, so no such preflight applies. Either way it refuses to start when another instance is already running (via container-name collision + pidfile), and the dashboard's read paths are read-only — the Flask app opens the SQLite database with `mode=ro` (its only write path is the explicit domain delete documented at the end of this section). The wrapper names the container `collector-reconnaissance` (override via `COLLECTOR_CONTAINER_NAME=<name>` in the environment), which is what `--shutdown` targets on the host regardless of which of the two forms above started it (and regardless of whether the MCP server is also running there — see 5.7 below).

`--shutdown` must be used alone, **optionally followed by a scope**: `recon|url|report|mcp|domain-list|all` (no scope = `all`, today's behavior — tears everything down). Passing any other flag alongside it (a target flag, `--report-up`, anything) is rejected with a usage error instead of silently ignored. This is checked twice: by `collector-docker` on the host (before it even touches Docker) and by `collector` itself inside the container (so the rule holds even if you call `collector` directly, bypassing the wrapper). The `report`/`mcp` scopes are what this section and §5.7 below detail — stop just the dashboard or just the MCP server without tearing down the other.

Both Docker images (`Dockerfile-debian`/`Dockerfile-archlinux`) also declare a native Docker `HEALTHCHECK` (`--interval=30s --timeout=5s --start-period=15s --retries=3`) that runs `support/runtime/scripts/web_report_healthcheck.sh` inside the container. Since most containers this image runs are plain recon with no `--report-up`, the probe treats a missing dashboard pidfile (`support/web-report/run/web-report.pid`) as "nothing to check" and reports healthy — only a container that actually started gunicorn (via `-ru|--report-up`) has its `/health` genuinely curled, and only that container can ever go `unhealthy`. The status shows up in `docker ps`/`docker inspect`, not in any `collector-docker` command.

Without `--report-up`, nothing changes from a plain recon invocation: the container runs attached, uses `--rm`, and the dashboard port is never published — there's no dashboard to reach either way, so publishing the port would be pointless. When `--report-up` *is* passed and the host port is already bound, `collector-docker` now fails fast with a clear message instead of silently dropping the `-p` flag — a persistent, `--rm`-less container that never actually published its port would otherwise sit there uselessly.

Every setting that affects dashboard exposure lives in `conf.d/operation.conf` — `collector-docker` reads it rather than hardcoding its own values; a hardcoded `127.0.0.1`/`8000` only kicks in as a last resort if that file can't be found or read at all (a much rarer case than the normal operating default below). The port is split in two independent settings: `web_report_container_port` (default `8000`) is what gunicorn binds to *inside* the container, and `web_report_host_port` (default `8001`) is what gets published on the host side of `-p` — `collector-docker` reads both from the same file to build the `-p` mapping, and `web_report_host_port` falls back to `web_report_container_port` if left unset, so changing just one keeps the other in sync. The published address, `web_report_host_address`, **defaults to `0.0.0.0`** (published on every interface) — this is the one setting that controls whether another machine can reach the dashboard; set it to `127.0.0.1` to restrict it to the machine running collector instead, or to that machine's LAN/public IP to publish on one interface specifically — the printed URL always uses this same value, so it stays reachable from where you're opening it automatically. `web_report_container_address` in the same file is a different, container-internal setting (gunicorn's own bind address inside the container's network namespace) and does not need to change for this. `WEB_REPORT_HOST_ADDRESS`/`WEB_REPORT_HOST_PORT` environment variables exist only to override these for a single `collector-docker` invocation, taking priority over `conf.d/operation.conf` when set. `docker-compose.yaml` can't execute shell logic to read `conf.d/operation.conf`, so its `ports:` line carries its own `127.0.0.1`/`8000` fallback baked directly into the YAML (`${WEB_REPORT_HOST_ADDRESS:-127.0.0.1}:${WEB_REPORT_CONTAINER_PORT:-8000}`) — kept in sync with `operation.conf` by hand via `.env`, not read from it.

Note that `--report-up` names a single fixed container (`COLLECTOR_CONTAINER_NAME`, default `collector-reconnaissance`) and publishes a single fixed port — it's meant to run once, not multiple times in parallel. Running several recons at once against different domains is fine without `--report-up` (per-target lock + anonymous containers + a WAL-mode results DB make that safe); bring up one shared dashboard afterward to see all of them together.

The dashboard is not strictly read-only: its `Targets — latest run` table lets you select one or more domains and delete them after confirmation (`POST /targets/delete`), and the CLI equivalent is `-dd|--delete-domains d1,d2` (comma-separated, may be repeated; `-dd` must be used alone — `collector` rejects any other flag alongside it). Either path removes the domain's rows from every table (`findings`, `search_index`, `assets`, `recon_runs`, `monitor_runs`, `dns_history_hosts`, `dns_history_records`, `fdns_snapshots`, `targets`) and deletes `outputs/<domain>/` completely; the DB transaction commits before any filesystem removal, so a failed DB write leaves the outputs untouched. That is the only write the Flask app ever performs — every read path still opens SQLite with `mode=ro`.

Every target also has the `/targets/<domain>/correlation` page, which reads `correlated_domains` (the `sources/hdc.sh` source, which runs on every recon): accepted/review/total cards, accepted/review/all tabs, domain/signal/evidence filtering and pagination; the `domains_correlation_*.txt/.tsv` files are served through the `correlation_found`, `correlation_review`, `correlation_candidates`, `correlation_evidence` and `correlation_summary` kinds in `ARTIFACT_KINDS`, and the MCP tool `get_correlated_domains(domain, level?, q?, min_score?, page?, per_page?)` exposes the same rows.

Every target also has the `/targets/<domain>/monitor` page, which reads the DNS monitoring modules' tables (`-dh`/`-fs`, see `docs/dns-monitoring-modules-en-us.md`): module runs with status/counters, the host history with `all|active|gone` filtering and search, one host's record history (clicking an fqdn) and the FDNS snapshots (by date, with an option to include wildcard rows). Module artifacts (`dns_history_*.txt`, `dns_history_changes.txt`, `fdns_snapshot*.tsv`, `fdns_snapshot_diff.txt`) are served by `/targets/<domain>/monitor/<run_id>/<kind>` through their own whitelist (`MONITOR_ARTIFACT_KINDS`) — same rule as `ARTIFACT_KINDS`: only listed kinds are served. A database created before those tables existed reads as empty until the next module run applies the schema.

### 5.7. The MCP server — on-demand only, via `--mcp-up`

`support/mcp/collector-mcp.py` (see `support/mcp/MCP.md`) exposes collector's results as MCP tools for an agent client — including the six monitoring-module tools (`list_monitor_runs`, `get_dns_history`, `list_fdns_snapshots`, `get_fdns_snapshot`, `list_monitor_artifact_kinds`, `get_monitor_artifact`), which read `monitor_runs`/`dns_history_*`/`fdns_snapshots`. Normally an MCP client (Claude Desktop/Code) launches it itself over stdio — nothing in `collector`'s own CLI is involved. `-mu|--mcp-up` adds a second way to run it: as a long-lived `streamable-http` service managed exactly like the dashboard, for a client on another machine or just to keep it running independently of any one client's lifecycle.

`functions/mcp_server.sh` mirrors `functions/web_report.sh` point for point — same background/foreground dual-mode `run_mcp_server()`, same shared pidfile (`support/mcp/run/collector-mcp.pid`, mounted via `MCP_RUN_DIR`) so `--shutdown` can stop either launch mode, same `/proc/<pid>/cmdline` disambiguation to avoid mistaking container PID 1 for a stale pidfile's process, same SIGTERM→wait 5s→SIGKILL stop:

```bash
# MCP server alone:
collector-docker --mcp-up             # detached, http://0.0.0.0:8010, persists until stopped
collector-docker --shutdown           # stop from another shell

# Or combined with a fresh recon, same container, after --report-up's own dashboard if both are passed:
collector-docker -d example.com --recon --report-up --mcp-up
collector-docker --shutdown           # stops the whole container (both services)
```

One hard requirement unique to `--mcp-up`: `collector_mcp_transport` in `conf.d/operation.conf` must already be `"streamable-http"`, not the default `"stdio"` — stdio is a per-client subprocess with no network port, nothing for a background/foreground service to bind. `--mcp-up` refuses to start with a clear message naming the fix, checked both by `collector-docker` on the host (before touching Docker) and by `collector` itself inside the container (functions/mcp_server.sh's `run_mcp_server()`).

Ports follow the same container-vs-host split as the dashboard above: `collector_mcp_container_port` (default `8010`) is the port `collector-mcp.py` binds to *inside* the container; `collector_mcp_host_address`/`collector_mcp_host_port` (defaulting to `0.0.0.0`/`collector_mcp_container_port`) are what gets published and printed in the "MCP server is up" message. `MCP_HOST_ADDRESS`/`MCP_HOST_PORT` environment variables override the latter pair for a single invocation, same pattern as `WEB_REPORT_HOST_ADDRESS`/`WEB_REPORT_HOST_PORT`.

`--mcp-up` and `--report-up` share the SAME persistent container and name (`COLLECTOR_CONTAINER_NAME`) when both are passed — one container publishing both ports, not two containers. `collector-docker --shutdown` (no scope, or `all`) stops the whole container, both services included — `collector`'s own SIGTERM trap calls `stop_web_report` and `stop_mcp_server` first, so this is graceful, not a kernel SIGKILL. To stop just one of the two without touching the other, use `collector-docker --shutdown report` or `collector-docker --shutdown mcp`: the wrapper runs `docker exec <container> /opt/collector/collector --report-down` (or `--mcp-down`) — internal flags, not listed in `--help`, that exist solely for this surgical `docker exec` — instead of stopping the whole container. This is a narrower "stop just one service" mode coming back (an earlier `--mcp-down` did something similar before), now reintroduced through `--shutdown`'s scopes instead of standalone flags on `collector-docker`'s own CLI.

When combined with a recon target, ordering matters: `start_web_report` always runs before `start_mcp_server` at the tail of `domains_recon`/`url_recon` (see `functions/domains_recon.sh`/`functions/url_recon.sh`), so the dashboard's "is up" line reads before the MCP server's, regardless of which flag was typed first on the command line.

`--report-up --mcp-up` passed together with no target flag is handled specially in `collector`: both services start in the **background**, and `collector` holds the process open afterward (`_collector_hold_for_dashboard` + `_collector_hold_for_mcp_server`) rather than `exec`-replacing itself with either service in the foreground — there's no way to `exec`-replace PID 1 with two programs at once, so running both requires this background+hold shape regardless of how `--shutdown` stops them later.

### 5.8. Vhost-specific configuration (conf.d/functions.conf)

Vhost discovery has its own tuning section in `conf.d/functions.conf`. `vhost_baseline_samples`/`vhost_connect_timeout`/`vhost_max_time`/`vhost_prefilter_timeout`/`vhost_fingerprint_cluster_min` are shared by both tools; `vhost_check_*` only matters with `-vc|--vhost-check`, `vhost_probe_*`/`vhost_use_ffuf` only with `-vp|--vhost-probe`:

```bash
# vhost - performance tuning
vhost_baseline_samples=3           # independent samples (random host each) making up the "no such vhost" baseline
vhost_fingerprint_cluster_min=3    # candidates sharing a fingerprint before it's treated as a shared catch-all, not N vhosts
vhost_check_processes=16           # parallel workers for vhost_check (each worker runs one batch of names)
vhost_check_batch_size=20          # names per vhost_check worker (curl+httpx per name, hence smaller than the probe's)
vhost_probe_processes=50           # parallel workers for vhost_probe (lightweight single curl each)
vhost_probe_batch_size=50          # words per worker in vhost_probe (reduces fork overhead)
vhost_connect_timeout=3            # curl connect timeout for vhost (seconds)
vhost_max_time=5                   # curl max-time for vhost (seconds)
vhost_prefilter_timeout=3          # TCP pre-filter timeout (seconds) — skips ports that don't respond
vhost_use_ffuf="no"                # use ffuf for vhost_probe instead of bash loop (yes/no)
vhost_ffuf_threads=50              # ffuf threads when enabled
```

There is no vhost-specific port list: `vhost_check`/`vhost_probe` always use `webapp_port_detect` — the same list set by whichever webapp-detection flag the run picked (`-wsd`/`-wcp`/`-wld`).

Key behaviors controlled by these variables:

- **TCP pre-filter:** before brute-forcing a port, a fast TCP connect test (`vhost_prefilter_timeout`) discards ports that are closed — avoids thousands of wasted timeouts on the long port list.
- **Early-exit on dead baselines:** if every baseline sample (random host) returns status `000` (connection refused), that (IP, port) pair is skipped entirely.
- **Multi-sample baseline:** a single sample can't tell a stable default response apart from one draw of a page that varies per request (CSRF token, timestamp, request id) — in the latter case every candidate would look "different" from that one snapshot, flooding the output with false positives. `vhost_baseline_samples` samples (random host each) form a set instead; a candidate only counts as different if it matches **none** of the samples in that set, and is still re-probed once more (same question, same host) before being reported — a genuine vhost reproduces the same answer; noise usually doesn't.
- **Fingerprint-cluster dedup:** a target's "no such vhost" handler sometimes returns the exact same byte-identical page for every plausible-looking `Host` header — stable, so it clears the baseline+reproducibility bar for *every* candidate, but it's one generic page, not dozens of real applications. `vhost_dedupe_fingerprint_clusters()` (`functions/utils.sh`) drops every hit sharing an (IP, port, fingerprint) tuple hit by `vhost_fingerprint_cluster_min` or more distinct candidate hostnames — two or three real vhosts legitimately serving identical content (aliases of the same app) happens by chance; dozens of unrelated wordlist entries landing on the exact same bytes doesn't.
- **ffuf mode:** setting `vhost_use_ffuf=yes` replaces the Bash-loop probe with a single `ffuf` invocation per (IP, port) pair — orders of magnitude faster for large wordlists. `-fs` gets the comma-separated size list from every baseline sample, and each candidate that clears ffuf's filter is still re-verified (size + hash + reproducibility) before making it into the result. Falls back to the Bash loop if `ffuf` is not in PATH.

### 5.9. Progressive flow and resuming by stage

This section doesn't introduce any new artifact or rule — it's a quick-reference summary that gathers, into two tables and a list, flag combinations already documented in prose in §5.0, §5.1 and §5.3-5.8 above. (§5.2, immediately before this one, already walked through a guided example of chained stages — table **A** below details what each flag used there adds.) Where something was already explained in detail, the text below points back instead of repeating it.

**A. From the simplest command to the most complete**

Each row adds exactly one capability on top of the previous one. Confirm the real call order in `functions/domains_recon.sh` before assuming a new flag reorders an existing one — it doesn't; it only inserts one extra call at the point already documented at step 9 of the flow in §3.

| Command | What it adds over the previous row | New functions/artifacts |
|---|---|---|
| `collector-docker -d example.com --recon` | Starting point: pure perimeter recon | `subdomains_recon`, `github_secrets_scan`, `joining_subdomains`, `diff_domains`, `organizing_subdomains`, `infra_data`, `infra_cloud_provider_label`, `takeover_scan`, `asn_sweep`+`ptr_sweep`, `nmap_scan`, `shodan_scan`, `s3_bucket_scan` → `domains_found.txt`, `domains_alive.txt`, `infra_*.txt`, `infra_cloud_providers.txt`, `domains_takeover.txt`, `s3_buckets_found.txt`, `github_secrets_findings.txt`, `github_derived_wordlist.txt` |
| `... --webapp-discovery --webapp-short-detection` | Discovery of live web apps on the short port list | `webapp_alive`, `webapp_risky_content_scan`, `webapp_exposure_scan`, `graphql_introspection_scan`, `mcp_exposure_scan`, `webapp_security_headers_scan`, `webapp_cors_scan`, `webapp_http_methods_scan`, `build_consolidated_urls`, `webapp_tech` → `webapp_consolidated.txt`, `mcp_exposure_findings.txt`, `webapp_security_headers.txt`, `webapp_cors_findings.txt`, `webapp_dangerous_methods.txt`, `webapp_waf_detected.txt` |
| `... --vhost-check --vhost-probe --vhost-probe-wordlist <file>` | Vhost discovery (two independent flags, both here) | `vhost_check`, `vhost_probe` → `vhost_subdomains_strong/weak.txt`, `vhost_probe_hits.txt`, `etc_hosts_file.txt` (feeds back into `build_consolidated_urls`) |
| `... --webapp-enum --webapp-wordlists <file>` | Directory/file brute-force + screenshots | `webapp_enum`, `robots_txt`, `sitemap_xml`, `aquatone_screenshot`, `git_rebuild` (if any `.git/` is exposed) → `webapp/enum/`, `robots_urls.txt`, `sitemap_urls.txt`, `webapp/aquatone/` |
| `... --webapp-crawler` | JS crawler, parameter mining, reflection scan | `crawler_js` (+ `beautify_js_files`/`deobfuscate_js_files`/`scan_js_api`/`scan_js_secrets`), `crawler_params` (+ `scan_js_params`), `extract_internal_packages`, `dependency_confusion_scan`, `webapp_reflection_scan`, `webapp_open_redirect_confirm`, `spider_src` → `webapp/javascript/`, `webapp_js_secrets.txt` (curated tier) + `webapp_js_secrets_imported.txt`/`webapp_pii.txt` (other tiers), `webapp_js_params.txt`, `webapp_js_api*`, `webapp_reflection_candidates.txt`, `webapp_open_redirect_confirmed.txt` |
| `... --webapp-xss-confirm` | **Active exploitation, opt-in**: confirms with dalfox/sqlmap the candidates `webapp_reflection_scan` already flagged — doesn't re-scan the whole corpus | `webapp_xss_confirm` (dalfox), `webapp_sqli_confirm` (sqlmap) → `webapp_xss_confirmed.txt`, `webapp_sqli_confirmed.txt` |
| `... --webapp-scan` | Vulnerability scan against the consolidated list | `nuclei_scan`, `nuclei_scan_by_stack`, `nuclei_cve_enrich` → `scan/nuclei/nuclei_scan.result`, `nuclei_web_fuzzing.result`, `nuclei_cve_enrichment.txt` |
| `collector-docker --report-up --watch` (no target flag; every already-known target needs to have run at least once before, with any subset of the rows above) | Keeps the dashboard up and starts periodically re-running recon for **every** target already present in the `targets` table, reusing each target's own recon-shaping flags from its last run (persisted in `targets.last_recon_args`) — no need to re-invoke `collector-docker` every cycle | `start_web_report`, `_collector_watch_loop_start` → `_collector_watch_cycle` (every `watch_interval_hours`, default 24h in `conf.d/operation.conf`) fires `collector -d <target> <last flags>` per target |

The last row is the most complete combination in a different sense: it doesn't add one more scan stage, it adds automating the repetition of any of the stages above indefinitely, with no operator present.

**B. Resuming by stage — "I already did X, now I just want Y"**

Every reuse below depends on the most recent `recon_YYYYMMDD/` (or `url_YYYYMMDD/`) against the same target — `create_directory_structure` automatically picks the most recent one that has a `domains_alive.txt` (see §3, step 7). The error messages quoted are the literal text from `check_parameter_dependency()` in `functions/check_execution.sh`.

| I want to | Command | Depends on | Error if missing |
|---|---|---|---|
| Already ran `-r`, now just want `-wd` | `collector-docker -d example.com --webapp-discovery --webapp-short-detection` | `domains_alive.txt` from a previous `-r` | *"The -wd\|--webapp-discovery option requires -r\|--recon to discover alive domains first. Run with -r\|--recon to generate domains_alive.txt, then run web application discovery."* |
| Already have `-wd`, now just want `-wc` | `collector-docker -d example.com --webapp-crawler` | `webapp_consolidated.txt` from a previous `-wd` | *"The -wc\|--webapp-crawler option requires -wd\|--webapp-discovery to discover web applications first. Run with -wd\|--webapp-discovery (and -wsd, -wld, or -wcp) to generate webapp_consolidated.txt, then run crawler."* |
| Just want `-ws` (nuclei) against existing URLs | `collector-docker -d example.com --webapp-scan` | `webapp_consolidated.txt` from a previous `-wd` | *"The -ws\|--webapp-scan option requires -wd\|--webapp-discovery to discover web applications first. Run with -wd\|--webapp-discovery (and -wsd, -wld, or -wcp) to generate webapp_consolidated.txt, then run scan."* |
| Just want `-we` (directory/file fuzzing) in isolation | `collector-docker -d example.com --webapp-enum --webapp-wordlists /opt/collector/wordlists/common.txt` | `webapp_consolidated.txt` from a previous `-wd` **and** `-ww` on the same invocation | *"The -we\|--webapp-enum option requires -wd\|--webapp-discovery to discover web applications first..."* (missing `webapp_consolidated.txt`) or *"The -we\|--webapp-enum option requires at least one wordlist for directory and file discovery. Add -ww\|--webapp-wordlists /path/to/wordlist to specify wordlists for enumeration."* (missing `-ww`) |
| Just want the dashboard up against existing results, no new recon | `collector-docker --report-up` | an existing `collector-results` under `support/database/` | `run_web_report`'s message: *"${tag}: ${collector_db_name} not found at ${db}."* followed by *"no scan has completed on this outputs dir, so there is nothing to render."* (see §5.6) |
| Just want the MCP server, no recon | `collector-docker --mcp-up` | `collector_mcp_transport="streamable-http"` in `conf.d/operation.conf` (default is `"stdio"`) | *"${tag}: collector_mcp_transport is '${collector_mcp_transport}', not 'streamable-http'."* followed by the hint to fix the config (see §5.7) |
| `-sd\|--shutdown` used alone (optionally with a scope: `recon\|url\|report\|mcp\|domain-list\|all`) | `collector-docker --shutdown` (or `--shutdown report`/`mcp`/`recon`/`url`/`domain-list`) | nothing — stops whatever is up within the requested scope (`all` by default), a no-op for whatever is already stopped | combining it with any other flag is rejected: *"-sd\|--shutdown must be used alone, with no other parameters."* (checked both by `collector-docker` on the host and by `collector` inside the container — see §5.6) |
| Just run the DNS monitoring for the target (cron), no recon | `collector-docker -d example.com --dns-history` and/or `--fdns-snapshot` (combinable) | nothing — the module creates `outputs/<domain>/{history,fdns}_YYYYMMDD/` and writes to `collector-results` (see `docs/dns-monitoring-modules-en-us.md`) | *"You can only use -dh\|--dns-history and -fs\|--fdns-snapshot with -d\|--domain!"* when used with `-u` or `-dl` |
| Just validate config, no traffic generated | — | see **§5.1** (`-dr\|--dry-run`) — not repeated here | — |

**C. Flag dependency rules — quick reference**

- `-wd|--webapp-discovery` requires `-r|--recon` (or a `domains_alive.txt` from a previous `-r`) **and** a port-detection mode: `-wsd`, `-wld`, or `-wcp`.
- `-wc|--webapp-crawler`, `-ws|--webapp-scan`, and `-we|--webapp-enum` require `-wd|--webapp-discovery` (or a `webapp_consolidated.txt` from a previous `-wd`); `-we` also requires `-ww|--webapp-wordlists`.
- `-vc|--vhost-check` and `-vp|--vhost-probe` require `-wd|--webapp-discovery`; `-vp` also requires `-vpw|--vhost-probe-wordlist`. The two are independent of each other — use either or both.
- `-dh|--dns-history` and `-fs|--fdns-snapshot` are only accepted with `-d|--domain` (rejected with `-u` or `-dl`) and run standalone (cron) or combined with `-r|--recon`; in the combined mode they run **inside** the recon, right after `joining_subdomains()` and before `organizing_subdomains()` — the names they discover today are seeded into `domains_found.txt` (`dns_history_seed_recon()`) and go through the same run's resolution/classification — see `docs/dns-monitoring-modules-en-us.md`.
- `-wxc|--webapp-xss-confirm` only fires when paired with `-wc|--webapp-crawler` — without the crawler there's no `webapp_reflection_candidates.txt` to confirm, so the flag simply has no effect on its own (there's no dedicated check rejecting the combination; the real gate is that `webapp_xss_confirm_check` is only consulted inside the crawler blocks in `functions/domains_recon.sh`).
- `-w|--watch` is only accepted paired with `-ru|--report-up` **and** no target flag (`-d`/`-dl`/`-u`) at all — any other combination is rejected: *"The -w\|--watch option requires -ru\|--report-up — a watch cycle is only useful while the dashboard container stays up to run it."*
- `-ru|--report-up` and `-mu|--mcp-up` alone (no target flag) trigger no recon at all — they only bring up the corresponding service against whatever already exists in `support/database/`.
- `-sd|--shutdown` must be used alone, optionally followed by a scope (`recon|url|report|mcp|domain-list|all`, default `all`) — any other flag alongside it is rejected with a usage error, checked both by `collector-docker` (host) and by `collector` (inside the container).

## 6. Further details

For the full reference of every flag, the wrapper's environment variables (`COLLECTOR_IMAGE`, `OUTPUTS_DIR`, `WORDLISTS_DIR`, `DATABASE_DIR`, `CONF_D_DIR`, `WEB_REPORT_HOST_ADDRESS`, `WEB_REPORT_HOST_PORT`, `MCP_HOST_ADDRESS`, `MCP_HOST_PORT`, `TZ`, `NOTIFY_CONFIG`), the `conf.d/*.conf` parameters (timeouts, threads, port lists, API keys, Cloudflare quick-tunnel options), the cron/systemd templates, the `projectdiscovery/notify` integration, the SQLite schema and ready-made queries, **see the `README.md` in the collector repository**.

> **Warning:** collector generates a significant amount of traffic. Use only against targets you have explicit authorization to test.
