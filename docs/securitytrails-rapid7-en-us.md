# SecurityTrails, Rapid7 FDNS and collector — what each one is and what to use for pentesting

Supporting document to decide between `collector` and the two data sources it is most often confused with: the **SecurityTrails** API and the **FDNS (Forward DNS)** dataset from **Rapid7 Project Sonar**. It covers what each one is, what it would take to build an equivalent, the storage cost involved, and — the practical question — which of them suits day-to-day pentest work best.

## 1. Short verdict

For pentesting, `collector` is the most suitable — by a wide margin. It is the only one of the three that does **active and passive** recon against a target, with validation, run-to-run diffing, reporting and a local queryable database, at no per-query cost and without shipping client data to third parties beyond the OSINT APIs you choose to configure.

SecurityTrails is a **paid add-on**: it works as one of `collector`'s own 67 sources (`sources/securitytrails.sh`), and it has a single differentiator `collector` cannot reproduce on its own — DNS history from before you started running `collector` against that domain.

Rapid7 FDNS **is not usable for an engagement**: there is no per-domain query, it requires an account and has a download quota, and the file is the whole world (≈ 241 GB compressed per snapshot). For a specific target its coverage is worse than `collector`'s sources combined with active brute-force. It is bulk-research or "build your own passive sensor" material, not test material.

## 2. What each one is

### 2.1 SecurityTrails (commercial API)

- **Model:** paginated REST API. `APIKEY` header auth, per-plan rate limit and quota.
- **Scope:** point queries by domain or IP — subdomains (`/domain/{domain}/subdomains`, with `include_inactive=true`), DNS history, current DNS records, WHOIS and "IP neighbours".
- **Coverage:** whatever the company has seen since it started collecting. It brings real history and hosts that no longer resolve, but it does not see the target now — it resolves nothing against the target or its authoritative servers.
- **Delivery:** JSON. You integrate it into your own flow.
- **Cost:** subscription; you pay for access and query volume.

In `collector` it is already a ready source: `sources/securitytrails.sh` calls `${securitytrails_api_url}/ping` to validate the key and then `/domain/${domain}/subdomains?children_only=false&include_inactive=true`. The key lives in `conf.d/apis-recon.conf` (gitignored; template is `conf.d/apis-recon.conf.example`). With no key, the source simply does not run and the rest of the pipeline continues.

### 2.2 Rapid7 Open Data / FDNS (Project Sonar)

- **Model:** bulk dump, not a query API. `.json.gz` files published per record type, with `SHA1`, size and date.
- **Scope:** forward DNS responses for every name known to Project Sonar — `ANY`, `A`, `AAAA`, `TXT`, `MX`, `CNAME`, `NS`, `CAA`.
- **Coverage:** the whole world, but raw forward DNS: no WHOIS, no certificate, no HTTP, no company context. It is a snapshot of the moment of resolution.
- **Access:** public access closed on 2022-02-10 (stated reason: regulatory change tied to bulk IP data). Today it requires a Sonar Data / Rapid7 Insight account, and the API only lists studies and mints download URLs — with a default quota of 30 URLs per 24 h.
- **Delivery:** raw file.
- **Cost:** free in money, expensive in bandwidth, disk and ETL time.

### 2.3 collector (recon pipeline)

- **Model:** local Bash + Docker orchestrator running one engagement at a time. It is not a data source: it is what consumes sources and does work against the target.
- **Scope:** 67 modules under `sources/` (securitytrails, shodan, censys, fofa, netlas, fullhunt, crt.sh, certspotter, chaos, wayback, urlscan, commoncrawl, leakix, onyphe, intelx, virustotal, alienvault, rapiddns, hackertarget, dnsdumpster, whoisxmlapi, anubis, asn-sweep, ptr-sweep, ns-brute, zonetransfer, bruteforce, dns-mining, ...) and 9 scans under `scans/` (nmap, nuclei, takeover, graphql_introspection, s3_bucket_scan, mcp_exposure_scan, js_scans, shodan, acunetix).
- **What neither of the other two does:** active DNS enumeration, NS brute, zone transfer, ASN sweep and `/24` PTR sweep over infrastructure IPs, vhost check/probe, cert/TLS enumeration, crawler plus JS/secret mining, email recon, and the scans above. In other words: what FDNS delivers at world scale, `collector` discovers at small scope and actively — finding names that never appeared in any feed, at the cost of generating traffic and a footprint against the target.
- **Output:** consolidated, deduplicated artifacts per run under `outputs/<domain>/recon_YYYYMMDD/report/`, per-artifact diff against the previous run, a history line in `${recon_dir}/report/${domain}_history.csv` (`record_history`, in `functions/diff.sh`), idempotent ingestion into SQLite (`targets`, `recon_runs`, `findings`, `assets`, `search_index` FTS5), a web dashboard and an MCP server for LLM consumption.
- **Cost:** free and self-hosted; API keys are yours. The price is execution time and machine time.

