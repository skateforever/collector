# Horizontal domain correlation (hdc): what it was, why it broke, and what works today

Reference document on **horizontal domain correlation** — discovering other domains of the same organization/target beyond the root domain — covering **all TLDs** (gTLDs such as `.com`/`.bank` and ccTLDs such as `.br`/`.com.br`). It records what collector's old `hdc()` did, the evidence for why it stopped working over time, and the matrix of techniques that still work (including what can be verified for free). The `hdc v2` reimplementation is now implemented as an autonomous source in `sources/hdc.sh` (runs on every recon, no flag) — the design and contract are in §6.

## 1. What collector's `hdc()` was

Collector used to ship a horizontal correlation function, removed in commit `ee60a54` (Feb 2024) and moved to the `pentest-scripts` repository (`recon/`). It lived in `functions/domain_recon.sh` and, for one domain, ran this sequence:

1. **Live WHOIS (gTLD):** extracted emails from `Registrant Email` / `^e-mail` and the owner id (`^ownerid:` / `^Registry.Domain.ID:`).
2. **`.br` (Registro.br):** fetched an XSRF token at `registro.br/v2/ajax/payment/policy/com.br` and called `registro.br/v2/ajax/whois/?qr=<ownerid>` to read `Entity.DomainCount` (how many domains the CNPJ held).
3. **ViewDNS:** `viewdns.info/reversewhois/?q=<email>`, scraping the HTML (through `html2text`) for reverse whois by email.
4. **APIs:**
   - BuiltWith `Relationships` and `redirect1` (domains linked by tags/redirects);
   - SecurityTrails `POST /v1/domains/list` with `whois_email`, `ns`, `whois_organization` filters;
   - WhoisXMLAPI `reverse-dns.whoisxmlapi.com` (by NS) and `reverse-whois.whoisxmlapi.com/api/v2` (`mode: purchase`, `basicSearchTerms.include:[company]`).
5. **Validation and output:** `dig` A/AAAA on each candidate → `report/domains_correlation_found.txt`, `domains_correlation_ipv4.txt`, `domains_correlation_ipv6.txt`.

The WhoisXMLAPI endpoints still sit in `conf.d/apis-recon.conf(.example)` today (`whoisxmlapi_hdc_ns_url`, `whoisxmlapi_hdc_whois_url`) — leftovers from that function.

## 2. Why it broke (evidence collected on 2026-12-25)

Every leg of the old `hdc` depended on public data that either disappeared or went paywalled:

| Old leg | What changed | State verified on 2026-12-25 |
|---|---|---|
| gTLD WHOIS with `Registrant Email`/`Organization` | **ICANN Temporary Specification** (2018-05-25, GDPR) redacted registrant contact on `.com/.net/.org/...`; WHOIS became RDAP | `whois c6bank.com` returns only registrar (GoDaddy), dates, status and abuse; Verisign's RDAP returns only the `registrar` entity (`146`). The old `grep`s for email/org come back empty |
| `registro.br/v2/ajax/whois/?qr=<ownerid>` | Registro.br site revamped; endpoint removed | **HTTP 404** for `qr=31872495000172` (C6's CNPJ). Domain count per ownerid is no longer reachable there |
| ViewDNS reverse whois by email | Page turned into a freemium product: first **250** results without login, the rest needs an account; indexes historical WHOIS text | **Still responds** by owner name: `?q=BANCO C6` → `c6bank.com.br`, `c6consig.com.br`, `c6imobiliario.com.br` (owner "BANCO C6 S/A"). By **CNPJ** → `0`; by gTLD email (gone from WHOIS) → nothing; generic terms return noise (e.g. `registro.br` → 1,210 hits) |
| SecurityTrails `domains/list` (whois/ns filters) | Old API endpoint is no longer part of the current product (passive DNS/history oriented); the key in `conf.d/apis-recon.conf` is also expired | `GET /v1/account/usage` answers **401** "Please check user credentials"; `POST /v1/domains/list` → **401** |
| WhoisXMLAPI reverse-dns / reverse-whois | APIs exist but bill purchased credits (`mode:"purchase"`) | Current key: **401** "Access restricted. Check the credits balance or enter the correct API key" |
| BuiltWith `Relationships`/`redirect1` | Paid-plan features; key in the conf is empty | Not usable without a plan |
| Certificate `O` (Organization) and ASN-by-org | CDN-first targets (Cloudflare/Akamai) use **DV** certs (Let's Encrypt), with no `O`, and the CDN's ASN — there is no "organization" to pivot on | `crt.sh?q=BANCO C6` → empty (`q=` only searches certificate names); Shodan `ssl.cert.subject.organization:"C6 Bank"` → **0**; `org:"C6 Bank"` → **0** (C6 sits behind Cloudflare/Akamai, NS `*.ns.cloudflare.com`, MX Google Workspace) |

Summary: four of the old `hdc`'s legs relied on **live WHOIS** (redacted on gTLDs since 2018), on **scraped endpoints** (dead/limited) or on **paid APIs** (out of credits). What survived is the `.br` leg via *owner name* plus DNS validation — which only works where public identity data exists (ccTLDs) or where you pay for a historical database.

## 3. Techniques that work today (for any TLD)

The goal — recovering the target's whole portfolio (the case in point: C6's 400+ domains spread across `.com`, `.com.br`, `.bank`, `.io`, etc.) — does not come from a single query. It comes from **independent signals summed and scored**. No single signal (same registrar, same CDN IP) is a conclusion.

### 3.1 Registration identity (WHOIS/RDAP)

- **`.br`:** `whois -h whois.registro.br <domain>` and `https://rdap.registro.br/domain/<domain>` still publish the **owner** (`BANCO C6 S/A`), the **full CNPJ** (`ownerid: 31.872.495/0001-72`; in RDAP it is the entity handle, digits only) and the responsible person. It is the strongest identity datum available for free — but only per domain (no lookup by name at Registro.br).
- **gTLD:** what remains is registrar, dates (created/expires), status, NS, DNSSEC and abuse contact. Good to *score a candidate* (same creation window + same registrar), never as identity.
- **Other ccTLDs:** `.de`, `.cn`, `.jp`, `.pt`, `.it`, `.es`, `.uk` etc. publish varying degrees of holder data in WHOIS/RDAP — always worth querying (`rdap.org/domain/<d>` redirects to the TLD's RDAP).
- **CNPJ → legal name:** `https://brasilapi.com.br/api/cnpj/v1/<cnpj-digits>` (or OpenCNPJ/CNPJ.ws). The **8-digit root** (`31.872.495`) groups the establishments of one company.
- **Historical data:** for gTLDs, identity only exists in **historical WHOIS** databases (see 3.2).

### 3.2 Reverse whois (current data for ccTLDs; historical for gTLDs)

- **Free / scrape (TOS-sensitive, limited):** ViewDNS by **owner name** (`.br` works; first 250 results; throttle).
- **Paid:** WhoisXMLAPI Reverse Whois v2 (`searchType: current|historical`, `basicSearchTerms.include` with email/org), Whoxy (RRP), DomainIQ, DomainTools Iris, Whoisology. For `.com/.net/.org` it is the only way to search by email/org — over historical data, not live WHOIS.
- **Validation:** re-query each candidate in WHOIS/RDAP (same `owner`/`ownerid` on ccTLDs; coherent window/registrar on gTLDs).

### 3.3 DNS/TXT (keyless — run before any API)

```bash
dig +short NS     <d>        # own NS (ns1.<brand>.com.br) = strong cluster; exclude cloudflare/aws/azure/akamai/google
dig +short MX     <d>        # own MX (mail.<brand>.com.br)
dig +short TXT    <d>        # SPF include, MS=ms... tokens, google-site-verification
dig +short TXT    _dmarc.<d> # rua=/ruf= mailboxes of the group
dig +short CNAME  selector1._domainkey.<d>   # Microsoft 365 tenant (*.onmicrosoft.com)
dig +short CAA    <d>
```

Strong signals: SPF `include:` pointing at a non-provider domain; `rua=`/`ruf=` in a sibling domain; the same verification token (`MS=ms…`, `google-site-verification=…`) on several domains; the same `*.onmicrosoft.com` tenant in DKIM; NS/MX under the brand's own domain. On c6bank.com.br: SPF only Google/Outlook (provider — no lead), DMARC `rua=mailto:csirt@c6bank.com`, DKIM `selector1` → `futureinvest.onmicrosoft.com` (the group's tenant name — good pivot and good corporate OSINT), `MS=ms67381282` (reusable token).

### 3.4 Certificate Transparency / TLS

- `crt.sh?q=%25.<d>&output=json` → subdomains, wildcards and **co-signed SANs** (a cert listing `*.brand.com.br` + `brand-pay.com.br` links both). `crt.sh` does **not** search the subject `O` field (tested: `q=BANCO C6` → empty).
- `O`/`OU` certificates (OV/EV): use an index carrying the full subject — Shodan `ssl.cert.subject.organization:"…"`, Censys `certificates.subject.organization`, FOFA `cert="…"`, Netlas, ZoomEye.
- **CDN/DV limitation:** a Cloudflare/Akamai target with DV certs has no `O` and no own ASN — those queries legitimately return 0 (C6 is the case). Also worth pivoting on a shared certificate (same SPKI/serial/issuer) and checking typosquats in CT after generating permutations.

### 3.5 ASN, netblock and passive DNS

- Org → netblocks: RDAP/RIPEstat/BGPView (or bulk `whois.cymru.com`). Netblock → PTR sweep (`dig -x`) → hostnames → domains.
- IP → domains: passive DNS (Shodan `ip:`, Censys, SecurityTrails, Farsight DNSDB), Shodan `hostname:`.
- Works when the target owns infrastructure (mail, VPN, staging, DC). Behind a CDN it yields nothing: C6's NS is Cloudflare and MX is Google Workspace — no brand netblock left.

### 3.6 Web fingerprints

- **Favicon hash** (mmh3) → Shodan `http.favicon.hash:<n>`, FOFA `icon_hash=`; body hash (Shodan `http.html_hash`).
- **Third-party IDs in HTML:** GA `UA-…`/`G-…`, GTM `GTM-…`, AdSense `pub-…`, Meta Pixel, Hotjar, OneTrust — the same ID on two domains is near-certain same owner. Search: FOFA `body="G-XXXX"`, Shodan `http.html:`, PublicWWW (paid), urlscan.io search API (`domain:`, `page.ip:`, `page.asn:`).
- **Verification tokens** (DNS or meta): `google-site-verification`, `msvalidate.01`, `facebook-domain-verification` — rare values act as fingerprints.
- **Ads and apps:** Google Ads Transparency Center, Meta Ad Library, store developer accounts, `/.well-known/apple-app-site-association` (AASA) and `/.well-known/assetlinks.json` list sibling domains of the same app.

### 3.7 Corporate OSINT

CNPJ root → other group companies (open registry data, CVM/Banco Central, SEC/EDGAR, press releases, M&A); GitHub org and **commit emails** (`git log` often leaks internal domains); npm/PyPI/Docker Hub; job posts; PDFs and manuals; insurance/phone certificates. On C6, the "futureinvest" tenant and `csirt@c6bank.com` are the concrete threads.

### 3.8 Permutations + validation

Large brands register hundreds of defensive variations: suffixed brands (`c6bankpay`, `c6bankconsig`), the brand across dozens of TLDs (the seed of 45 `c6bank.*` domains was already obtained this way in earlier collector runs), typos and homoglyphs. Generate with dnstwist/a homegrown wordlist, resolve A/AAAA, query RDAP for each and apply the signals above — defensive registrations are usually the bulk of the "400+".

## 4. How to score and validate

| Strength | Signals |
|---|---|
| **Strong** | same `ownerid`/CNPJ (ccTLD), same `onmicrosoft.com` tenant, same own NS/MX, same verification token, same GA/GTM/AdSense/Pixel, same favicon, co-signed SAN |
| **Medium** | same owner name on a ccTLD, SPF `include:` / DMARC `rua=` pointing at the sibling |
| **Weak (candidate queue only)** | same registrar, same creation window, same ASN/CDN/hosting |

Every correlation must keep its **provenance** (which signal linked the domain to the target) for human review; and the end destination is the normal recon pipeline (`domains_found.txt`), exactly what the old `hdc` already did on output.

## 5. The c6bank case (what the 2026-12-25 probes returned)

- **RDAP/WHOIS `.br`:** `owner: BANCO C6 S/A`, `ownerid: 31.872.495/0001-72`, `responsible: RENE MARCELO GONCALVES`; RDAP entities `31872495000172`, `FUITI`; NS `damon/joan.ns.cloudflare.com`; DNSSEC active.
- **CNPJ → legal name:** BrasilAPI returns `BANCO C6 S.A.` (São Paulo/SP).
- **Free reverse whois:** ViewDNS `q=BANCO C6` → `c6bank.com.br`, `c6consig.com.br`, `c6imobiliario.com.br`; `q=31.872.495/0001-72` → 0 (CNPJ not indexed).
- **DNS/TXT:** NS Cloudflare; MX Google Workspace; SPF only Google/Outlook; DMARC `p=reject; rua=mailto:csirt@c6bank.com; sp=none`; DKIM `selector1` → `futureinvest.onmicrosoft.com`; TXT `MS=ms67381282` + other random tokens; CAA empty.
- **CT/TLS/ASN:** `crt.sh?q=BANCO C6` empty; Shodan `ssl.cert.subject.organization:"C6 Bank"` = 0 and `org:"C6 Bank"` = 0 (CDN/DV).
- **APIs:** SecurityTrails 401 (expired key), WhoisXMLAPI 401 (no credits), BuiltWith/FOFA no key; Shodan ok (dev plan, 89 credits); urlscan `domain:c6bank.com` → 0 (not crawled).
- **Third-party linkage:** another domain (e.g. `c7bank.com`) with a CNAME to `c6bank.edgekey.net` is **not** a C6 domain — it is a third party pointing at their CDN; it does not belong in the set.

Takeaway for this target: with no OV/EV certs and no own infrastructure, enumerating the 400+ has to combine `.br` reverse whois by owner name + paid historical bases (WhoisXMLAPI historical/Whoxy) + CT/SAN + DNS/token/tenant clusters + corporate/app OSINT + validated permutations. None of these steps "guesses": each domain enters with the signal that links it to the group, and defensive gTLD registrations with no public identity can only be attributed through secondary signals (DNS, page, tenant) or stay as lower-confidence candidates.

## 6. hdc v2 implemented (`sources/hdc.sh`)

- **Autonomous source, no flag:** it is a `sources/` module called by `subdomains_recon()` on every recon (`-r`), alongside the other sources (no `-hc`/`--hdc`). Accepted domains go to `domains_correlation_found.txt` and are merged into `domains_found.txt` via `${tmp_dir}/hdc_output.tmp`; runs without `-r` (e.g. `-we`) are unaffected.
- **Keyless engine:** RDAP straight from the registry endpoint via the IANA bootstrap (`data.iana.org/rdap/dns.json`, with `flock` + spacing between requests; `rdap.org` starts returning 429/Cloudflare 1015 under fan-out and used to make candidates lose owner/registrar/date), extracting `fn`/`org`, emails, 14-digit CNPJ handles, registrar, creation/change dates, NS, events; entities with roles `registrar`/`abuse`/`reseller`/`billing` and privacy placeholders are never taken as owner. CNPJ → legal name via BrasilAPI, DNS/TXT cluster (SPF `include:`, DMARC `rua:`/`ruf:`, DKIM `selector1/2` → `*.onmicrosoft.com` tenant, verification tokens in TXT and `<meta>` — `MS=`, `google-site-verification=`, `msvalidate.01`, etc., own NS/MX, M365 tenant MX pointing at a known domain), `crt.sh` (SANs become sibling domains), web fingerprint (GA/GTM/AdSense/AW/pixel, meta tokens, favicon `mmh3` via `support/runtime/scripts/favicon_mmh3.py`, effective redirect URL).
- **Cluster signals (defensive/redacted domains):** `brand_variant` (brand, typos and short brand token — `c6bank`→`c6` — with suffixes/TLDs, e.g. `c6consig.com.br`, `c6imobiliario.com.br`), `ns_pair_own`/`ns_cluster` (shared Cloudflare nameserver pair — the pair is per account on Cloudflare, so defensive domains from the same owner share it; generic/parking pairs such as `domaincontrol.com`, `afternic.com`, `sedo.com`, `googledomains.com`, `*.awsdns-*` are ignored), `registrar_shared` (same registrar as the target/accepted domains), `created_cluster` (creation date within `hdc_cluster_create_days=180` days of a known domain, or same-day batch with ≥3 variants at the same registrar), `mx_tenant`, `redirect_own` and `favicon` (hash equal to the target's). This recovers redacted defensive registrations (e.g. `c6bank.capital/cash/credit/digital/investments/org/dev`, `6cbank.com` behind the `damon/joan` and `troy/imani` Cloudflare pairs, and same-batch GoDaddy ones like `c6bank.biz/site/store` + `c6consig.online`).
- **Permutations default-on:** `support/runtime/scripts/hdc_permute.py` combines the target brand + tenant/owner-derived tokens + suffixes/prefixes + TLDs + typos with a per-tier budget (brand → extra tokens → typos, so the `hdc_max_candidates` cap never cuts the highest-value candidates); only those resolving A enter the deep check and are scored like any other candidate.
- **Adapters (scrape + paid):** ViewDNS reverse whois via scraping (free, 1s throttle, `hdc_viewdns_max_queries`, default 4). Paid adapters reuse the keys/endpoints already in `conf.d/apis-recon.conf`: Shodan (`ssl.cert.subject.organization:"<owner>"`, `http.favicon.hash:<h>`, `http.html:"<id>"`), Censys platform (convert + query for `certificates.subject.organization`), FOFA (`cert="<owner>"`, `icon_hash="<h>"`), WhoisXMLAPI reverse whois (`whoisxmlapi_hdc_whois_url`, `searchType=current`), BuiltWith relationships (`rv2/api.json`), SecurityTrails (health check `/ping` only; the current API has no reverse-org pivot). Every adapter health-checks first: empty key → `disabled`; 401/no credits → `auth_error` + `log_source_error`, never a silent "nothing found".
- **Scoring, provenance and output:** per-signal weights in `conf.d/functions.conf` (`hdc_w_ownerid=100`, `hdc_w_owner_name=90`, `hdc_w_dkim_tenant=90`, `hdc_w_verif_token=90`, `hdc_w_ns_own=85`, `hdc_w_cert_org=85`, `hdc_w_favicon=80`, `hdc_w_html_tag=80`, `hdc_w_mx_own=80`, `hdc_w_san=70`, `hdc_w_reverse_whois=60`, `hdc_w_spf_include=45`, `hdc_w_dmarc_rua=45`), thresholds `hdc_accept_score=80` / `hdc_review_score=40`, caps `hdc_max_deep=300` / `hdc_max_html=60`, blocklist `hdc_provider_domains`. Output: `domains_correlation_found.txt` (accepted), `domains_correlation_review.txt`, `domains_correlation_candidates.txt` (weak), `domains_correlation_evidence.tsv` (`fqdn<TAB>score<TAB>signals<TAB>evidence<TAB>level`), `domains_correlation_ipv4.txt` and `domains_correlation_summary.txt` (profile: owners/CNPJ/emails/tokens/tenant/favicon/analytics + per-adapter status + counters).
- **Database and visualization:** `correlated_domains(domain, fqdn, score, level, signals, evidence, first_seen_run_id, last_seen_run_id, first_seen_at, last_seen_at)` table (PK `(domain,fqdn)`, `level` = `accepted`|`review`, SCD2 by `run_id=recon_YYYYMMDD`; weak candidates are not stored), cleaned by `-dd`/`db_delete_domains`; dashboard page `/targets/<domain>/correlation` (accepted/review/total cards, accepted/review/all tabs, domain/signal/evidence filter, pagination); artifacts `correlation_found`/`correlation_review`/`correlation_candidates`/`correlation_evidence`/`correlation_summary` in the `ARTIFACT_KINDS` whitelist; `llm-prompt.txt` includes the correlation files; MCP tool `get_correlated_domains(domain, level?, q?, min_score?, page?, per_page?)`.
- **Recall expansion (what was still missing to approach the real portfolio):** `link_pivot` extracts sibling domains linked from the target homepage (surfaces `c6beneficios.com.br`, `c6globalinvest.com`, `premioc6.com.br`, `c6consig.com.br`, `c6imobiliario.com.br`, and each label becomes a family token); `brand_variant` now covers the brand + family labels + short token (`c6`) + RDAP owner concatenations (`BANCO C6` → `bancoc6`). Permutations use `hdc_max_candidates` (6000 by default), ~80 TLDs/.br categories and per-tier budgets (exact tokens → `c6+suffix` → typos → `c6bank+suffix` → prefixes); bulk resolution uses `massdns` (fallback `dig_safe`) and the deep check prioritizes resolving `brand_variant`/strong-signal candidates. NS clustering now only counts Cloudflare account pairs; generic parking/hosting pairs (`spaceship`, `dns-parking`, `afternic`, `domaincontrol`, `registrar-servers`, etc.) never cluster. `hdc_profile_org_counts` queries `whois -h whois.registro.br <CNPJ>` and records the holder `domaincount` in the summary (e.g. `31.872.495/0001-72` = 319 .br domains; it is the measurable ceiling for one CNPJ, but Registro.br does not list the domains and forbids bulk collection). Identity is also enriched from the RDAP of sibling domains (`C6 Holding S.A.` shows up as administrative/technical contact of `c6consig`/`c6imobiliario`), and ViewDNS now queries legal names + emails; a holder-name hit becomes `reverse_whois_holder` (80). **Path 2 (local dataset/zone):** `hdc_zone_files` (`.txt`/`.gz`, one record per line, optional owner/CNPJ columns) filters by brand/family tokens, owner and CNPJ (`zone_owner`=100; `zone_match`=40). **Path 3 (registration probe):** `hdc_probe_unresolved` queries WHOIS for exact candidates with no A record (`whois_owner`=100 when the .br `ownerid`/CNPJ matches; `whois_registered` on other TLDs for the RDAP/cluster pass). The WhoisXMLAPI reverse whois adapter uses `searchType=historic` with `nextPageSearchAfter` pagination.
- **C6 benchmark (2026-12-25):** from the `c6bank.com.br` seed the base result is `c6consig.com.br` (CNPJ owner + reverse whois + SPF/DMARC/GTM), `c6imobiliario.com.br` (CNPJ owner + reverse whois) and `c6bank.com` (DMARC/DKIM tenant/GTM); from the `c6bank.com` seed, with the cluster signals, 26 accepted and 8 in review come out (run before the link/permutation expansion; with `link_pivot` + family tokens + ~80 TLDs + `massdns` the raw run reached 70, 65 after dropping 5 parking-NS false positives; in the 2026-12-27 run, with identity enrichment + ViewDNS by holder/email + registration probe: **71 accepted + 8 in review = 79**, adding `c6clubedebeneficios.com`, `c6kickpay.com`, `c6taggy-cartaodedebitodocarro.com`, `c6taggycartaodedebitodocarro.com`, `clubedebeneficiosc6.com`, `conexaoc6.com`, `kickc6pay.com`, `cartaodedebitodocarro.com`, `c6bank.net.br`, `c6bank.online`, `kickc6.com/.com.br`) — all 13 defensive domains named (`6cbank.com`, `c6bank.biz/capital/cash/credit/dev/digital/investments/org/store`, `cbank.biz`, `cbank.cash`) plus `c6bank.com.br`, `c6consig.com.br`, `c6consig.com/online`, `c6consignado.com`, `c6imobiliario.com/…br`, `c6pay.com.br`, `c6seg.com/…br`, `c6bank.co/finance/info/money/site`, `c6.finance`; the weaker-evidence ones (brand + GoDaddy only) stay in review: `cbank.biz`, `cbank.cash`, `c6.co`, `c6.digital`, `c6bank.io`, `c6consig.info`, `c6invest.com`, `c6investimentos.com`. WhoisXMLAPI and SecurityTrails logged as `auth_error` (401), FOFA/Censys/BuiltWith `disabled` (no key).

## 7. References

- Commit `ee60a54` — removal of `hdc()` from `functions/domain_recon.sh` (full history: `git show ee60a54^:functions/domain_recon.sh`).
- `conf.d/apis-recon.conf.example` — `whoisxmlapi_hdc_ns_url` and `whoisxmlapi_hdc_whois_url` (old hdc endpoints).
- Tools mentioned: RDAP (`rdap.org`, `rdap.registro.br`, `rdap.verisign.com`), `crt.sh`, ViewDNS reverse whois, WhoisXMLAPI, Whoxy, DomainTools Iris, Farsight DNSDB, SecurityTrails, Shodan, Censys, FOFA, Netlas, ZoomEye, urlscan.io, BrasilAPI (CNPJ), dnstwist.
- Probes of 2026-12-25 — commands and summarized responses in §2 and §5 (re-testable at any time; providers change behavior often).
