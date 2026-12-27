# Implementation plan — hdc recall expansion (other possibilities)

`hdc v2` (`sources/hdc.sh`) already runs on every recon, with no flag, and has the **3 paths** combined: paid/history adapters (WhoisXMLAPI reverse whois `historic` + pagination, Shodan, Censys, FOFA, BuiltWith, SecurityTrails), local dataset/zone import (`hdc_zone_files`) and registration probe for non-resolving candidates (`hdc_probe_unresolved`). On the `c6bank.com` benchmark (2026-12-27) that produced **71 accepted + 8 review = 79 domains**, against `domaincount: 319` for CNPJ `31.872.495/0001-72` at Registro.br (a counter, not a list — see [`domain-correlation-en-us.md`](domain-correlation-en-us.md) §6).

This plan covers the **other sources** to attack the remaining gap: domains that do not resolve, are not in CT, do not link to each other and do not show up in brand permutations. The same principle as hdc v2 still applies: **new source = `hdc_pivot_*` function in `sources/hdc.sh` + signal/score in `conf.d/functions.conf` + offline test in `tests/test_hdc.sh`**, no new flag, no new table; everything lands in `correlated_domains` (accepted/review/candidates) with `signals`/`evidence`.

## 1. Possibilities and priority

| # | Source/pivot | How it works | Cost/key | Expected gain | Risk |
|---|---|---|---|---|---|
| 1 | Analytics/tag IDs | Search `GTM-WPNQXBF`, `UA-*`/`G-*`, `pub-*` (AdSense), `AW-*` (meta `pixel:`/`verify`) already extracted from seed/sibling domains on PublicWWW/SpyOnWeb/BuiltWith relationships | `publicwww.sh` source/key in `apis-recon.conf` (check whether the key is configured); SpyOnWeb scraping; BuiltWith paid | Medium-high: product/defensive sites share the group GTM/GA container | IDs shared with an agency/third party; require a 2nd signal or review |
| 2 | App stores (Play/Apple) | Find C6 apps by developer/package, extract privacy/site/description URLs and “other apps by the developer” | Keyless (HTML/JS), throttled | Medium: a product launched outside the main domain shows up on the app listing | Layout/ToS-sensitive scraping; cache and cap |
| 3 | GitHub / public code | Org `C6Bank`/repos + code search for domains, config/CI files, READMEs; reuse `sources/github.sh` as base | GitHub API (token/rate limit); keyless at low volume | Medium: internal configs mention product domains (`gondor.infra` already showed up on a `c6globalinvest` page) | Very noisy (forks, libs, examples); count only domains matching brand/family or with RDAP/DNS validation |
| 4 | ASN / inetnum / PTR | Registro.br reports `inetcount: 1` for `BANCO C6 S/A`; get the block through LACNIC+Registro.br RDAP/WHOIS and sweep PTR/reverse DNS, Shodan/FOFA/Censys `net:` | Keyless WHOIS/PTR + limited paid queries | Low-medium: C6 is Cloudflare/Akamai, but its own block may host API/VPN/services | Large/noisy ranges; low cap, only PTR matching brand/tenant |
| 5 | Recursive product-site crawl + JS + Wayback | Extend `link_pivot` to accepted/linked homepages (depth 1), pull hosts from JS bundles, `robots.txt`/sitemap and old links through Wayback CDX | Keyless; reuse `katana`/`spider`/`waybackurls`/`gau`/`robots-sitemap` | Low: testing product homepages pointed back to the same roots (`c6bank.com.br`, `c6beneficios`, `c6globalinvest`, `c6consig`, `c6imobiliario`, `premioc6`) | Little return; cap pages/hosts and time |
| 6 | OV/EV certificates by organization | Already covered by Censys/FOFA/Shodan/Netlas adapters (`cert O`/`org`) | Paid keys (some missing) | Low for C6: CDN/DV (Let's Encrypt/Cloudflare) with no `O` | Zero if DV; keep as auxiliary signal |
| 7 | Paid reverse whois/history + datasets | Add Whoxy, WhoisDS, DomainTools Iris and WHOIS history; use the already implemented WhoisXMLAPI `historic`; `.br` dataset with owner (commercial) through `hdc_zone_files` | Paid/license; keys in `conf.d/apis-recon.conf` | High — the only route to the ~319 `.br` and redacted/historical gTLDs | Cost; third-party data and LGPD/usage; adapter must report status (`auth_error`/`credit_error`/`disabled`) |
| 8 | Search-engine dorks (Bing/DDG) | Search quoted analytics ID/legal entity, product names, target `-site:` | Keyless scraping or existing Bing API (`sources/bing.sh`) | Low-medium: finds indexed product/partner sites | Blocks/captcha; noise; candidate/review only |
| 9 | Public/open lists and zones | Tranco/Crux/Common Crawl/URL lists and CZDS (gTLDs) feeding `hdc_zone_files`; never version the list | Free (CZDS needs approval) | Medium for gTLDs; low for `.br` (no owner) | Volume; filter by token/owner before creating candidates |

Not listed because already covered (or not worth it): DNS/TXT cluster (SPF/DMARC/DKIM/NS/MX), RDAP/WHOIS per domain, CT `crt.sh`, favicon/HTML fingerprint, permutations and ViewDNS by holder/email. Blind brute force on the 6M+ `.br` names through WHOIS/RDAP stays out: rate limits, Registro.br policy and cost without guaranteed return.

## 2. Implementation phases

### Phase 5 — keyless/cheap pivots over what hdc already collects

Goal: turn already-extracted identifiers (`analytics_ids`, links, meta tokens) and public sources into candidates with provenance.

- **`hdc_pivot_analytics`**: query each ID in `HDC_ANALYTICS` (GTM/GA/AdSense/AW) and verification `tokens`; PublicWWW when a key is available (reuse `websites/<query>/?export=csv&k=` format), SpyOnWeb scraping as fallback; extract domains from the response; signal `analytics_id` (proposed weight 70, review by default) with evidence `id=GTM-...;source=publicwww`. Cache per ID in `${HDC_WORK}`; respect `hdc_analytics_max_queries`.
- **`hdc_pivot_appstores`**: find apps by target name/developer (Play Store HTML + Apple Search API `itunes.apple.com/search` or lookup); extract URLs/domains from listings and privacy links; signal `app_store_link` (60) with `app=<package/name>`; cap `hdc_appstore_max_apps`.
- **`hdc_pivot_github`**: find org/repos by target name (`api.github.com/orgs/<org>/repos`, code search if `github_token` is available), download README/config files and extract domains matching brand/family; signal `github_ref` (50); cap `hdc_github_max_repos`; ignore `*.github.io`, `github.com` and third-party domains without a brand match.
- **`hdc_pivot_weblinks`**: deepen `hdc_profile_links` on accepted/linked (`hdc_crawl_max_hosts`, depth 1), pull hosts from `<script src>`, `robots.txt`, sitemap and Wayback CDX (`web.archive.org/cdx/search/cdx?url=...&output=txt&fl=original&collapse=urlkey&limit=...`); signal `wayback_link`/`js_link` (40) for review; also feed the family tokens.
- **Dorks** (`hdc_pivot_search`): use `bing.sh`/DuckDuckGo HTML for `"<analytics_id>"`, `"<owner legal name>"`, `"<product>"` with seed `-site`; signal `search_ref` (40); short cap and backoff.

Each pivot: function in `sources/hdc.sh`, called in `hdc_src()` after `hdc_profile_web`/`hdc_profile_links` (analytics/appstores/github/search) or after `hdc_build_name_tokens` (weblinks), status in `${HDC_WORK}/status_<source>`, weights `hdc_w_*` in `conf.d/functions.conf`, offline fixture tests in `tests/test_hdc.sh`.

Phase 5 acceptance: all pivots fail soft (HTTP 403/429 → `source-error` + status, never break hdc); no new candidate enters `accepted` on a single signal below weight 80; `domains_correlation_summary.txt` lists the new statuses; run on `c6bank.com` in scratch and compare against the 71+8 baseline (no existing accepted lost; new ones in review/auditable evidence).

### Phase 6 — ASN/inetnum/PTR

- **`hdc_pivot_inetnum`**: from `whois -h whois.registro.br <CNPJ>` (already read by `hdc_profile_org_counts`), capture `inetcount` and query LACNIC RDAP/WHOIS by holder/CNPJ; extract CIDR blocks; for each block (cap `hdc_inetnum_max_ips`, low default), run a PTR sweep (`dig -x` in batches with `xargs -P`, reusing `sources/ptr-sweep.sh` pattern) and optionally Shodan/FOFA `net:<cidr>` when a key exists; signal `asn_own` (90, accepted) for a domain whose PTR/name matches brand/tenant and `ptr_own` (50) for the rest.
- Guardrails: never sweep a block above the cap; skip CDN/Cloudflare/Akamai; record evidence `cidr=...;ptr=...`; short timeout.
- Acceptance: test with synthetic block and PTR fixture; `c6bank.com` shows `inetcount` and blocks in the summary; no third-party PTR enters accepted without brand/owner validation.

### Phase 7 — paid providers/historical datasets

- Generalize `hdc_provider_*`: new keys in `conf.d/apis-recon.conf(.example)` (`whoxy_api_key`, `whoisds_dataset_path`/`whoisds_api_key`, `domain_tools_api_key` etc., empty by default), never hardcoded; every adapter health-checks → `status_<provider>` (`ok(q=N)`, `auth_error`, `credit_error`, `disabled`) and logs `source-error` on failure.
- **WhoisXMLAPI**: keep paginated `historic` reverse whois; add per-domain WHOIS history when plan/credential allows (to reveal old owner/email of a gTLD candidate) and reverse DNS by NS as a pivot.
- **Whoxy/DomainTools/WhoisDS**: reverse whois adapters by name/email/CNPJ and dump import; terms come from `HDC_OWNERS`/`HDC_EMAILS`/`HDC_CNPJS`; results enter as `reverse_whois_holder`/`reverse_whois`.
- **`.br` dataset with owner**: document in the manual/plan the format accepted by `hdc_zone_files` (`domain<TAB>owner<TAB>cnpj`, `.txt`/`.gz`) and a normalization script under `support/runtime/scripts/` (never version data); with the full list + CNPJ, the 319 `.br` enter through `zone_owner`.

Phase 7 acceptance: with an invalid/absent key nothing changes (explicit status, no fake “0 results”); with a synthetic response fixture, pagination/parse/dedupe pass tests; usage manual and `docs/domain-correlation-*` updated with the new adapters/keys.

### Phase 8 — consolidation, dashboard and operations

- Expose new signals on `/targets/<domain>/correlation` (it already shows `signals`/`evidence`; check filters and cards) and in `llm-prompt.txt`/MCP (`get_correlated_domains` schema unchanged).
- Add an operational recipe to `docs/domain-correlation-*` and `README.md`: how to enable optional keys, where to put `hdc_zone_files`, what to expect from each source (including “Registro.br cannot list the 319”).
- Run the C6 benchmark after each phase, record accepted/review and attach evidence; keep `tests/` + shellcheck + CI green; bash 3.2 on the host.

## 3. Out of scope / decisions kept

- **No new flag** for hdc: it stays autonomous in `sources/hdc.sh`, called on every recon; new pivots are internal.
- **No new table**: `correlated_domains` + `targets` + `domains_correlation_*` artifacts already carry score/level/signals/evidence/first/last seen.
- **No mass brute force** on `.br` through WHOIS/RDAP; the route to the 319 is an external dataset (path 2) or paid reverse whois (path 1).
- **No third-party data versioned** (zone files/keys stay in `conf.d/apis-recon.conf` or configured local paths; `.example` only with placeholders).
- **No login/paywall/captcha bypass**; respect provider ToS/rate limits.

## 4. Open questions

- Which paid provider to unlock first: Whoxy/WhoisDS (historical `.com` base) or a `.br` list with owner (path 2)? The former closes gTLDs; the latter closes the 319 `.br`.
- PublicWWW/SpyOnWeb: use the collector's existing key or scraping only? Check ToS and per-ID result limits.
- App stores/GitHub: always on during recon or manual review on demand? (cost/noise vs recall).
- `analytics_id` weight: start in review (70) and promote to accepted when a 2nd signal exists (NS/owner/created/brand + another pivot) — measure on C6 before locking it.