## 3. Direct comparison

| Criterion | collector | SecurityTrails | Rapid7 FDNS |
| --- | --- | --- | --- |
| Category | recon orchestrator/pipeline | passive-data API | bulk dataset (dump) |
| Per-domain query | yes, as the target of a run | yes, paginated | no (download everything and filter) |
| History | only from your own runs (`record_history` + diff) | from before you existed | only if you keep snapshots |
| Active recon against the target | yes | no | no |
| Resolves/validates DNS | yes (`.valid`/`.skipped` pre-validation in `-dl`, canonical resolution) | no fresh resolution | yes, the day the scan ran |
| Coverage | one target at a time | global, on demand | global |
| Cost | free + your keys | subscription per plan | free, paid in bandwidth/disk/ETL |
| Client data | stays local (beyond the OSINT APIs used) | goes to a third party (the query) | not applicable |
| Output | report, artifacts, DB, dashboard, MCP | JSON | raw `.json.gz` |
| Typical use | pentest/bug-bounty engagement | enriching/checking a domain's past | research, your own global index |

## 4. What it would take to build your own "FDNS" — and the storage cost

### 4.1 What Rapid7 publishes today (2026-12-19 snapshot)

| File | Size (gzip) |
| --- | --- |
| `fdns_any.json.gz` | 92.5 GB |
| `fdns_a.json.gz` | 47.8 GB |
| `fdns_txt.json.gz` | 30.1 GB |
| `fdns_aaaa.json.gz` | 28.3 GB |
| `fdns_ns.json.gz` | 19.9 GB |
| `fdns_mx.json.gz` | 8.9 GB |
| `fdns_caa.json.gz` | 7.8 GB |
| `fdns_cname.json.gz` | 5.6 GB |
| **Total** | **≈ 241 GB** |

- ≈ 3–5 billion records per snapshot, about 1 billion for `A` alone (at 30–60 gzip bytes per record).
- Decompressed JSON: ≈ 1.45–2.41 TB per day; **≈ 530–880 TB per year** if kept raw. Unworkable for an individual.
- Disk is not the bottleneck; design is. Without normalizing, the data explodes.

### 4.2 A storage model that makes it viable

Assuming ≈ 3 billion FQDNs with some record and ≈ 3 billion active name→value pairs:

| Component | Model | Estimated size |
| --- | --- | --- |
| FQDN dictionary | sorted unique names, front-coded/columnar (10–20 B per name) | 30–60 GB |
| Current state | 1 row per name→value pair (8–16 B per pair) | 24–48 GB |
| SCD2 history | `valid_from`/`valid_to`; records only the **change** | 0.26–1.31 TB/year |
| *(for comparison)* | full normalized snapshot written daily | 13.1 TB/year |

Daily churn is what sets the history size: 2% change = 60 M rows/day = 0.7 GB/day = 0.26 TB/year; 5% = 1.8 GB/day = 0.66 TB/year; 10% = 3.6 GB/day = 1.31 TB/year. So **a full year of versioned history fits in under 1 TB**, as long as the model is dictionary + interval-versioned state rather than "one snapshot per day".

Rules that make the math hold:

- Deduplicate values by id: IP as `UInt32`/`UInt128` (4/16 B), CNAME as `name_id`.
- Normalize every name to A-label (punycode, lowercase) before it enters the dictionary.
- Store the registrable domain (eTLD+1 via Public Suffix List) alongside the name, for grouping and suffix queries.
- Suffix index (reversed name `com.example.foo`) and reverse index (IP → names) — two extra tables, not a new database.

