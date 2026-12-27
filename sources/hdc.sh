#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * hdc-src                                              #
#                                                           #
#############################################################
#
# hdc-src — horizontal domain correlation, run automatically on every
# recon (no CLI flag). Discovers domains belonging to the same
# organization as the target and scores them with provenance:
#
#   keyless : RDAP/WHOIS identity (ccTLD owner/CNPJ, gTLD metadata),
#             CNPJ -> legal name (BrasilAPI), DNS/TXT cluster
#             (SPF include, DMARC rua/ruf, DKIM onmicrosoft tenant,
#             verification tokens, own NS/MX), crt.sh SANs, HTML
#             fingerprints (GA/GTM/AdSense/AW IDs, meta tokens, favicon
#             mmh3) and brand/TLD/typo permutations.
#   scrape  : ViewDNS reverse whois by owner name (free, throttled).
#   paid    : Shodan (cert org / favicon / html), Censys (cert org),
#             FOFA (cert / icon_hash / body), WhoisXMLAPI reverse whois +
#             reverse dns, BuiltWith relationships. Each adapter is
#             health-checked first and logged as skipped/broken instead
#             of silently returning zero.
#
# Outputs (in the recon report_dir unless noted):
#   domains_correlation_found.txt      accepted domains (one per line)
#   domains_correlation_review.txt     medium-confidence domains
#   domains_correlation_candidates.txt weak candidates (not fed to recon)
#   domains_correlation_evidence.tsv   fqdn<TAB>score<TAB>signals<TAB>evidence<TAB>level
#   domains_correlation_ipv4.txt       fqdn<TAB>ipv4,ipv4...
#   domains_correlation_summary.txt    profile + adapter status + counters
#   ${tmp_dir}/hdc_output.tmp          accepted domains -> joined into
#                                      domains_found.txt by files.sh
#   SQLite correlated_domains table    (see collector-results.sql)
#
# Test hook: HDC_NO_AUTORUN=yes sources the file without executing.

HDC_AUTORUN="${HDC_NO_AUTORUN:-no}"

hdc_log(){
    [[ -n "${1:-}" && -n "${log_execution_file:-}" ]] || return 0
    echo "hdc: $*" >> "${log_execution_file}"
}

hdc_uc_norm(){
    # Normalize a person/company name for comparison: lowercase, strip
    # accents (cheap transliteration), keep alphanumerics only.
    local s
    s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    case "${s}" in
        *á*) s="${s//á/a}";; esac
    s="${s//à/a}"; s="${s//â/a}"; s="${s//ã/a}"; s="${s//ä/a}"
    s="${s//é/e}"; s="${s//ê/e}"; s="${s//è/e}"
    s="${s//í/i}"; s="${s//î/i}"
    s="${s//ó/o}"; s="${s//ô/o}"; s="${s//õ/o}"; s="${s//ö/o}"
    s="${s//ú/u}"; s="${s//ü/u}"
    s="${s//ç/c}"
    s="${s//[^a-z0-9]/}"
    printf '%s' "$s"
}

hdc_norm(){
    local d="${1:-}"
    d="${d#"${d%%[![:space:]]*}"}"
    d="${d%"${d##*[![:space:]]}"}"
    d="$(printf '%s' "${d}" | tr '[:upper:]' '[:lower:]')"
    d="${d#\*\.}"
    d="${d#http://}"
    d="${d#https://}"
    d="${d%%/*}"
    d="${d%%:*}"
    while [[ "${d}" == *. ]]; do d="${d%.}"; done
    printf '%s' "${d}"
}

hdc_valid_domain(){
    [[ "${1:-}" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$ ]] || return 1
    [[ "${1}" =~ \.[a-z]{2,}$ ]] || return 1
    return 0
}

hdc_base_domain(){
    local d
    d="$(hdc_norm "${1:-}")"
    local -a parts
    IFS=. read -r -a parts <<< "${d}"
    local n=${#parts[@]}
    (( n < 2 )) && return 0
    local tld="${parts[$((n - 1))]}"
    local sld="${parts[$((n - 2))]}"
    if (( n >= 3 )) && (( ${#tld} == 2 )) && [[ "${sld}" =~ ^(com|net|org|gov|edu|mil|co|ac|ind|art|blog|dev|app|inf|nom)$ ]]; then
        printf '%s.%s.%s' "${parts[$((n - 3))]}" "${sld}" "${tld}"
    else
        printf '%s.%s' "${sld}" "${tld}"
    fi
}

hdc_is_provider(){
    local d="${1:-}" p
    for p in "${hdc_provider_domains[@]:-}"; do
        [[ -z "${p}" ]] && continue
        if [[ "${d}" == "${p}" || "${d}" == *".${p}" ]]; then
            return 0
        fi
    done
    return 1
}

hdc_signal_weight(){
    case "${1:-}" in
        ownerid)              printf '%s' "${hdc_w_ownerid:-100}" ;;
        owner_name)           printf '%s' "${hdc_w_owner_name:-90}" ;;
        dkim_tenant)          printf '%s' "${hdc_w_dkim_tenant:-90}" ;;
        verif_token)          printf '%s' "${hdc_w_verif_token:-90}" ;;
        ns_own)               printf '%s' "${hdc_w_ns_own:-85}" ;;
        mx_own)               printf '%s' "${hdc_w_mx_own:-80}" ;;
        cert_org)             printf '%s' "${hdc_w_cert_org:-85}" ;;
        favicon)              printf '%s' "${hdc_w_favicon:-80}" ;;
        html_tag)             printf '%s' "${hdc_w_html_tag:-80}" ;;
        verify_meta)          printf '%s' "${hdc_w_verify_meta:-80}" ;;
        san_cooccur)          printf '%s' "${hdc_w_san:-70}" ;;
        reverse_whois)        printf '%s' "${hdc_w_reverse_whois:-60}" ;;
        builtwith)            printf '%s' "${hdc_w_builtwith:-60}" ;;
        corporate_ref)        printf '%s' "${hdc_w_corporate:-80}" ;;
        spf_include)          printf '%s' "${hdc_w_spf_include:-45}" ;;
        dmarc_rua)            printf '%s' "${hdc_w_dmarc_rua:-45}" ;;
        brand_variant)        printf '%s' "${hdc_w_brand_variant:-20}" ;;
        ns_pair_own)          printf '%s' "${hdc_w_ns_pair:-70}" ;;
        ns_cluster)           printf '%s' "${hdc_w_ns_cluster:-60}" ;;
        registrar_shared)     printf '%s' "${hdc_w_registrar:-30}" ;;
        created_cluster)      printf '%s' "${hdc_w_created_cluster:-40}" ;;
        mx_tenant)            printf '%s' "${hdc_w_mx_tenant:-70}" ;;
        redirect_own)         printf '%s' "${hdc_w_redirect:-80}" ;;
        link_pivot)           printf '%s' "${hdc_w_link:-80}" ;;
        reverse_whois_holder) printf '%s' "${hdc_w_reverse_holder:-80}" ;;
        whois_owner)          printf '%s' "${hdc_w_whois_owner:-100}" ;;
        whois_registered)     printf '%s' "${hdc_w_whois_registered:-0}" ;;
        zone_owner)           printf '%s' "${hdc_w_zone_owner:-100}" ;;
        zone_match)           printf '%s' "${hdc_w_zone_match:-40}" ;;
        *)                    printf '0' ;;
    esac
}

# hdc_add_candidate <domain-or-host> <signal> <evidence>
hdc_add_candidate(){
    local raw="${1:-}" sig="${2:-}" ev="${3:-}"
    local d base
    [[ -z "${raw}" ]] && return 0
    base="$(hdc_base_domain "${raw}")"
    [[ -z "${base}" ]] && base="$(hdc_norm "${raw}")"
    d="${base}"
    hdc_valid_domain "${d}" || return 0
    [[ "${d}" == "${HDC_DOMAIN}" ]] && return 0
    [[ "${d}" == *".${HDC_DOMAIN}" ]] && return 0
    hdc_is_provider "${d}" && return 0
    local n
    n="$(wc -l < "${HDC_CANDS}" 2>/dev/null || echo 0)"
    n="${n// /}"
    if (( n >= ${hdc_max_candidates:-6000} * 3 )); then
        return 0
    fi
    printf '%s\t%s\t%s\n' "${d}" "${sig}" "$(printf '%s' "${ev}" | tr '\t\n' '  ')" >> "${HDC_CANDS}"
}

hdc_http(){
    # hdc_http <outfile> <url> [max_time] -> http code on stdout
    local out="$1" url="$2" mt="${3:-${hdc_http_timeout:-20}}"
    local ua
    ua="$(get_user_agent 2>/dev/null || echo 'Mozilla/5.0')"
    curl -ksL --connect-timeout "${hdc_connect_timeout:-5}" --max-time "${mt}" \
        -A "${ua}" -o "${out}" -w '%{http_code}' "${url}" 2>> "${log_execution_file}"
}

hdc_http_meta(){
    # hdc_http_meta <outfile> <url> [max_time] -> "code<TAB>effective_url"
    local out="$1" url="$2" mt="${3:-${hdc_http_timeout:-20}}"
    local ua
    ua="$(get_user_agent 2>/dev/null || echo 'Mozilla/5.0')"
    curl -ksL --connect-timeout "${hdc_connect_timeout:-5}" --max-time "${mt}" \
        -A "${ua}" -o "${out}" -w '%{http_code}\t%{url_effective}' "${url}" 2>> "${log_execution_file}"
}

hdc_url_host(){
    # host part of a URL (scheme://host/path -> host)
    local u="${1:-}"
    u="${u#http://}"; u="${u#https://}"
    u="${u%%/*}"; u="${u%%:*}"; u="${u##*@}"
    printf '%s' "${u}"
}

hdc_rdap_bootstrap(){
    if [[ ! -s "${HDC_BOOT}" ]]; then
        curl -ksL --connect-timeout 5 --max-time 20 -o "${HDC_BOOT}" \
            "https://data.iana.org/rdap/dns.json" 2>> "${log_execution_file}" || true
    fi
}

hdc_rdap_fetch(){
    # hdc_rdap_fetch <domain> <outfile> [max_time] -> http code on stdout
    # Uses the registry's own RDAP endpoint from the IANA bootstrap map:
    # rdap.org's redirector rate-limits hard once workers fan out (429).
    local d="$1" out="$2" mt="${3:-20}"
    local tld="${d##*.}" base url code attempt=0 ua
    ua="$(get_user_agent 2>/dev/null || echo 'Mozilla/5.0')"
    if [[ "${tld}" == "br" ]]; then
        base="https://rdap.registro.br"
    else
        hdc_rdap_bootstrap
        base=""
        if [[ -s "${HDC_BOOT}" ]]; then
            base="$(jq -r --arg t "${tld}" '.services[] | select(.[0] | index($t)) | .[1][0] // empty' "${HDC_BOOT}" 2>/dev/null | head -1)"
        fi
        [[ -z "${base}" ]] && base="https://rdap.org"
    fi
    base="${base%/}"
    url="${base}/domain/${d}"
    local lock="${HDC_WORK}/rdap.lock"
    while (( attempt < 2 )); do
        attempt=$((attempt + 1))
        # Serialize + space out registry RDAP calls across the workers:
        # registries answer 429 (Cloudflare 1015) to bursts and the
        # candidate would lose its registrar / creation date silently.
        code="$(
            (
                command -v flock >/dev/null 2>&1 && flock 8
                sleep 0.2
                curl -ksL --connect-timeout 4 --max-time "${mt}" -A "${ua}" \
                    -o "${out}" -w '%{http_code}' "${url}" 2>> "${log_execution_file}"
            ) 8>"${lock}"
        )"
        if [[ "${code}" == "429" || "${code}" == "503" ]]; then
            sleep $(( attempt * 3 ))
            continue
        fi
        break
    done
    printf '%s' "${code}"
}

hdc_ns_pair_of(){
    # sorted NS host pair of a domain, lowercased, trailing dot stripped
    dig_safe NS "${1}" 2>/dev/null | tr '[:upper:]' '[:lower:]' | sed 's/\.$//' | sort -u | paste -sd, -
}

hdc_rdap_identity(){
    # Fetch RDAP for the seed domain and fill the identity profile files.
    local d="${HDC_DOMAIN}" json="${HDC_WORK}/seed_rdap.json" code out
    code="$(hdc_rdap_fetch "${d}" "${json}" 25)"
    if [[ ! -s "${json}" ]] || ! head -c 200 "${json}" | grep -q '{'; then
        hdc_log "rdap: no data for ${d} (HTTP ${code})"
        return 0
    fi
    out="${HDC_WORK}/seed_rdap.tsv"
    python3 "${HDC_SCRIPTS}/hdc_helper.py" rdap-extract "${json}" > "${out}" 2>/dev/null || true
    local tag val
    while IFS=$'\t' read -r tag val; do
        [[ -z "${tag}" ]] && continue
        case "${tag}" in
            owner)
                printf '%s\n' "${val}" >> "${HDC_OWNERS}"
                hdc_uc_norm "${val}" >> "${HDC_OWNER_NORM}"
                ;;
            email)
                printf '%s\n' "${val}" >> "${HDC_EMAILS}"
                ;;
            cnpj)
                printf '%s\n' "${val}" >> "${HDC_CNPJS}"
                ;;
            registrar)
                printf '%s\n' "${val}" >> "${HDC_REGISTRARS}"
                ;;
            created)
                printf '%s\n' "${val}" >> "${HDC_CREATED}"
                ;;
        esac
    done < "${out}"
    sort -u -o "${HDC_REGISTRARS}" "${HDC_REGISTRARS}" 2>/dev/null || true
    sort -u -o "${HDC_CREATED}" "${HDC_CREATED}" 2>/dev/null || true
    sort -u -o "${HDC_OWNERS}" "${HDC_OWNERS}"
    sort -u -o "${HDC_OWNER_NORM}" "${HDC_OWNER_NORM}"
    sort -u -o "${HDC_EMAILS}" "${HDC_EMAILS}"
    sort -u -o "${HDC_CNPJS}" "${HDC_CNPJS}"
    # owner CNPJ -> legal name via BrasilAPI (keyless)
    local cnpj legal
    while IFS= read -r cnpj; do
        [[ -z "${cnpj}" ]] && continue
        code="$(hdc_http "${HDC_WORK}/cnpj.json" "https://brasilapi.com.br/api/cnpj/v1/${cnpj}" 15)"
        if [[ -s "${HDC_WORK}/cnpj.json" ]]; then
            legal="$(jq -r '.razao_social // empty' "${HDC_WORK}/cnpj.json" 2>/dev/null)"
            if [[ -n "${legal}" ]]; then
                printf '%s\n' "${legal}" >> "${HDC_OWNERS}"
                hdc_uc_norm "${legal}" >> "${HDC_OWNER_NORM}"
                hdc_log "cnpj ${cnpj} -> ${legal}"
            fi
        fi
    done < "${HDC_CNPJS}"
    sort -u -o "${HDC_OWNERS}" "${HDC_OWNERS}"
    sort -u -o "${HDC_OWNER_NORM}" "${HDC_OWNER_NORM}"
}

hdc_profile_dns(){
    # Seed zone records -> profile tokens, tenant, sibling domains.
    local apex="${HDC_WORK}/seed_apex.tsv" tag val txt dmarc dkim sel tenant
    dns_apex_records_tsv "${HDC_DOMAIN}" "${apex}"
    hdc_ns_pair_of "${HDC_DOMAIN}" > "${HDC_SEED_NS_PAIR}" 2>/dev/null || true
    # TXT tokens / spf includes
    while IFS=$'\t' read -r _ tag val; do
        [[ "${tag}" == "TXT" ]] || continue
        grep -oE 'MS=ms[0-9]{4,}|google-site-verification=[A-Za-z0-9_-]+|facebook-domain-verification=[A-Za-z0-9]+|atlassian-domain-verification=[A-Za-z0-9_-]+|yandex-verification=[A-Za-z0-9]+' <<< "${val}" >> "${HDC_TOKENS}"
        if [[ "${val}" == v=spf1* ]]; then
            local inc
            for inc in $(grep -oE 'include:[^ ]+' <<< "${val}" | sed 's/^include://'); do
                local ib
                ib="$(hdc_base_domain "${inc}")"
                [[ -z "${ib}" ]] && continue
                hdc_is_provider "${ib}" && continue
                [[ "${ib}" == "${HDC_DOMAIN}" ]] && continue
                hdc_add_candidate "${ib}" "spf_include" "seed spf include:${inc}"
                printf '%s\n' "${ib}" >> "${HDC_PROFILE_DOMAINS}"
            done
        fi
    done < "${apex}"
    # DMARC rua/ruf
    dmarc="$(dig_safe TXT "_dmarc.${HDC_DOMAIN}")"
    if [[ -n "${dmarc}" ]]; then
        local mail dom
        for mail in $(grep -oE 'mailto:[^;, ]+' <<< "${dmarc}" | sed 's/^mailto://'); do
            dom="${mail#*@}"
            [[ -z "${dom}" ]] && continue
            dom="$(hdc_base_domain "${dom}")"
            hdc_is_provider "${dom}" && continue
            [[ "${dom}" == "${HDC_DOMAIN}" ]] && continue
            hdc_add_candidate "${dom}" "dmarc_rua" "seed dmarc mailbox:${mail}"
            printf '%s\n' "${dom}" >> "${HDC_PROFILE_DOMAINS}"
        done
    fi
    # DKIM Microsoft 365 tenant
    for sel in selector1 selector2; do
        dkim="$(dig_safe CNAME "${sel}._domainkey.${HDC_DOMAIN}")"
        if [[ "${dkim}" == *".onmicrosoft.com"* ]]; then
            tenant="$(sed -E 's/.*_domainkey\.([a-z0-9-]+)\.onmicrosoft\.com.*/\1/' <<< "${dkim}" | tr -d '. ')"
            if [[ -n "${tenant}" && "${tenant}" != *.[a-z]* ]]; then
                printf '%s\n' "${tenant}" > "${HDC_TENANT}"
                hdc_log "dkim tenant: ${tenant}"
            fi
        fi
    done
    sort -u -o "${HDC_TOKENS}" "${HDC_TOKENS}" 2>/dev/null || true
    sort -u -o "${HDC_PROFILE_DOMAINS}" "${HDC_PROFILE_DOMAINS}" 2>/dev/null || true
    # own infra domains = seed itself + profile domains
    { printf '%s\n' "${HDC_DOMAIN}"; cat "${HDC_PROFILE_DOMAINS}" 2>/dev/null; } | sort -u > "${HDC_OWN_DOMAINS}"
}

hdc_profile_web(){
    # Seed homepage HTML fingerprints, redirect target + favicon hash.
    local html="${HDC_WORK}/seed_home.html" meta code eff host base ua
    ua="$(get_user_agent 2>/dev/null || echo 'Mozilla/5.0')"
    meta="$(hdc_http_meta "${html}" "https://${HDC_DOMAIN}/" 15)"
    if [[ ! -s "${html}" ]]; then
        meta="$(hdc_http_meta "${html}" "http://${HDC_DOMAIN}/" 15)"
    fi
    if [[ ! -s "${html}" ]]; then
        meta="$(hdc_http_meta "${html}" "https://www.${HDC_DOMAIN}/" 15)"
    fi
    eff="${meta#*$'\t'}"
    if [[ -n "${eff}" && "${eff}" != "${meta}" ]]; then
        host="$(hdc_url_host "${eff}")"
        base="$(hdc_base_domain "${host}")"
        if [[ -n "${base}" && "${base}" != "${HDC_DOMAIN}" ]] && hdc_valid_domain "${base}" && ! hdc_is_provider "${base}"; then
            hdc_add_candidate "${base}" "redirect_own" "seed http redirects to ${eff}"
            printf '%s\n' "${base}" >> "${HDC_PROFILE_DOMAINS}"
            printf '%s\n' "${base}" >> "${HDC_OWN_DOMAINS}"
        fi
    fi
    if [[ -s "${html}" ]]; then
        python3 "${HDC_SCRIPTS}/hdc_helper.py" html-tags "${html}" > "${HDC_WORK}/seed_tags.txt" 2>/dev/null || true
        grep -E '^(ga|gtm|adsense|aw|pixel):' "${HDC_WORK}/seed_tags.txt" | sort -u > "${HDC_ANALYTICS}" || true
        grep -E '^verify:' "${HDC_WORK}/seed_tags.txt" | sed 's/^verify://' >> "${HDC_TOKENS}" || true
        sort -u -o "${HDC_TOKENS}" "${HDC_TOKENS}" 2>/dev/null || true
    fi
    curl -ksL --connect-timeout 5 --max-time 10 -A "${ua}" -o "${HDC_WORK}/favicon.bin" "https://${HDC_DOMAIN}/favicon.ico" 2>> "${log_execution_file}" || true
    if [[ -s "${HDC_WORK}/favicon.bin" ]]; then
        local size
        size="$(wc -c < "${HDC_WORK}/favicon.bin")"
        size="${size// /}"
        if (( size > 4 && size < 200000 )); then
            local h
            h="$(python3 "${HDC_SCRIPTS}/favicon_mmh3.py" "${HDC_WORK}/favicon.bin" 2>/dev/null || true)"
            [[ -n "${h}" ]] && printf '%s\n' "${h}" > "${HDC_FAVICON}"
        fi
    fi
}

hdc_profile_ct(){
    # Certificate Transparency names for the seed -> sibling base domains.
    local json="${HDC_WORK}/seed_ct.json" code attempt=0
    while (( attempt < 2 )); do
        attempt=$((attempt + 1))
        code="$(hdc_http "${json}" "https://crt.sh/?q=%25.${HDC_DOMAIN}&output=json" 20)"
        [[ -s "${json}" ]] && head -c 1 "${json}" | grep -qE '^\[|\{' && break
        sleep 2
    done
    [[ -s "${json}" ]] || return 0
    local host base
    jq -r '.[]?.name_value // empty' "${json}" 2>/dev/null | tr '\r' '\n' | tr ' ' '\n' | sed 's/^\*\.//' | sort -u > "${HDC_WORK}/ct_names.txt" || true
    while IFS= read -r host; do
        host="$(hdc_norm "${host}")"
        [[ -z "${host}" ]] && continue
        base="$(hdc_base_domain "${host}")"
        [[ -z "${base}" ]] && continue
        [[ "${base}" == "${HDC_DOMAIN}" ]] && continue
        hdc_add_candidate "${base}" "san_cooccur" "ct san:${host}"
        printf '%s\n' "${base}" >> "${HDC_SAN_DOMAINS}"
    done < "${HDC_WORK}/ct_names.txt"
    sort -u -o "${HDC_SAN_DOMAINS}" "${HDC_SAN_DOMAINS}" 2>/dev/null || true
}