### 4.3 Ingestion and resolution

- **Ingestion:** 2 TB of JSON per day = 22–28 MB/s sustained 24/7. `gunzip` does ~200–400 MB/s per core and a real parser (Go/Rust/compiled Python) ~200 MB/s per core. A 16-core box with NVMe and 1 Gbps keeps up. What kills you is `jq` in a loop (tens of MB/s per core) — use a real parser or DuckDB reading the `.json.gz` directly.
- **Name universe** (this is the real asset; the dump is useless without something to resolve):
  - CT logs: free and unlimited. Let's Encrypt alone issued ~10 million certificates in a single day (2025 figure); across the ~85 public logs, after dedupe a few million new names per day remain — ~1–2 billion names per year. Cheapest and most legitimate path.
  - zone files (ICANN CZDS, per TLD) + crawl (Common Crawl) + third-party lists.
  - your own passive data (resolver logs) and licensable datasets (Farsight DNSDB, OpenINTEL, CIRCL pDNS, WhoisXMLAPI).
  - active: per-domain brute-force/NSEC walk — exactly what `collector`'s `ns-brute`, `dns-mining`, `bruteforce` and `zonetransfer` modules already do per target.
- **Daily re-resolution:** 3 billion names at 90k qps (ZDNS with an external resolver, measured; MassDNS claims up to 350k qps) = 9.3 h (or 2.4 h). Requires your own Unbound fleet querying authoritative servers directly — not a public resolver, which rate-limits and whose usage policy forbids that volume.

### 4.4 What is genuinely hard

1. **Getting the data.** Public access to Project Sonar closed in 2022; today it is account + a 30-per-24h download URL quota. Otherwise you become the collector yourself, which brings item 2.
2. **Quality.** Wildcards and parking dominate FDNS: without wildcard filtering (resolve a random label under the zone and detect the same A/AAAA for everything), a large fraction of the dataset is repeated garbage. Add badly normalized IDN/punycode and parked domains.
3. **Indexes.** Suffix queries, reverse-by-IP, `first_seen`/`last_seen`, "new since date X" diff. That is columnar/time-series database work, not text-file grep.
4. **Legal.** "Every FQDN in the world" makes you a controller of IP data under GDPR/LGPD — the stated reason Sonar closed to the public. It requires access control, defined retention and a removal process.

## 5. What it would take to build your own "SecurityTrails"

On top of the above, SecurityTrails sells three things FDNS alone does not deliver:

1. **DNS history** — the SCD2 from 4.2. The model is cheap (~1 TB/year), but the value comes from **years** of continuous re-resolution; there is no shortcut to historical coverage.
2. **Historical WHOIS** — RDAP is free today, but `.com` records have been redacted since 2018 (GDPR); real history is precisely where SecurityTrails has a commercial edge. Daily RDAP snapshots of ~350–370 million domains = ~4,200 req/s, unworkable as stated; what people do is a weekly sweep with hash diffing, writing only changed rows.
3. **Query API** — key auth, quota and rate limit per plan, pagination, cache. The pattern already exists in `collector` at single-target scale (SQLite + FTS5 + `collector-mcp.py`); at billions of rows the store must be columnar (ClickHouse; DuckDB/Parquet for batch; Postgres only up to ~100–500 million rows; `collector`'s SQLite does not fit at that scale).

The economic point stands: for **one specific domain** you do not need a global index — you resolve it on the spot with brute-force + crt.sh + passive sources (`collector` already does this). A global index only pays for questions like "what existed in 2019 and is gone today" or "any domain the client asks about".

## 6. Which is most suitable for your pentest work

### 6.1 collector — the base, for every engagement

- Covers the whole cycle: passive (67 sources) + active (bruteforce, zone transfer, NS brute, ASN/PTR sweep, vhost, TLS, crawler/JS, scans) + validation + run-to-run diff + report + DB + dashboard + MCP.
- Zero cost and no dependency on a third-party plan; you only pay for the keys you choose to use.
- Client data and artifacts stay on your machine — which simplifies LGPD/contract questions and keeps the footprint under your control (`collector` is not "stealth" by nature; which active sources to run is your call).
- Weak spot: no history from before your first run against that domain, and any single source is shallower than the dedicated product.

### 6.2 SecurityTrails — paid add-on, only when the engagement justifies it

- Use it when the question is historical: "which subdomains existed on that domain in 2019?", "did this host point elsewhere?", "which inactive hosts still have a dangling CNAME (takeover)?". The `include_inactive=true` in the source answers much of that.
- Since it is already a `collector` source, adoption costs only the key in `conf.d/apis-recon.conf`; nothing else in the flow changes.
- It does not justify a subscription for a few engagements a month if you already run crt.sh + wayback + commoncrawl + the 67 sources: the increment is deep past, not present discovery.

### 6.3 Rapid7 FDNS — do not use it for engagements

- There is no per-domain query: the flow is downloading 241 GB per snapshot (or a subset by record type, still tens of GB) and filtering locally — only to find what crt.sh plus `collector`'s sources would have told you in seconds.
- It requires an account and respect for the download quota; the data is a snapshot of one date, with no history between snapshots.
- Its legitimate use is different: bulk research (DNS statistics, eTLD, internet measurement) or building your own passive sensor/index — and then the cost is item 4's, not an engagement task.

### 6.4 Quick decision

| Situation | Tool |
| --- | --- |
| Recon on a target (client or bug bounty) | `collector` |
| Confirming/expanding attack surface with validation and controlled footprint | `collector` (active sources: bruteforce, ns-brute, asn/ptr-sweep, vhost, takeover) |
| "What did this domain look like before I tested it?" | SecurityTrails (key in `conf.d/apis-recon.conf`, already integrated) |
| "I want every FQDN in the world from yesterday" | Rapid7 FDNS — a data project, not a pentest |
| "I want my own historical index" | the path in item 7 |

## 7. If you want history without paying per query — minimal path

1. Your own passive sensor: resolver logs + CT log ingestion (streaming). Best return for the least effort.
2. Columnar store with `names` (dictionary) + `observations` in SCD2 — the numbers from 4.2 (under 1 TB/year).
3. Daily re-resolution of the CT delta only + weekly full sweep of your universe.
4. Expose it as a local read-only source (`/subdomains?domain=`, `/history?domain=&from=`, `/ip?addr=`) and plug it into `collector` as one more `sources/*.sh`, with a route in `collector-mcp.py`.
5. Scope assumed up front: "the history of **my** universe", not "every FQDN in the world". Covering the world means continuously resolving tens of billions of names — that is the Rapid7/SecurityTrails business, not a side project; and it is what they themselves had to close to the public.

## 8. Legal and scope notes

- Project Sonar closed public access on 2022-02-10 citing a regulatory shift tied to IP data being present. Any project storing "every FQDN in the world" takes on the same exposure (GDPR/LGPD): IP and hostname are personal data in some jurisdictions.
- During an engagement, `collector` uses your keys against third-party APIs — the query itself already leaves your infrastructure. Respect the scope authorized in the contract and limit active sources accordingly.
- Client data (artifacts, DB, history CSV) must follow your contract's retention policy; `collector` has explicit domain deletion (`-dd|--delete-domains` and the dashboard delete action) for that.

## 9. Numbers used and where they come from

- FDNS file sizes and download quota: `sonardata.rapid7.com/sonar.fdns_v2/` and `sonardata.rapid7.com/apihelp/` (2026-12-19 snapshot).
- Project Sonar's closure to the public and its volume history: Archiveteam wiki (`wiki.archiveteam.org/index.php/Project_Sonar`) and Rapid7's 2022-02-10 announcement.
- Certificate volume: Let's Encrypt / ISRG, 2025 report (~10 million certificates in one day).
- Bulk resolution throughput: ZDNS (~90k lookups/s with an external resolver, 2023 paper) and the ZDNS vs MassDNS comparison (MassDNS up to 350k qps).
- Storage model, churn and resolution times: this document's own arithmetic from the numbers above (3 billion names/pairs, 10–20 B per name, 8–16 B per pair, 2–10% daily churn).