hdc_profile_links(){
    # Sibling domains linked from the seed homepage (nav/product links such
    # as www.c6beneficios.com.br, c6globalinvest.com, premioc6.com.br): a
    # direct link from the org's own page is strong attribution, and the
    # linked labels become brand-family tokens for permutation expansion.
    [[ -s "${HDC_WORK}/seed_home.html" ]] || return 0
    python3 "${HDC_SCRIPTS}/hdc_helper.py" links "${HDC_WORK}/seed_home.html" \
        > "${HDC_WORK}/seed_links_hosts.txt" 2>/dev/null || true
    local host base label
    while IFS= read -r host; do
        [[ -z "${host}" ]] && continue
        base="$(hdc_base_domain "${host}")"
        [[ -z "${base}" ]] && continue
        hdc_valid_domain "${base}" || continue
        case "${base}" in
            *.ico|*.png|*.jpg|*.jpeg|*.svg|*.gif|*.js|*.css|*.woff|*.woff2|*.json|*.xml|*.txt|*.html) continue ;;
        esac
        hdc_is_provider "${base}" && continue
        [[ "${base}" == "${HDC_DOMAIN}" ]] && continue
        [[ "${base}" == *".${HDC_DOMAIN}" ]] && continue
        hdc_add_candidate "${base}" "link_pivot" "seed page links ${host}"
        printf '%s\n' "${base}" >> "${HDC_PROFILE_DOMAINS}"
        printf '%s\n' "${base}" >> "${HDC_OWN_DOMAINS}"
        label="$(printf '%s' "${base}" | cut -d. -f1)"
        # family tokens are brand-like labels (c6beneficios, premioc6, ...):
        # require a digit so asset/CDN hostnames never become brand tokens
        if [[ ${#label} -ge 4 && "${label}" == *[0-9]* ]]; then
            printf '%s\n' "${label}" >> "${HDC_FAMILY_TOKENS}"
        fi
    done < <(sort -u "${HDC_WORK}/seed_links_hosts.txt" 2>/dev/null)
    sort -u -o "${HDC_PROFILE_DOMAINS}" "${HDC_PROFILE_DOMAINS}" 2>/dev/null || true
    sort -u -o "${HDC_OWN_DOMAINS}" "${HDC_OWN_DOMAINS}" 2>/dev/null || true
    sort -u -o "${HDC_FAMILY_TOKENS}" "${HDC_FAMILY_TOKENS}" 2>/dev/null || true
}

hdc_enrich_identity(){
    # Harvest additional legal entity names / emails / CNPJs from the RDAP
    # of the linked sibling domains (e.g. c6consig/c6imobiliario expose
    # "C6 Holding S.A." as administrative/technical contact; that entity
    # name unlocks more ViewDNS reverse-whois matches).
    local d json out tag val n=0
    while IFS= read -r d; do
        [[ -z "${d}" || "${d}" == "${HDC_DOMAIN}" ]] && continue
        n=$((n + 1))
        (( n > ${hdc_enrich_max_domains:-12} )) && break
        json="${HDC_WORK}/enrich_rdap_${d//[^a-z0-9]/_}.json"
        hdc_rdap_fetch "${d}" "${json}" 12 >/dev/null 2>&1 || true
        [[ -s "${json}" ]] && head -c 100 "${json}" | grep -q '{' || continue
        out="${HDC_WORK}/enrich_rdap.tsv"
        python3 "${HDC_SCRIPTS}/hdc_helper.py" rdap-extract "${json}" > "${out}" 2>/dev/null || true
        while IFS=$'\t' read -r tag val; do
            [[ -z "${tag}" ]] && continue
            case "${tag}" in
                owner)
                    printf '%s\n' "${val}" >> "${HDC_OWNERS}"
                    hdc_uc_norm "${val}" >> "${HDC_OWNER_NORM}"
                    ;;
                email) printf '%s\n' "${val}" >> "${HDC_EMAILS}" ;;
                cnpj)  printf '%s\n' "${val}" >> "${HDC_CNPJS}" ;;
            esac
        done < "${out}"
    done < <(sort -u "${HDC_OWN_DOMAINS}" 2>/dev/null)
    sort -u -o "${HDC_OWNERS}" "${HDC_OWNERS}" 2>/dev/null || true
    sort -u -o "${HDC_OWNER_NORM}" "${HDC_OWNER_NORM}" 2>/dev/null || true
    sort -u -o "${HDC_EMAILS}" "${HDC_EMAILS}" 2>/dev/null || true
    sort -u -o "${HDC_CNPJS}" "${HDC_CNPJS}" 2>/dev/null || true
    hdc_log "identity enriched: $(paste -sd'|' "${HDC_OWNERS}" 2>/dev/null)"
}

hdc_pivot_zone(){
    # Local zone/domain-list import (path 2): files listed in
    # hdc_zone_files (plain .txt or .gz, one record per line) are filtered
    # by brand/family tokens, legal owner names and CNPJ digits. A line
    # carrying the target's CNPJ/owner name becomes zone_owner (100); a
    # token-only match becomes zone_match (40, validated by deep checks).
    local -a files=("${hdc_zone_files[@]:-}")
    [[ ${#files[@]} -eq 0 ]] && return 0
    local f brand matched="${HDC_WORK}/zone_matched.txt" needles="${HDC_WORK}/zone_needles.txt"
    local line d owner_hit digits linedigits out_n=0
    : > "${needles}"
    brand="$(printf '%s' "${HDC_DOMAIN}" | cut -d. -f1)"
    printf '%s\n' "${brand}" >> "${needles}"
    [[ -s "${HDC_FAMILY_TOKENS}" ]] && cat "${HDC_FAMILY_TOKENS}" >> "${needles}"
    [[ -s "${HDC_OWNERS}" ]] && awk 'length($0) >= 6' "${HDC_OWNERS}" >> "${needles}"
    if [[ -s "${HDC_CNPJS}" ]]; then
        while IFS= read -r c; do
            [[ -n "${c}" ]] && printf '%s\n%s\n' "${c}" "${c:0:2}.${c:2:3}.${c:5:3}/${c:8:4}-${c:12:2}" >> "${needles}"
        done < "${HDC_CNPJS}"
    fi
    sort -u -o "${needles}" "${needles}" 2>/dev/null || true
    [[ -s "${needles}" ]] || return 0
    : > "${matched}"
    for f in "${files[@]}"; do
        [[ -n "${f}" && -f "${f}" ]] || continue
        case "${f}" in
            *.gz) gzip -dc -- "${f}" ;;
            *)    cat -- "${f}" ;;
        esac | grep -iF -f "${needles}" 2>/dev/null | head -n "${hdc_zone_max_lines:-2000}" >> "${matched}" || true
    done
    [[ -s "${matched}" ]] || return 0
    local digits_line
    while IFS= read -r line; do
        [[ -z "${line}" ]] && continue
        d="${line%%$'\t'*}"
        d="${d%%,*}"
        d="${d%%;*}"
        d="${d%% *}"
        d="$(hdc_norm "${d}")"
        hdc_valid_domain "${d}" || continue
        hdc_is_provider "${d}" && continue
        owner_hit=no
        linedigits="$(printf '%s' "${line}" | tr -cd '0-9')"
        if [[ -s "${HDC_CNPJS}" ]]; then
            while IFS= read -r c; do
                [[ -n "${c}" && "${linedigits}" == *"${c}"* ]] && { owner_hit=yes; break; }
            done < "${HDC_CNPJS}"
        fi
        if [[ "${owner_hit}" == "no" && -s "${HDC_OWNERS}" ]]; then
            while IFS= read -r c; do
                [[ -n "${c}" ]] && grep -qiF -- "${c}" <<< "${line}" && { owner_hit=yes; break; }
            done < "${HDC_OWNERS}"
        fi
        if [[ "${owner_hit}" == "yes" ]]; then
            hdc_add_candidate "${d}" "zone_owner" "zone:${line:0:120}"
        else
            hdc_add_candidate "${d}" "zone_match" "zone token hit"
        fi
        out_n=$((out_n + 1))
    done < "${matched}"
    hdc_log "zone import: ${out_n} candidate line(s) from configured hdc_zone_files"
}

hdc_build_name_tokens(){
    # Tokens for permutation generation: seed brand + brand-family labels
    # (linked product domains, owner concatenations such as BANCO C6 ->
    # bancoc6) + tenant/owner words. Brand-family tokens also mark their
    # permutations as brand_variant.
    local brand
    brand="$(printf '%s' "${HDC_DOMAIN}" | cut -d. -f1)"
    {
        printf '%s\n' "${brand}"
        [[ -s "${HDC_FAMILY_TOKENS}" ]] && cat "${HDC_FAMILY_TOKENS}"
        [[ -s "${HDC_TENANT}" ]] && cat "${HDC_TENANT}"
        while IFS= read -r o; do
            printf '%s\n' "${o}" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '\n'
        done < "${HDC_OWNERS}" 2>/dev/null
    } | awk 'length($0) >= 4' | grep -Ev '^(banco|bank|ltda|s/a|sa|eireli|sociedade|anonima|brasil|brazil|company|grupo|group|holding|servicos|comercio|participacoes|representacoes|administracao|empresa|nacional|internacional|futuros|investimentos|administradora)$' | sort -u | head -20 > "${HDC_WORK}/name_tokens.txt" || true
    printf '%s\n' "${brand}" >> "${HDC_WORK}/name_tokens.txt"
    # short brand prefix when the brand mixes letters+digits (c6bank -> c6)
    local short
    short="$(printf '%s' "${brand}" | grep -oE '^[a-z]+[0-9]+|^[0-9]+[a-z]+' | head -1)"
    if [[ -n "${short}" && ${#short} -ge 2 && ${#short} -lt ${#brand} ]]; then
        printf '%s\n' "${short}" >> "${HDC_WORK}/name_tokens.txt"
        printf '%s\n' "${short}" >> "${HDC_FAMILY_TOKENS}"
    fi
    # concatenated org names from RDAP owners (BANCO C6 -> bancoc6)
    local joined w
    while IFS= read -r o; do
        [[ -z "${o}" ]] && continue
        joined="$(printf '%s' "${o}" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' ' ' | awk '{out=""; for(i=1;i<=NF;i++){ if(length($i)>=2 && $i !~ /^(ltda|sa|s)$/) out=out $i } print out}')"
        if [[ ${#joined} -ge 4 && ${#joined} -le 12 ]]; then
            printf '%s\n' "${joined}" >> "${HDC_FAMILY_TOKENS}"
            printf '%s\n' "${joined}" >> "${HDC_WORK}/name_tokens.txt"
        fi
    done < "${HDC_OWNERS}" 2>/dev/null
    sort -u -o "${HDC_FAMILY_TOKENS}" "${HDC_FAMILY_TOKENS}" 2>/dev/null || true
    sort -u -o "${HDC_WORK}/name_tokens.txt" "${HDC_WORK}/name_tokens.txt"
}

hdc_pivot_permutations(){
    local out="${HDC_WORK}/perm_candidates.txt"
    local brand_file="${HDC_WORK}/brand_variants.txt"
    printf '%s\n' "${hdc_perm_suffixes[@]:-}" | tr ' ' '\n' > "${HDC_WORK}/suffixes.txt"
    printf '%s\n' "${hdc_perm_prefixes[@]:-}" | tr ' ' '\n' > "${HDC_WORK}/prefixes.txt"
    printf '%s\n' "${hdc_perm_tlds[@]:-}" | tr ' ' '\n' > "${HDC_WORK}/tlds.txt"
    python3 "${HDC_SCRIPTS}/hdc_permute.py" \
        --domain "${HDC_DOMAIN}" \
        --names-file "${HDC_WORK}/name_tokens.txt" \
        --suffixes-file "${HDC_WORK}/suffixes.txt" \
        --prefixes-file "${HDC_WORK}/prefixes.txt" \
        --tlds-file "${HDC_WORK}/tlds.txt" \
        --typos "${hdc_permute_typos:-yes}" \
        --brand-file "${brand_file}" \
        --exact-file "${HDC_WORK}/exact_candidates.txt" \
        --family-file "${HDC_FAMILY_TOKENS}" \
        --max "${hdc_max_candidates:-6000}" > "${out}" 2>> "${log_execution_file}" || true
    local c brand n=0
    brand="$(printf '%s' "${HDC_DOMAIN}" | cut -d. -f1)"
    while IFS= read -r c; do
        [[ -z "${c}" ]] && continue
        hdc_add_candidate "${c}" "permutation" "generated"
        n=$((n + 1))
    done < "${out}"
    while IFS= read -r c; do
        [[ -z "${c}" ]] && continue
        hdc_add_candidate "${c}" "brand_variant" "brand/typo variant of ${brand}"
    done < "${brand_file}" 2>/dev/null || true
    hdc_log "permutations generated: ${n}"
}

hdc_reverse_viewdns(){
    # Free reverse whois by indexed WHOIS terms: legal entity names (owner
    # + administrative/technical contacts collected from RDAP, e.g.
    # "C6 Holding S.A.") and contact emails. A hit on a legal holder name
    # is direct attribution (reverse_whois_holder, weight 80); email terms
    # carry reverse_whois (60). New brand-like labels become family tokens.
    local used_file="${HDC_WORK}/viewdns_used" n=0 term signal html code dom base label
    : > "${used_file}"
    while IFS= read -r term; do
        [[ -z "${term}" ]] && continue
        n="$(wc -l < "${used_file}" 2>/dev/null || echo 0)"
        n="${n// /}"
        (( n >= ${hdc_viewdns_max_queries:-12} )) && break
        printf '%s\n' "${term}" >> "${used_file}"
        html="${HDC_WORK}/viewdns_${n}.html"
        code="$(curl -ksL --connect-timeout 5 --max-time 25 -A "$(get_user_agent 2>/dev/null || echo 'Mozilla/5.0')" \
            -G --data-urlencode "q=${term}" -o "${html}" -w '%{http_code}' \
            "https://viewdns.info/reversewhois/" 2>> "${log_execution_file}")"
        if [[ "${code}" == "403" ]]; then
            # ViewDNS throttles bursts with 403; back off once and retry.
            sleep 5
            code="$(curl -ksL --connect-timeout 5 --max-time 25 -A "$(get_user_agent 2>/dev/null || echo 'Mozilla/5.0')" \
                -G --data-urlencode "q=${term}" -o "${html}" -w '%{http_code}' \
                "https://viewdns.info/reversewhois/" 2>> "${log_execution_file}")"
        fi
        if [[ "${code}" != "200" || ! -s "${html}" ]]; then
            log_source_error "hdc:viewdns" "HTTP ${code} for term '${term}'"
            sleep "${hdc_viewdns_delay:-2}"
            continue
        fi
        signal="reverse_whois_holder"
        [[ "${term}" == *@* ]] && signal="reverse_whois"
        while IFS= read -r dom; do
            [[ -z "${dom}" ]] && continue
            hdc_add_candidate "${dom}" "${signal}" "viewdns:${term}"
            base="$(hdc_base_domain "${dom}")"
            label="$(printf '%s' "${base}" | cut -d. -f1)"
            if [[ ${#label} -ge 4 && ${#label} -le 30 && "${label}" == *[0-9]* ]]; then
                printf '%s\n' "${label}" >> "${HDC_FAMILY_TOKENS}"
            fi
        done < <(python3 "${HDC_SCRIPTS}/hdc_helper.py" viewdns-rows "${html}" 2>/dev/null || true)
        sleep "${hdc_viewdns_delay:-2}"
    done < <( { awk 'length($0) >= 4' "${HDC_OWNERS}" 2>/dev/null; awk 'length($0) >= 6' "${HDC_EMAILS}" 2>/dev/null; } | sort -u )
    n="$(wc -l < "${used_file}" 2>/dev/null || echo 0)"
    n="${n// /}"
    sort -u -o "${HDC_FAMILY_TOKENS}" "${HDC_FAMILY_TOKENS}" 2>/dev/null || true
    hdc_log "viewdns: ${n} query(s)"
    echo "ok(q=${n})" > "${HDC_WORK}/status_viewdns"
}

hdc_reverse_whoisxmlapi(){
    [[ -z "${whoisxmlapi_api_key:-}" || -z "${whoisxmlapi_hdc_whois_url:-}" ]] && { echo "disabled" > "${HDC_WORK}/status_whoisxmlapi"; return 0; }
    local bal code
    code="$(curl -ksL --max-time 15 -o "${HDC_WORK}/wxa_bal.json" -w '%{http_code}' \
        "https://user.whoisxmlapi.com/service/account-balance?apiKey=${whoisxmlapi_api_key}" 2>> "${log_execution_file}")"
    if [[ "${code}" != "200" ]] || grep -q '"code":401' "${HDC_WORK}/wxa_bal.json" 2>/dev/null || ! grep -qE '"credits?"|"credit"|"balance"' "${HDC_WORK}/wxa_bal.json" 2>/dev/null; then
        log_source_error "hdc:whoisxmlapi" "balance check failed (HTTP ${code}) — credits/auth"
        echo "auth_error" > "${HDC_WORK}/status_whoisxmlapi"
        return 0
    fi
    local n=0 t signal term pages=0
    local -a terms=()
    while IFS= read -r t; do
        [[ -n "${t}" ]] && terms+=("${t}")
    done < <( {
        awk 'length($0) >= 4' "${HDC_OWNERS}" 2>/dev/null
        awk 'length($0) >= 6' "${HDC_EMAILS}" 2>/dev/null
        while IFS= read -r c; do
            [[ -n "${c}" ]] && printf '%s\n%s\n' "${c:0:2}.${c:2:3}.${c:5:3}/${c:8:4}-${c:12:2}" "${c}"
        done < "${HDC_CNPJS}" 2>/dev/null
    } | sort -u )
    for t in "${terms[@]:-}"; do
        [[ -z "${t}" ]] && continue
        (( n >= ${hdc_whoisxmlapi_max_terms:-4} )) && break
        n=$((n + 1))
        signal="reverse_whois_holder"
        [[ "${t}" == *@* ]] && signal="reverse_whois"
        local after="" body outfile page=0 msg dom
        while (( page < ${hdc_whoisxmlapi_max_pages:-3} )); do
            page=$((page + 1))
            if [[ -n "${after}" ]]; then
                body="$(jq -nc --arg k "${whoisxmlapi_api_key}" --arg t "${t}" --arg st "${hdc_whoisxmlapi_search_type:-historic}" --arg a "${after}" \
                    '{apiKey:$k, searchType:$st, mode:"purchase", punycode:true, searchAfter:$a, basicSearchTerms:{include:[$t]}}')"
            else
                body="$(jq -nc --arg k "${whoisxmlapi_api_key}" --arg t "${t}" --arg st "${hdc_whoisxmlapi_search_type:-historic}" \
                    '{apiKey:$k, searchType:$st, mode:"purchase", punycode:true, basicSearchTerms:{include:[$t]}}')"
            fi
            outfile="${HDC_WORK}/wxa_${n}_${page}.json"
            curl -ksL --max-time 30 -H 'Content-Type: application/json' -d "${body}" \
                -o "${outfile}" "${whoisxmlapi_hdc_whois_url}" 2>> "${log_execution_file}"
            msg="$(jq -r '.messages // .error // empty' "${outfile}" 2>/dev/null)"
            if [[ -n "${msg}" ]]; then
                log_source_error "hdc:whoisxmlapi" "reverse-whois(${t}): ${msg}"
                break
            fi
            while IFS= read -r dom; do
                [[ -z "${dom}" ]] && continue
                hdc_add_candidate "${dom}" "${signal}" "whoisxmlapi:${t}"
            done < <(jq -r '.domainsList[]? // empty' "${outfile}" 2>/dev/null || true)
            pages=$((pages + 1))
            after="$(jq -r '.nextPageSearchAfter // empty' "${outfile}" 2>/dev/null)"
            [[ -z "${after}" ]] && break
            sleep 1
        done
        sleep 1
    done
    echo "ok(q=${n},pages=${pages})" > "${HDC_WORK}/status_whoisxmlapi"
}

hdc_shodan_search(){
    # hdc_shodan_search <query> <signal>
    local q="$1" sig="$2" out="${HDC_WORK}/shodan_${RANDOM}.json" code
    code="$(curl -ksL --max-time 25 -G -o "${out}" -w '%{http_code}' \
        "https://api.shodan.io/shodan/host/search" \
        --data-urlencode "key=${shodan_apikey}" \
        --data-urlencode "query=${q}" 2>> "${log_execution_file}")"
    if [[ "${code}" != "200" ]]; then
        log_source_error "hdc:shodan" "HTTP ${code} query=${q}"
        return 1
    fi
    local dom
    while IFS= read -r dom; do
        [[ -z "${dom}" ]] && continue
        hdc_add_candidate "${dom}" "${sig}" "shodan:${q}"
    done < <(jq -r '.matches[]? | (.hostnames[]?, .domains[]?)' "${out}" 2>/dev/null | sort -u || true)
    return 0
}

hdc_pivot_shodan(){
    [[ -z "${shodan_apikey:-}" ]] && { echo "disabled" > "${HDC_WORK}/status_shodan"; return 0; }
    local info code
    code="$(curl -ksL --max-time 15 -o "${HDC_WORK}/shodan_info.json" -w '%{http_code}' \
        "https://api.shodan.io/api-info?key=${shodan_apikey}" 2>> "${log_execution_file}")"
    if [[ "${code}" != "200" ]] || ! jq -e '.query_credits != null' "${HDC_WORK}/shodan_info.json" >/dev/null 2>&1; then
        log_source_error "hdc:shodan" "api-info failed (HTTP ${code}) — auth"
        echo "auth_error" > "${HDC_WORK}/status_shodan"
        return 0
    fi
    local credits
    credits="$(jq -r '.query_credits // 0' "${HDC_WORK}/shodan_info.json" 2>/dev/null)"
    local n=0 owner
    while IFS= read -r owner; do
        [[ -z "${owner}" ]] && continue
        (( n >= ${hdc_provider_max_queries:-3} )) && break
        n=$((n + 1))
        hdc_shodan_search "ssl.cert.subject.organization:\"${owner}\"" "cert_org" || true
    done < <(awk 'length($0) >= 4' "${HDC_OWNERS}" 2>/dev/null | sort -u)
    if [[ -s "${HDC_FAVICON}" ]]; then
        local h
        h="$(cat "${HDC_FAVICON}")"
        if (( n < ${hdc_provider_max_queries:-3} )); then
            n=$((n + 1))
            hdc_shodan_search "http.favicon.hash:${h}" "favicon" || true
        fi
    fi
    if [[ -s "${HDC_ANALYTICS}" ]]; then
        local tag id
        tag="$(grep -m1 -E '^(ga|gtm|adsense|aw|pixel):' "${HDC_ANALYTICS}" || true)"
        if [[ -n "${tag}" ]] && (( n < ${hdc_provider_max_queries:-3} )); then
            id="${tag#*:}"
            n=$((n + 1))
            hdc_shodan_search "http.html:\"${id}\"" "html_tag" || true
        fi
    fi
    echo "ok(credits=${credits},q=${n})" > "${HDC_WORK}/status_shodan"
}

hdc_fofa_search(){
    local q="$1" sig="$2" qb out code
    qb="$(printf '%s' "${q}" | base64 | tr -d '\n')"
    out="${HDC_WORK}/fofa_${RANDOM}.json"
    code="$(curl -ksL --max-time 25 -o "${out}" -w '%{http_code}' \
        "https://fofa.info/api/v1/search/all?key=${fofa_api_key}&qbase64=${qb}&fields=domain,host&size=100&full=false" \
        2>> "${log_execution_file}")"
    if [[ "${code}" != "200" ]]; then
        log_source_error "hdc:fofa" "HTTP ${code} query=${q}"
        return 1
    fi
    if [[ "$(jq -r '.error // false' "${out}" 2>/dev/null)" == "true" ]]; then
        log_source_error "hdc:fofa" "$(jq -r '.errmsg // empty' "${out}" 2>/dev/null)"
        return 2
    fi
    local row h
    while IFS=$'\t' read -r row h; do
        [[ -n "${row}" ]] && hdc_add_candidate "${row}" "${sig}" "fofa:${q}"
        [[ -n "${h}" ]] && hdc_add_candidate "${h}" "${sig}" "fofa:${q}"
    done < <(jq -r '.results[]? | select(type=="array") | @tsv' "${out}" 2>/dev/null || true)
    return 0
}

hdc_pivot_fofa(){
    [[ -z "${fofa_api_key:-}" ]] && { echo "disabled" > "${HDC_WORK}/status_fofa"; return 0; }
    local n=0 owner
    while IFS= read -r owner; do
        [[ -z "${owner}" ]] && continue
        (( n >= ${hdc_provider_max_queries:-3} )) && break
        n=$((n + 1))
        hdc_fofa_search "cert=\"${owner}\"" "cert_org" || true
    done < <(awk 'length($0) >= 4' "${HDC_OWNERS}" 2>/dev/null | sort -u)
    if [[ -s "${HDC_FAVICON}" ]] && (( n < ${hdc_provider_max_queries:-3} )); then
        n=$((n + 1))
        hdc_fofa_search "icon_hash=\"$(cat "${HDC_FAVICON}")\"" "favicon" || true
    fi
    echo "ok(q=${n})" > "${HDC_WORK}/status_fofa"
}

hdc_pivot_censys(){
    [[ -z "${censys_platform_api_token:-}" ]] && { echo "disabled" > "${HDC_WORK}/status_censys"; return 0; }
    local -a auth=(-H "Authorization: Bearer ${censys_platform_api_token}" -H "Content-Type: application/json")
    local n=0 owner
    while IFS= read -r owner; do
        [[ -z "${owner}" ]] && continue
        (( n >= ${hdc_provider_max_queries:-3} )) && break
        n=$((n + 1))
        local conv_body conv conv_q
        conv_body="$(jq -nc --arg q "certificates.subject.organization: \"${owner}\"" '{queries:[$q]}')"
        curl -ksL --max-time 25 "${auth[@]}" -d "${conv_body}" \
            -o "${HDC_WORK}/censys_conv_${n}.json" \
            "https://api.platform.censys.io/v3/global/search/convert" 2>> "${log_execution_file}"
        conv_q="$(jq -r '.result[0].converted_query // empty' "${HDC_WORK}/censys_conv_${n}.json" 2>/dev/null)"
        if [[ -z "${conv_q}" ]]; then
            log_source_error "hdc:censys" "convert failed for '${owner}'"
            continue
        fi
        local body
        body="$(jq -nc --arg q "${conv_q}" '{query:$q, page_size:50}')"
        curl -ksL --max-time 25 "${auth[@]}" -d "${body}" \
            -o "${HDC_WORK}/censys_${n}.json" \
            "https://api.platform.censys.io/v3/global/search/query" 2>> "${log_execution_file}"
        local dom
        while IFS= read -r dom; do
            [[ -z "${dom}" ]] && continue
            hdc_add_candidate "${dom}" "cert_org" "censys:${owner}"
        done < <(jq -r '.result.hits[]?.certificate_v1.resource.names[]?' "${HDC_WORK}/censys_${n}.json" 2>/dev/null | sort -u || true)
    done < <(awk 'length($0) >= 4' "${HDC_OWNERS}" 2>/dev/null | sort -u)
    echo "ok(q=${n})" > "${HDC_WORK}/status_censys"
}

hdc_pivot_builtwith(){
    [[ -z "${builtwith_api_key:-}" || -z "${builtwith_api_url:-}" ]] && { echo "disabled" > "${HDC_WORK}/status_builtwith"; return 0; }
    local out="${HDC_WORK}/builtwith.json" code
    code="$(hdc_http "${out}" "${builtwith_api_url}/rv2/api.json?KEY=${builtwith_api_key}&LOOKUP=${HDC_DOMAIN}" 30)"
    if [[ "${code}" != "200" || ! -s "${out}" ]]; then
        log_source_error "hdc:builtwith" "HTTP ${code}"
        echo "error" > "${HDC_WORK}/status_builtwith"
        return 0
    fi
    local dom
    while IFS= read -r dom; do
        [[ -z "${dom}" ]] && continue
        hdc_add_candidate "${dom}" "builtwith" "builtwith:relationship"
    done < <(jq -r '.Relationships[]?.Identifiers[]?.Matches[]?.Domain // empty' "${out}" 2>/dev/null | sort -u || true)
    echo "ok" > "${HDC_WORK}/status_builtwith"
}

hdc_pivot_securitytrails(){
    [[ -z "${securitytrails_api_key:-}" || -z "${securitytrails_api_url:-}" ]] && { echo "disabled" > "${HDC_WORK}/status_securitytrails"; return 0; }
    local code
    code="$(curl -ksL --max-time 15 -H "APIKEY: ${securitytrails_api_key}" -H 'Accept: application/json' \
        -o "${HDC_WORK}/st_ping.json" -w '%{http_code}' "${securitytrails_api_url}/ping" 2>> "${log_execution_file}")"
    if [[ "${code}" != "200" ]]; then
        log_source_error "hdc:securitytrails" "ping failed (HTTP ${code}) — auth"
        echo "auth_error" > "${HDC_WORK}/status_securitytrails"
        return 0
    fi
    # Current SecurityTrails API has no reverse-org/whois pivot anymore (the
    # old /v1/domains/list filters were retired); health is recorded so the
    # summary is explicit instead of silently absent.
    echo "ok_no_pivot" > "${HDC_WORK}/status_securitytrails"
}

hdc_deep_worker(){
    # hdc_deep_worker <candidate> <index> <resolved.tsv> <outfile>
    local cand="$1" idx="$2" resolved="$3" out="$4"
    : > "${out}"
    local ips
    ips="$(awk -F'\t' -v c="${cand}" '$1==c && $2=="A" {print $3}' "${resolved}" 2>/dev/null | sort -u | paste -sd, -)"
    # --- RDAP identity / registrar / creation date (direct registry endpoint) ---
    local rj="${HDC_WORK}/rdap_${cand//[^a-z0-9]/_}.json" rtsv="${HDC_WORK}/rdap_${cand//[^a-z0-9]/_}.tsv" code
    local rdap_ns=""
    code="$(hdc_rdap_fetch "${cand}" "${rj}" 10)"
    if [[ -s "${rj}" ]] && head -c 200 "${rj}" | grep -q '{'; then
        python3 "${HDC_SCRIPTS}/hdc_helper.py" rdap-extract "${rj}" > "${rtsv}" 2>/dev/null || true
        local tag val norm
        while IFS=$'\t' read -r tag val; do
            [[ -z "${tag}" ]] && continue
            case "${tag}" in
                ns)
                    case "${val}" in
                        *.ns.cloudflare.com|ns*.cloudflare.com) rdap_ns="${rdap_ns}${val} " ;;
                    esac
                    ;;
                event) ;;
                changed) ;;
                registrar)
                    echo -e "meta_registrar\t${val}" >> "${out}"
                    ;;
                created)
                    echo -e "meta_created\t${val}" >> "${out}"
                    ;;
                cnpj)
                    if grep -qxF "${val}" "${HDC_CNPJS}" 2>/dev/null; then
                        echo -e "ownerid\tcnpj=${val}" >> "${out}"
                    fi
                    ;;
                owner)
                    norm="$(hdc_uc_norm "${val}")"
                    [[ ${#norm} -lt 6 ]] && continue
                    while IFS= read -r o; do
                        [[ -z "${o}" ]] && continue
                        if [[ "${norm}" == "${o}" || "${norm}" == *"${o}"* || "${o}" == *"${norm}"* ]]; then
                            echo -e "owner_name\towner=${val}" >> "${out}"
                            break
                        fi
                    done < "${HDC_OWNER_NORM}"
                    ;;
            esac
        done < "${rtsv}"
    fi
    # --- DNS/TXT cluster + HTML fingerprints (only when resolving) ---
    if [[ -n "${ips}" ]]; then
        local txt dmarc inc tok dkim sel tenant base ns ns_list ns_pair mx mx_list h ua meta eff host chtml
        local obase dash fh favfile tagfile
        ua="$(get_user_agent 2>/dev/null || echo 'Mozilla/5.0')"
        txt="$(dig_safe TXT "${cand}" | paste -sd' ' -)"
        if [[ -n "${txt}" ]]; then
            while IFS= read -r tok; do
                [[ -z "${tok}" ]] && continue
                if [[ "${txt}" == *"${tok}"* ]]; then
                    echo -e "verif_token\ttoken=${tok}" >> "${out}"
                fi
            done < "${HDC_TOKENS}"
            local -a incs=()
            mapfile -t incs < <(grep -oE 'include:[^ ]+' <<< "${txt}" | sed 's/^include://')
            for inc in "${incs[@]:-}"; do
                [[ -z "${inc}" ]] && continue
                base="$(hdc_base_domain "${inc}")"
                [[ -z "${base}" || "${base}" == "${cand}" ]] && continue
                if grep -qxF "${base}" "${HDC_OWN_DOMAINS}" 2>/dev/null; then
                    echo -e "spf_include\tinclude=${inc}" >> "${out}"
                fi
            done
        fi
        dmarc="$(dig_safe TXT "_dmarc.${cand}")"
        if [[ -n "${dmarc}" ]]; then
            local mail dom
            for mail in $(grep -oE 'mailto:[^;, ]+' <<< "${dmarc}" | sed 's/^mailto://'); do
                dom="$(hdc_base_domain "${mail#*@}")"
                [[ -z "${dom}" || "${dom}" == "${cand}" ]] && continue
                if grep -qxF "${dom}" "${HDC_OWN_DOMAINS}" 2>/dev/null; then
                    echo -e "dmarc_rua\trua=${mail}" >> "${out}"
                fi
            done
        fi
        if [[ -s "${HDC_TENANT}" ]]; then
            local ptenant
            ptenant="$(cat "${HDC_TENANT}")"
            for sel in selector1 selector2; do
                dkim="$(dig_safe CNAME "${sel}._domainkey.${cand}")"
                if [[ "${dkim}" == *".onmicrosoft.com"* ]]; then
                    tenant="$(sed -E 's/.*_domainkey\.([a-z0-9-]+)\.onmicrosoft\.com.*/\1/' <<< "${dkim}" | tr -d ". ")"
                    if [[ "${tenant}" == "${ptenant}" ]]; then
                        echo -e "dkim_tenant\ttenant=${tenant}" >> "${out}"
                        break
                    fi
                fi
            done
        fi
        ns_list="$(dig_safe NS "${cand}" | tr '[:upper:]' '[:lower:]' | sed 's/\.$//' | sort -u)"
        if [[ -z "${ns_list}" && -n "${rdap_ns}" ]]; then
            ns_list="$(printf '%s' "${rdap_ns}" | tr ' ' '\n' | grep -v '^$' | sort -u)"
        fi
        ns_pair="$(printf '%s\n' "${ns_list}" | grep -v '^$' | paste -sd, -)"
        [[ -n "${ns_pair}" ]] && echo -e "meta_ns_pair\t${ns_pair}" >> "${out}"
        while IFS= read -r ns; do
            [[ -z "${ns}" ]] && continue
            base="$(hdc_base_domain "${ns}")"
            [[ -z "${base}" || "${base}" == "${cand}" ]] && continue
            if grep -qxF "${base}" "${HDC_OWN_DOMAINS}" 2>/dev/null; then
                echo -e "ns_own\tns=${ns}" >> "${out}"
            fi
        done < <(printf '%s\n' "${ns_list}")
        mx_list="$(dig_safe MX "${cand}" | awk '{print $NF}' | tr '[:upper:]' '[:lower:]' | sed 's/\.$//' | sort -u)"
        [[ -n "${mx_list}" ]] && echo -e "meta_mx\t$(printf '%s' "${mx_list}" | paste -sd, -)" >> "${out}"
        while IFS= read -r mx; do
            [[ -z "${mx}" ]] && continue
            base="$(hdc_base_domain "${mx}")"
            [[ -z "${base}" || "${base}" == "${cand}" ]] && continue
            if grep -qxF "${base}" "${HDC_OWN_DOMAINS}" 2>/dev/null; then
                echo -e "mx_own\tmx=${mx}" >> "${out}"
            fi
        done < <(printf '%s\n' "${mx_list}")
        if [[ -n "${mx_list}" ]]; then
            while IFS= read -r obase; do
                [[ -z "${obase}" || "${obase}" == "${cand}" ]] && continue
                dash="${obase//./-}"
                [[ -z "${dash}" ]] && continue
                while IFS= read -r mx; do
                    [[ -z "${mx}" ]] && continue
                    if [[ "${mx}" == *"${dash}"* ]]; then
                        echo -e "mx_tenant\tmx=${mx};base=${obase}" >> "${out}"
                    fi
                done < <(printf '%s\n' "${mx_list}")
            done < <(sort -u "${HDC_OWN_DOMAINS}" 2>/dev/null)
        fi
        if (( idx <= ${hdc_max_html:-60} )); then
            chtml="${HDC_WORK}/cand_${cand//[^a-z0-9]/_}.html"
            meta="$(hdc_http_meta "${chtml}" "https://${cand}/" 10)"
            eff="${meta#*$'\t'}"
            if [[ -n "${eff}" && "${eff}" != "${meta}" ]]; then
                host="$(hdc_url_host "${eff}")"
                base="$(hdc_base_domain "${host}")"
                if [[ -n "${base}" && "${base}" != "${cand}" ]] && grep -qxF "${base}" "${HDC_OWN_DOMAINS}" 2>/dev/null; then
                    echo -e "redirect_own\turl=${eff}" >> "${out}"
                fi
            fi
            tagfile="${HDC_WORK}/cand_tags_${cand//[^a-z0-9]/_}.txt"
            if [[ -s "${chtml}" ]]; then
                python3 "${HDC_SCRIPTS}/hdc_helper.py" html-tags "${chtml}" > "${tagfile}" 2>/dev/null || true
                while IFS= read -r h; do
                    [[ -z "${h}" ]] && continue
                    if grep -qxF "${h}" "${HDC_ANALYTICS}" 2>/dev/null; then
                        echo -e "html_tag\tid=${h}" >> "${out}"
                    fi
                done < <(grep -E '^(ga|gtm|adsense|aw|pixel):' "${tagfile}" 2>/dev/null || true)
                while IFS= read -r h; do
                    [[ -z "${h}" ]] && continue
                    if grep -qxF "${h}" "${HDC_TOKENS}" 2>/dev/null; then
                        echo -e "verify_meta\tmeta=${h}" >> "${out}"
                    fi
                done < <(grep -E '^verify:' "${tagfile}" 2>/dev/null | sed 's/^verify://' || true)
            fi
            favfile="${HDC_WORK}/fav_${cand//[^a-z0-9]/_}.bin"
            curl -ksL --connect-timeout 4 --max-time 8 -A "${ua}" -o "${favfile}" "https://${cand}/favicon.ico" 2>/dev/null || true
            if [[ -s "${HDC_FAVICON}" && -s "${favfile}" ]]; then
                fh="$(python3 "${HDC_SCRIPTS}/favicon_mmh3.py" "${favfile}" 2>/dev/null || true)"
                if [[ -n "${fh}" && "${fh}" == "$(cat "${HDC_FAVICON}")" ]]; then
                    echo -e "favicon\thash=${fh}" >> "${out}"
                fi
            fi
        fi
    fi
}

hdc_apply_clusters(){
    # Cluster signals (brand variants sharing an account-bound NS pair /
    # registrar / creation window / MX tenant). Real work is in
    # hdc_helper.py clusters; weights come from the same conf as scoring.
    local weights="${HDC_WORK}/weights.tsv" seed_meta="${HDC_WORK}/seed_meta.tsv"
    local sig
    sort -u "${HDC_CANDS}" 2>/dev/null > "${HDC_WORK}/cands_u.tsv" || true
    : > "${weights}"
    for sig in ownerid owner_name dkim_tenant verif_token ns_own mx_own cert_org favicon html_tag verify_meta san_cooccur reverse_whois reverse_whois_holder builtwith corporate_ref spf_include dmarc_rua brand_variant ns_pair_own ns_cluster registrar_shared created_cluster mx_tenant redirect_own link_pivot whois_owner whois_registered zone_owner zone_match permutation; do
        printf '%s\t%s\n' "${sig}" "$(hdc_signal_weight "${sig}")" >> "${weights}"
    done
    {
        [[ -s "${HDC_SEED_NS_PAIR}" ]] && printf 'ns_pair\t%s\n' "$(cat "${HDC_SEED_NS_PAIR}")"
        [[ -s "${HDC_REGISTRARS}" ]] && head -1 "${HDC_REGISTRARS}" | sed 's/^/registrar\t/'
        [[ -s "${HDC_CREATED}" ]] && head -1 "${HDC_CREATED}" | sed 's/^/created\t/'
        printf 'accept\t%s\n' "${hdc_accept_score:-80}"
        printf 'create_days\t%s\n' "${hdc_cluster_create_days:-180}"
        printf 'min_cluster\t%s\n' "${hdc_cluster_min_members:-2}"
        while IFS= read -r sig; do
            [[ -n "${sig}" ]] && printf 'own\t%s\n' "${sig}"
        done < <(sort -u "${HDC_OWN_DOMAINS}" 2>/dev/null)
    } > "${seed_meta}"
    python3 "${HDC_SCRIPTS}/hdc_helper.py" clusters \
        "${HDC_WORK}/cands_u.tsv" "${HDC_WORK}/deep_by_cand.tsv" \
        "${HDC_WORK}/deep_meta.tsv" "${weights}" "${seed_meta}" \
        >> "${HDC_WORK}/deep_by_cand.tsv" 2>> "${log_execution_file}" || true
}

hdc_profile_org_counts(){
    # Registro.br WHOIS entity lookup (port 43) reports how many .br domains
    # a CNPJ owns: domaincount. It does not list them, but it is the
    # measurable ceiling for the .br side of the target's portfolio.
    local cnpj fmt out n
    while IFS= read -r cnpj; do
        [[ -z "${cnpj}" ]] && continue
        fmt="${cnpj:0:2}.${cnpj:2:3}.${cnpj:5:3}/${cnpj:8:4}-${cnpj:12:2}"
        out="$(timeout 10 whois -h whois.registro.br "${fmt}" 2>/dev/null || true)"
        n="$(printf '%s\n' "${out}" | awk -F: '$1=="domaincount"{gsub(/ /,"",$2); print $2; exit}')"
        if [[ -n "${n}" ]]; then
            printf '%s\t%s\n' "${cnpj}" "${n}" >> "${HDC_CNPJ_COUNTS}"
            hdc_log "registro.br domaincount ${fmt}: ${n}"
        fi
    done < "${HDC_CNPJS}"
}

hdc_resolve_candidates(){
    # hdc_resolve_candidates <hosts_file> <out_a_tsv>
    # massdns bulk A resolution (fast; thousands of candidates) with a
    # dig_safe fallback. massdns_resolvers_file from conf.d/functions.conf
    # is used when set; otherwise a built-in public resolver list.
    local hosts="$1" out="$2"
    : > "${out}"
    [[ -s "${hosts}" ]] || return 0
    if command -v massdns >/dev/null 2>&1; then
        local rlist="${massdns_resolvers_file:-}"
        if [[ -z "${rlist}" || ! -s "${rlist}" ]]; then
            rlist="${HDC_WORK}/hdc_resolvers.txt"
            printf '%s\n' 1.1.1.1 8.8.8.8 9.9.9.9 208.67.222.222 208.67.220.220 64.6.64.6 64.6.65.6 84.200.69.80 84.200.70.40 77.88.8.8 77.88.8.1 8.26.56.26 > "${rlist}"
        fi
        massdns -q -r "${rlist}" -t A -o S --flush -w "${HDC_WORK}/massdns.out" "${hosts}" >/dev/null 2>&1 || true
        if [[ -s "${HDC_WORK}/massdns.out" ]]; then
            awk '$2=="A"{gsub(/\.$/,"",$1); print tolower($1)"\tA\t"tolower($3)}' "${HDC_WORK}/massdns.out" 2>/dev/null | sort -u > "${out}"
        fi
    fi
    if [[ ! -s "${out}" ]]; then
        dns_resolve_tsv "${hosts}" "${HDC_RESOLVED}" "A"
        awk -F'\t' '$2=="A"{print}' "${HDC_RESOLVED}" 2>/dev/null | sort -u > "${out}"
    fi
}

hdc_probe_unresolved(){
    # Path 3 (registration probe): exact brand/family token candidates
    # across the TLD matrix that did NOT resolve A are still checked in the
    # registry. For .br the WHOIS exposes owner/ownerid (CNPJ): match ->
    # whois_owner (100). For other TLDs existence is recorded as
    # whois_registered (0) so the deep RDAP/registrar/cluster pass can
    # classify it (parked defensive registrations).
    local exact="${HDC_WORK}/exact_candidates.txt" resolving="${HDC_WORK}/resolving.txt"
    local pending="${HDC_WORK}/probe_candidates.txt"
    [[ -s "${exact}" ]] || return 0
    grep -vxF -f "${resolving}" "${exact}" 2>/dev/null | grep -v '^$' \
        | head -n "${hdc_unresolved_probe_max:-60}" > "${pending}" || true
    [[ -s "${pending}" ]] || return 0
    local d tld out owner ownerid digits normo n=0 hits=0
    while IFS= read -r d; do
        [[ -z "${d}" ]] && continue
        n=$((n + 1))
        tld="${d##*.}"
        if [[ "${tld}" == "br" ]]; then
            out="$(timeout "${hdc_probe_timeout:-8}" whois -h whois.registro.br "${d}" 2>/dev/null || true)"
            ownerid="$(printf '%s\n' "${out}" | awk -F: '$1=="ownerid"{sub(/^[ \t]+/,"",$2); print $2; exit}' | tr -d ' ')"
            owner="$(printf '%s\n' "${out}" | awk -F: '$1=="owner"{sub(/^[^:]*:[ \t]*/,""); print; exit}')"
            if [[ -n "${ownerid}" || -n "${owner}" ]]; then
                digits="${ownerid//[^0-9]/}"
                if [[ -n "${digits}" ]] && grep -qxF "${digits}" "${HDC_CNPJS}" 2>/dev/null; then
                    hdc_add_candidate "${d}" "whois_owner" "whois ownerid=${ownerid};owner=${owner}"
                    hits=$((hits + 1))
                elif [[ -n "${owner}" ]]; then
                    normo="$(hdc_uc_norm "${owner}")"
                    if [[ -n "${normo}" ]] && grep -qxF "${normo}" "${HDC_OWNER_NORM}" 2>/dev/null; then
                        hdc_add_candidate "${d}" "whois_owner" "whois owner=${owner}"
                        hits=$((hits + 1))
                    fi
                fi
            fi
        else
            out="$(timeout "${hdc_probe_timeout:-8}" whois "${d}" 2>/dev/null || true)"
            if printf '%s\n' "${out}" | grep -qiE '^(Domain Name:|domain:)'; then
                hdc_add_candidate "${d}" "whois_registered" "registered (whois)"
                hits=$((hits + 1))
            fi
        fi
        sleep "${hdc_probe_delay:-0.4}"
    done < "${pending}"
    hdc_log "unresolved registration probe: checked=${n} hits=${hits}"
}

hdc_run_deep_checks(){
    # Build deep set (resolving + identity-sourced), run workers in batches.
    local all="${HDC_WORK}/all_candidates.txt"
    # Every unique candidate is resolved (massdns when available). Cutting
    # this list alphabetically used to drop brand variants late in the
    # alphabet (cbank.cash) whenever extra domains were added on top of
    # the generated permutation budget.
    awk -F'\t' '{print $1}' "${HDC_CANDS}" 2>/dev/null | sort -u > "${all}"
    : > "${HDC_RESOLVED}"
    hdc_resolve_candidates "${all}" "${HDC_RESOLVED_A}"
    # deep set: resolving candidates (brand_variant / strong sources
    # first) + non-resolving candidates from strong identity sources only
    # (brand_variant alone non-resolving would call RDAP for thousands of
    # NXDOMAIN permutations).
    awk -F'\t' '$2=="A"{print $1}' "${HDC_RESOLVED_A}" 2>/dev/null | sort -u > "${HDC_WORK}/resolving.txt"
    [[ "${hdc_probe_unresolved:-yes}" == "yes" ]] && hdc_probe_unresolved
    awk -F'\t' '$2=="brand_variant"{print $1}' "${HDC_CANDS}" 2>/dev/null | sort -u > "${HDC_WORK}/brand_cands.txt"
    awk -F'\t' '$2 ~ /^(reverse_whois|reverse_whois_holder|builtwith|san_cooccur|cert_org|favicon|html_tag|link_pivot|corporate_ref|whois_owner|whois_registered|zone_owner|zone_match)$/ {print $1}' "${HDC_CANDS}" 2>/dev/null | sort -u > "${HDC_WORK}/strong_cands.txt"
    {
        grep -Fxf "${HDC_WORK}/strong_cands.txt" "${HDC_WORK}/resolving.txt" 2>/dev/null
        grep -Fxf "${HDC_WORK}/brand_cands.txt" "${HDC_WORK}/resolving.txt" 2>/dev/null
        cat "${HDC_WORK}/resolving.txt" 2>/dev/null
        cat "${HDC_WORK}/strong_cands.txt" 2>/dev/null
    } | awk '!seen[$0]++' | head -n "${hdc_max_deep:-500}" > "${HDC_WORK}/deep_set.txt"
    local cand idx=0 batch=0
    local -a pids=()
    while IFS= read -r cand; do
        [[ -z "${cand}" ]] && continue
        idx=$((idx + 1))
        local out="${HDC_WORK}/deep_${idx}.tsv"
        ( hdc_deep_worker "${cand}" "${idx}" "${HDC_RESOLVED_A}" "${out}" ) &
        pids+=($!)
        if (( ${#pids[@]} >= 16 )); then
            for pid in "${pids[@]}"; do wait "${pid}" 2>/dev/null; done
            pids=()
        fi
    done < "${HDC_WORK}/deep_set.txt"
    for pid in "${pids[@]:-}"; do [[ -n "${pid}" ]] && wait "${pid}" 2>/dev/null; done
    # map deep outputs by candidate (index order matches deep_set.txt)
    idx=0
    : > "${HDC_WORK}/deep_by_cand.tsv"
    : > "${HDC_WORK}/deep_meta.tsv"
    while IFS= read -r cand; do
        [[ -z "${cand}" ]] && continue
        idx=$((idx + 1))
        local f="${HDC_WORK}/deep_${idx}.tsv"
        if [[ -s "${f}" ]]; then
            awk -F'\t' -v c="${cand}" '$1 ~ /^meta_/ {print c"\t"$1"\t"$2}' "${f}" >> "${HDC_WORK}/deep_meta.tsv"
            awk -F'\t' -v c="${cand}" '$1 !~ /^meta_/ {print c"\t"$0}' "${f}" >> "${HDC_WORK}/deep_by_cand.tsv"
        fi
    done < "${HDC_WORK}/deep_set.txt"
}

hdc_score_and_write(){
    # Combine pre-existing candidate signals with deep-check signals,
    # compute scores, write report artifacts + tmp output, persist DB.
    local ev="${HDC_WORK}/evidence.tsv"
    : > "${ev}"
    sort -u "${HDC_CANDS}" 2>/dev/null > "${HDC_WORK}/cands_u.tsv" || true
    local cand
    while IFS= read -r cand; do
        [[ -z "${cand}" ]] && continue
        local -a sigs=()
        local -a evs=()
        while IFS=$'\t' read -r _ sig evidence; do
            [[ -z "${sig}" ]] && continue
            sigs+=("${sig}")
            evs+=("${sig}=${evidence}")
        done < <(awk -F'\t' -v c="${cand}" '$1==c' "${HDC_WORK}/cands_u.tsv" 2>/dev/null)
        while IFS=$'\t' read -r _ sig evidence; do
            [[ -z "${sig}" ]] && continue
            sigs+=("${sig}")
            evs+=("${sig}=${evidence}")
        done < <(awk -F'\t' -v c="${cand}" '$1==c' "${HDC_WORK}/deep_by_cand.tsv" 2>/dev/null)
        (( ${#sigs[@]} == 0 )) && continue
        local -a uniq_sigs=() uniq_ev=()
        local s e seen
        for s in "${sigs[@]}"; do
            seen=no
            for e in "${uniq_sigs[@]:-}"; do [[ "${e}" == "${s}" ]] && { seen=yes; break; }; done
            [[ "${seen}" == "no" ]] && uniq_sigs+=("${s}")
        done
        local -a uniq_ev=()
        for e in "${evs[@]:-}"; do
            seen=no
            for s in "${uniq_ev[@]:-}"; do [[ "${s}" == "${e}" ]] && { seen=yes; break; }; done
            [[ "${seen}" == "no" ]] && uniq_ev+=("${e}")
        done
        local score=0 w
        for s in "${uniq_sigs[@]:-}"; do
            w="$(hdc_signal_weight "${s}")"
            w="${w//[^0-9]/}"
            score=$((score + ${w:-0}))
        done
        printf '%s\t%s\t%s\t%s\n' "${cand}" "${score}" "$(IFS=,; echo "${uniq_sigs[*]}")" "$(IFS=';'; echo "${uniq_ev[*]}")" >> "${ev}"
    done < <(awk -F'\t' '{print $1}' "${HDC_CANDS}" 2>/dev/null | sort -u)

    sort -t$'\t' -k2,2nr "${ev}" -o "${ev}" 2>/dev/null || true
    local accept="${hdc_accept_score:-80}" review="${hdc_review_score:-40}"
    : > "${HDC_FOUND}"; : > "${HDC_REVIEW}"; : > "${HDC_CANDIDATES}"; : > "${HDC_OUT_TMP}"
    local ev_out="${HDC_REPORT}/domains_correlation_evidence.tsv"
    : > "${ev_out}"
    local fqdn sc sg ex level
    while IFS=$'\t' read -r fqdn sc sg ex; do
        [[ -z "${fqdn}" ]] && continue
        sc="${sc//[^0-9]/}"; sc="${sc:-0}"
        if (( sc >= accept )); then
            level="accepted"; printf '%s\n' "${fqdn}" >> "${HDC_FOUND}"; printf '%s\n' "${fqdn}" >> "${HDC_OUT_TMP}"
        elif (( sc >= review )); then
            level="review"; printf '%s\n' "${fqdn}" >> "${HDC_REVIEW}"
        else
            level="candidate"; printf '%s\n' "${fqdn}" >> "${HDC_CANDIDATES}"
        fi
        printf '%s\t%s\t%s\t%s\t%s\n' "${fqdn}" "${sc}" "${sg}" "${ex}" "${level}" >> "${ev_out}"
    done < "${ev}"
    sort -u -o "${HDC_FOUND}" "${HDC_FOUND}" 2>/dev/null || true
    sort -u -o "${HDC_REVIEW}" "${HDC_REVIEW}" 2>/dev/null || true
    sort -u -o "${HDC_CANDIDATES}" "${HDC_CANDIDATES}" 2>/dev/null || true
    sort -u -o "${HDC_OUT_TMP}" "${HDC_OUT_TMP}" 2>/dev/null || true
    cp "${HDC_FOUND}" "${HDC_REPORT}/domains_correlation_found.txt" 2>/dev/null || true
    cp "${HDC_REVIEW}" "${HDC_REPORT}/domains_correlation_review.txt" 2>/dev/null || true
    cp "${HDC_CANDIDATES}" "${HDC_REPORT}/domains_correlation_candidates.txt" 2>/dev/null || true
    : > "${HDC_REPORT}/domains_correlation_ipv4.txt"
    while IFS= read -r fqdn; do
        [[ -z "${fqdn}" ]] && continue
        local ips
        ips="$(awk -F'\t' -v c="${fqdn}" '$1==c && $2=="A"{print $3}' "${HDC_RESOLVED_A}" 2>/dev/null | sort -u | paste -sd, -)"
        [[ -n "${ips}" ]] && printf '%s\t%s\n' "${fqdn}" "${ips}" >> "${HDC_REPORT}/domains_correlation_ipv4.txt"
    done < <( { cat "${HDC_FOUND}"; cat "${HDC_REVIEW}"; } 2>/dev/null | sort -u)
}

hdc_db_write(){
    local run_id="recon_${date_recon}"
    [[ -n "${collector_db:-}" && -n "${domain:-}" ]] || return 0
    db_ensure || { log_source_error "hdc" "db_ensure failed — correlation rows not persisted"; return 0; }
    local domain_safe
    domain_safe="$(sql_escape "${domain}")"
    db_exec "${collector_db}" "INSERT OR IGNORE INTO targets (domain) VALUES ('${domain_safe}');" 2>> "${log_execution_file}" || true
    local now
    now="$(date +"%Y-%m-%dT%H:%M:%S%z")"
    local sql="${HDC_WORK}/db_ingest.sql"
    {
        echo ".bail on"
        echo "BEGIN IMMEDIATE;"
        local fqdn sc sg ex _level
        while IFS=$'\t' read -r fqdn sc sg ex lvl; do
            [[ -z "${fqdn}" ]] && continue
            [[ "${lvl}" == "accepted" || "${lvl}" == "review" ]] || continue
            local f_safe="$(sql_escape "${fqdn}")" sg_safe="$(sql_escape "${sg}")" ex_safe="$(sql_escape "${ex}")" lvl_safe="$(sql_escape "${lvl}")"
            sc="${sc//[^0-9]/}"; sc="${sc:-0}"
            printf "INSERT INTO correlated_domains (domain,fqdn,score,level,signals,evidence,first_seen_run_id,last_seen_run_id,first_seen_at,last_seen_at) VALUES ('%s','%s',%s,'%s','%s','%s','%s','%s','%s','%s') ON CONFLICT(domain,fqdn) DO UPDATE SET score=excluded.score, level=excluded.level, signals=excluded.signals, evidence=excluded.evidence, last_seen_run_id=excluded.last_seen_run_id, last_seen_at=excluded.last_seen_at;\n" \
                "${domain_safe}" "${f_safe}" "${sc}" "${lvl_safe}" "${sg_safe}" "${ex_safe}" "${run_id}" "${run_id}" "${now}" "${now}"
        done < "${HDC_REPORT}/domains_correlation_evidence.tsv"
        echo "COMMIT;"
    } > "${sql}"
    if ! db_exec "${collector_db}" < "${sql}" 2>> "${log_execution_file}"; then
        log_source_error "hdc" "DB write failed"
    fi
}

hdc_src(){
    [[ -d "${tmp_dir:-}" ]] || return 0
    HDC_DOMAIN="$(hdc_norm "${domain:-}")"
    [[ -z "${HDC_DOMAIN}" ]] && return 0
    HDC_WORK="$(mktemp -d "${tmp_dir}/hdc.XXXXXX" 2>/dev/null)" || return 0
    trap 'rm -rf "${HDC_WORK}" 2>/dev/null' EXIT
    HDC_SCRIPTS="${collector_path}/support/runtime/scripts"
    HDC_REPORT="${report_dir:-${tmp_dir}}"
    HDC_CANDS="${HDC_WORK}/candidates.tsv"; : > "${HDC_CANDS}"
    HDC_OWNERS="${HDC_WORK}/owners.txt"; : > "${HDC_OWNERS}"
    HDC_OWNER_NORM="${HDC_WORK}/owner_norm.txt"; : > "${HDC_OWNER_NORM}"
    HDC_EMAILS="${HDC_WORK}/emails.txt"; : > "${HDC_EMAILS}"
    HDC_CNPJS="${HDC_WORK}/cnpjs.txt"; : > "${HDC_CNPJS}"
    HDC_TOKENS="${HDC_WORK}/tokens.txt"; : > "${HDC_TOKENS}"
    HDC_TENANT="${HDC_WORK}/tenant.txt"; : > "${HDC_TENANT}"
    HDC_ANALYTICS="${HDC_WORK}/analytics.txt"; : > "${HDC_ANALYTICS}"
    HDC_FAVICON="${HDC_WORK}/favicon_hash.txt"; : > "${HDC_FAVICON}"
    HDC_PROFILE_DOMAINS="${HDC_WORK}/profile_domains.txt"; : > "${HDC_PROFILE_DOMAINS}"
    HDC_OWN_DOMAINS="${HDC_WORK}/own_domains.txt"; : > "${HDC_OWN_DOMAINS}"
    HDC_SAN_DOMAINS="${HDC_WORK}/san_domains.txt"; : > "${HDC_SAN_DOMAINS}"
    HDC_RESOLVED="${HDC_WORK}/resolved.tsv"; : > "${HDC_RESOLVED}"
    HDC_RESOLVED_A="${HDC_WORK}/resolved_a.tsv"; : > "${HDC_RESOLVED_A}"
    HDC_FOUND="${HDC_WORK}/found.txt"; : > "${HDC_FOUND}"
    HDC_REVIEW="${HDC_WORK}/review.txt"; : > "${HDC_REVIEW}"
    HDC_CANDIDATES="${HDC_WORK}/candidates_level.txt"; : > "${HDC_CANDIDATES}"
    HDC_OUT_TMP="${tmp_dir}/hdc_output.tmp"; : > "${HDC_OUT_TMP}"
    HDC_REGISTRARS="${HDC_WORK}/registrars.txt"; : > "${HDC_REGISTRARS}"
    HDC_CREATED="${HDC_WORK}/created.txt"; : > "${HDC_CREATED}"
    HDC_SEED_NS_PAIR="${HDC_WORK}/seed_ns_pair.txt"; : > "${HDC_SEED_NS_PAIR}"
    HDC_BOOT="${HDC_WORK}/rdap_bootstrap.json"
    HDC_FAMILY_TOKENS="${HDC_WORK}/family_tokens.txt"; : > "${HDC_FAMILY_TOKENS}"
    HDC_CNPJ_COUNTS="${HDC_WORK}/cnpj_counts.txt"; : > "${HDC_CNPJ_COUNTS}"

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing hdc (horizontal domain correlation)... "

    hdc_rdap_identity
    hdc_profile_dns
    hdc_profile_web
    hdc_profile_links
    hdc_profile_ct
    hdc_enrich_identity
    hdc_profile_org_counts
    hdc_reverse_viewdns
    hdc_build_name_tokens
    hdc_pivot_permutations
    hdc_pivot_zone
    hdc_reverse_whoisxmlapi
    hdc_pivot_shodan
    hdc_pivot_fofa
    hdc_pivot_censys
    hdc_pivot_builtwith
    hdc_pivot_securitytrails

    local n_cands n_deep
    n_cands="$(awk -F'\t' '{print $1}' "${HDC_CANDS}" 2>/dev/null | sort -u | wc -l | tr -d ' ')"
    hdc_log "candidates collected: ${n_cands}"

    hdc_run_deep_checks
    hdc_apply_clusters
    hdc_score_and_write
    hdc_db_write

    local n_acc n_rev n_cand
    n_acc="$(wc -l < "${HDC_FOUND}" 2>/dev/null || echo 0)"; n_acc="${n_acc// /}"
    n_rev="$(wc -l < "${HDC_REVIEW}" 2>/dev/null || echo 0)"; n_rev="${n_rev// /}"
    n_cand="$(wc -l < "${HDC_CANDIDATES}" 2>/dev/null || echo 0)"; n_cand="${n_cand// /}"
    {
        echo "# hdc summary — ${domain} — day ${date_recon:-$(date +%Y%m%d)}"
        echo "owners: $(paste -sd'|' "${HDC_OWNERS}" 2>/dev/null)"
        echo "cnpjs: $(paste -sd'|' "${HDC_CNPJS}" 2>/dev/null)"
        echo "emails: $(paste -sd'|' "${HDC_EMAILS}" 2>/dev/null)"
        echo "tokens: $(paste -sd'|' "${HDC_TOKENS}" 2>/dev/null)"
        echo "registrar: $(paste -sd'|' "${HDC_REGISTRARS}" 2>/dev/null)"
        echo "created: $(paste -sd'|' "${HDC_CREATED}" 2>/dev/null)"
        echo "ns_pair: $(cat "${HDC_SEED_NS_PAIR}" 2>/dev/null)"
        if [[ -s "${HDC_CNPJ_COUNTS}" ]]; then
            echo "registrobr_domaincount: $(paste -sd'|' "${HDC_CNPJ_COUNTS}" 2>/dev/null)"
        fi
        echo "tenant: $(cat "${HDC_TENANT}" 2>/dev/null)"
        echo "favicon_hash: $(cat "${HDC_FAVICON}" 2>/dev/null)"
        echo "analytics_ids: $(paste -sd'|' "${HDC_ANALYTICS}" 2>/dev/null)"
        for a in viewdns whoisxmlapi shodan fofa censys builtwith securitytrails; do
            printf 'adapter_%s: %s\n' "${a}" "$( [[ -s "${HDC_WORK}/status_${a}" ]] && cat "${HDC_WORK}/status_${a}" || echo "no-result" )"
        done
        echo "counters: candidates=${n_cands} accepted=${n_acc} review=${n_rev} weak=${n_cand}"
    } > "${HDC_REPORT}/domains_correlation_summary.txt" 2>/dev/null || true
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} hdc: ${n_acc} correlated domain(s) accepted, ${n_rev} for review (candidates=${n_cands})"
}

if [[ "${HDC_AUTORUN}" == "no" ]]; then
    hdc_src
fi
