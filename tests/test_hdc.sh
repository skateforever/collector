#!/bin/bash
#############################################################
# sources/hdc.sh — horizontal domain correlation (hdc v2)    #
#############################################################

test_hdc_files_and_wiring(){
    assert_file "${REPO_ROOT}/sources/hdc.sh"
    assert_file "${REPO_ROOT}/support/runtime/scripts/hdc_permute.py"
    assert_file "${REPO_ROOT}/support/runtime/scripts/hdc_helper.py"
    assert_file "${REPO_ROOT}/support/runtime/scripts/favicon_mmh3.py"
    assert_contains "$(cat "${REPO_ROOT}/functions/domains_sources.sh")" "hdc.sh" "hdc must be in subdomains_recon sources"
    assert_contains "$(cat "${REPO_ROOT}/functions/files.sh")" "hdc_output.tmp" "joining_subdomains must merge hdc_output.tmp"
    assert_contains "$(cat "${REPO_ROOT}/functions/db_usage.sh")" "DELETE FROM correlated_domains" "db_delete_domains must clean correlation rows"
    assert_contains "$(cat "${REPO_ROOT}/functions/llm_prompt.sh")" "domains_correlation_found.txt" "llm-prompt must include correlation artifacts"
    assert_contains "$(cat "${REPO_ROOT}/support/web-report/app.py")" '"/targets/<domain>/correlation"' "web report correlation page"
    assert_file "${REPO_ROOT}/support/web-report/templates/correlation.html"
    assert_contains "$(cat "${REPO_ROOT}/support/web-report/templates/target.html")" "/correlation" "target page link to correlation"
    assert_contains "$(cat "${REPO_ROOT}/support/mcp/collector-mcp.py")" "def get_correlated_domains" "MCP correlation tool"
    # no CLI flag for hdc (autonomous source) — must not appear in the option registry
    assert_not_contains "$(cat "${REPO_ROOT}/functions/menu.sh")" "--hdc" "hdc must not be a CLI flag"
}

test_hdc_source_autonomous_autorun(){
    local src
    src="$(cat "${REPO_ROOT}/sources/hdc.sh")"
    assert_contains "${src}" 'HDC_AUTORUN="${HDC_NO_AUTORUN:-no}"' "autorun guard"
    assert_contains "${src}" 'if [[ "${HDC_AUTORUN}" == "no" ]]; then' "autorun condition"
}

test_hdc_helpers_and_weights(){
    HDC_NO_AUTORUN=yes load_env db_usage.sh
    # shellcheck source=/dev/null
    HDC_NO_AUTORUN=yes source "${REPO_ROOT}/sources/hdc.sh"
    assert_eq "$(hdc_norm 'HTTPS://Foo.Example.COM/path')" "foo.example.com" "hdc_norm"
    assert_eq "$(hdc_base_domain 'a.b.c6bank.com.br')" "c6bank.com.br" "hdc_base_domain ccTLD"
    assert_eq "$(hdc_base_domain 'ns1.c6bank.com')" "c6bank.com" "hdc_base_domain gTLD"
    hdc_is_provider "ns1.cloudflare.com"; assert_rc 0 "$?" "cloudflare is a shared provider"
    hdc_is_provider "c6bank.com"; assert_rc 1 "$?" "target is not a provider"
    hdc_valid_domain "bad..com"; assert_rc 1 "$?" "invalid domain rejected"
    assert_eq "$(hdc_signal_weight ownerid)" "100" "ownerid weight"
    assert_eq "$(hdc_signal_weight dkim_tenant)" "90" "dkim_tenant weight"
    assert_eq "$(hdc_signal_weight spf_include)" "45" "spf_include weight"
    assert_eq "$(hdc_signal_weight unknown_signal)" "0" "unknown signal weight"
    assert_eq "$(hdc_signal_weight brand_variant)" "20" "brand_variant weight"
    assert_eq "$(hdc_signal_weight ns_pair_own)" "70" "ns_pair_own weight"
    assert_eq "$(hdc_signal_weight ns_cluster)" "60" "ns_cluster weight"
    assert_eq "$(hdc_signal_weight mx_tenant)" "70" "mx_tenant weight"
}

test_hdc_add_candidate_filters_and_caps(){
    HDC_NO_AUTORUN=yes load_env db_usage.sh
    # shellcheck source=/dev/null
    HDC_NO_AUTORUN=yes source "${REPO_ROOT}/sources/hdc.sh"
    t_tmpdir
    HDC_DOMAIN="c6bank.com.br"
    HDC_CANDS="${T_TMP}/cands.tsv"; : > "${HDC_CANDS}"
    hdc_max_candidates=10
    hdc_add_candidate "www.c6bank.com.br" "san_cooccur" "subdomain should be skipped"
    hdc_add_candidate "google.com" "san_cooccur" "provider should be skipped"
    hdc_add_candidate "sub.c6consig.com.br" "reverse_whois" "viewdns:BANCO C6"
    hdc_add_candidate "c6bank.com" "dmarc_rua" "seed dmarc"
    hdc_add_candidate "not a domain" "permutation" "bad"
    assert_eq "$(wc -l < "${HDC_CANDS}" | tr -d ' ')" "2" "only valid non-provider candidates kept"
    assert_contains "$(cat "${HDC_CANDS}")" "c6consig.com.br" "base domain stored"
    assert_not_contains "$(cat "${HDC_CANDS}")" "google.com" "provider skipped"
    assert_not_contains "$(cat "${HDC_CANDS}")" "www.c6bank.com.br" "subdomain of target skipped"
}

test_hdc_permute_priority_order(){
    t_tmpdir
    printf 'futureinvest\n' > "${T_TMP}/names.txt"
    printf 'pay\nconsig\n' > "${T_TMP}/suf.txt"
    printf 'meu\n' > "${T_TMP}/pre.txt"
    printf 'com\ncom.br\nnet\n' > "${T_TMP}/tlds.txt"
    local out
    out="$(python3 "${REPO_ROOT}/support/runtime/scripts/hdc_permute.py" \
        --domain c6bank.com.br --names-file "${T_TMP}/names.txt" \
        --suffixes-file "${T_TMP}/suf.txt" --prefixes-file "${T_TMP}/pre.txt" \
        --tlds-file "${T_TMP}/tlds.txt" --typos yes --max 40)"
    assert_contains "${out}" "c6bank.com" "brand exact candidate"
    assert_contains "${out}" "c6bankpay.com.br" "brand+suffix candidate"
    assert_contains "${out}" "futureinvest.com.br" "tenant/owner token candidate not starved"
    assert_contains "${out}" "6cbank.com" "typo candidate"
    printf '%s\n' "${out}" | grep -qx 'c6bank.com.br' && t_fail "seed domain itself must be excluded"
    assert_eq "$(printf '%s\n' "${out}" | head -1)" "c6bank.com" "highest-priority tier comes first"
    python3 "${REPO_ROOT}/support/runtime/scripts/hdc_permute.py" \
        --domain c6bank.com.br --names-file "${T_TMP}/names.txt" \
        --suffixes-file "${T_TMP}/suf.txt" --prefixes-file "${T_TMP}/pre.txt" \
        --tlds-file "${T_TMP}/tlds.txt" --typos yes --max 40 \
        --brand-file "${T_TMP}/brand.txt" >/dev/null
    local brand
    brand="$(cat "${T_TMP}/brand.txt")"
    assert_contains "${brand}" "c6bank.com" "brand tier in --brand-file"
    assert_contains "${brand}" "c6bankpay.com.br" "brand+suffix in --brand-file"
    assert_contains "${brand}" "6cbank.com" "brand typo in --brand-file"
    assert_not_contains "${brand}" "futureinvest.com.br" "derived token is not a brand variant"
    out="$(python3 "${REPO_ROOT}/support/runtime/scripts/hdc_permute.py" \
        --domain example.com --suffixes-file "${T_TMP}/suf.txt" \
        --tlds-file "${T_TMP}/tlds.txt" --typos yes --max 5)"
    assert_eq "$(printf '%s\n' "${out}" | wc -l | tr -d ' ')" "5" "--max cap respected"
}

test_hdc_favicon_hash_known_vector(){
    t_tmpdir
    printf 'foo' > "${T_TMP}/icon.bin"
    # value checked against the reference mmh3_32(base64.encodebytes(b"foo"))
    assert_eq "$(python3 "${REPO_ROOT}/support/runtime/scripts/favicon_mmh3.py" "${T_TMP}/icon.bin")" "851989093" "favicon mmh3 hash"
    assert_eq "$(printf 'foo' | python3 "${REPO_ROOT}/support/runtime/scripts/favicon_mmh3.py")" "851989093" "favicon mmh3 via stdin"
}

test_hdc_helper_html_tags(){
    t_tmpdir
    cat > "${T_TMP}/page.html" <<'EOF'
<html><head><meta name="google-site-verification" content="abc123">
</head><body><script>gtag("G-ABC1234567"); var a="UA-12345-6"; var p="pub-1234567890123456";</script></body></html>
EOF
    local out
    out="$(python3 "${REPO_ROOT}/support/runtime/scripts/hdc_helper.py" html-tags "${T_TMP}/page.html")"
    assert_contains "${out}" "ga:UA-12345-6" "UA analytics id"
    assert_contains "${out}" "ga:G-ABC1234567" "GA4 id"
    assert_contains "${out}" "adsense:pub-1234567890123456" "AdSense id"
    assert_contains "${out}" "verify:google-site-verification=abc123" "meta verification token"
    cat > "${T_TMP}/links.html" <<'EOF'
<a href="https://www.c6beneficios.com.br/">x</a><script src="https://cdn.navdmp.com/a.js"></script>
<link href="//c6globalinvest.com/logo.png">
EOF
    out="$(python3 "${REPO_ROOT}/support/runtime/scripts/hdc_helper.py" links "${T_TMP}/links.html")"
    assert_contains "${out}" "www.c6beneficios.com.br" "links href host"
    assert_contains "${out}" "cdn.navdmp.com" "links script host"
    assert_contains "${out}" "c6globalinvest.com" "protocol-relative URL host"
}

test_hdc_helper_viewdns_rows_and_rdap(){
    t_tmpdir
    cat > "${T_TMP}/viewdns.html" <<'EOF'
<table><tr><th>Domain</th><th>Date</th></tr>
<tr><td>c6consig.com.br</td><td>2020-01-01</td></tr>
<tr><td>Not A Domain</td><td>x</td></tr></table>
EOF
    assert_eq "$(python3 "${REPO_ROOT}/support/runtime/scripts/hdc_helper.py" viewdns-rows "${T_TMP}/viewdns.html")" "c6consig.com.br" "viewdns row parsed"
    cat > "${T_TMP}/rdap.json" <<'EOF'
{"ldhName":"c6bank.com.br","nameservers":[{"ldhName":"ns1.cloudflare.com."}],
 "events":[{"eventAction":"registration","eventDate":"2019-01-01T00:00:00Z"}],
 "entities":[{"handle":"31872495000172","roles":["registrant"],"vcardArray":["vcard",[["fn",{},"text","BANCO C6 S/A"],["email",{},"text","csirt@c6bank.com"]]]},
              {"handle":"146","roles":["registrar"],"vcardArray":["vcard",[["fn",{},"text","GoDaddy.com, LLC"],["email",{},"text","abuse@godaddy.com"]]]}]}
EOF
    local out
    out="$(python3 "${REPO_ROOT}/support/runtime/scripts/hdc_helper.py" rdap-extract "${T_TMP}/rdap.json")"
    assert_contains "${out}" "owner	BANCO C6 S/A" "rdap owner"
    assert_contains "${out}" "email	csirt@c6bank.com" "rdap email"
    assert_contains "${out}" "cnpj	31872495000172" "rdap CNPJ handle"
    assert_contains "${out}" "ns	ns1.cloudflare.com" "rdap nameserver"
    assert_not_contains "${out}" "owner	GoDaddy" "registrar entity must not be treated as owner"
    assert_contains "${out}" "registrar	GoDaddy.com, LLC" "registrar entity recorded separately"
    assert_contains "${out}" "created	2019-01-01" "top-level registration event"
    assert_not_contains "${out}" "abuse@godaddy.com" "registrar email must be ignored"
}

test_hdc_db_write_levels_and_delete(){
    have_fts5 || return 0
    t_db_env db_usage.sh
    db_ensure >/dev/null 2>&1
    # shellcheck source=/dev/null
    HDC_NO_AUTORUN=yes source "${REPO_ROOT}/sources/hdc.sh"
    domain="c6bank.com.br"
    date_recon="20260101"
    HDC_WORK="${T_TMP}/hdcm"; mkdir -p "${HDC_WORK}"
    HDC_REPORT="${report_dir}"
    printf '%s\n' \
        "c6bank.com	215	dmarc_rua,dkim_tenant	dmarc_rua=rua=csirt@c6bank.com;dkim_tenant=tenant=futureinvest	accepted" \
        "c6consig.example	60	reverse_whois	reverse_whois=viewdns:BANCO C6	review" \
        "weak.example	0	permutation	permutation=generated	candidate" \
        > "${report_dir}/domains_correlation_evidence.tsv"
    hdc_db_write
    assert_eq "$(sqlite3 "${collector_db}" "SELECT COUNT(*) FROM correlated_domains WHERE domain='c6bank.com.br';")" "2" "accepted+review persisted, weak excluded"
    assert_eq "$(sqlite3 "${collector_db}" "SELECT level || ':' || score FROM correlated_domains WHERE fqdn='c6bank.com';")" "accepted:215" "accepted row"
    assert_eq "$(sqlite3 "${collector_db}" "SELECT level || ':' || last_seen_run_id FROM correlated_domains WHERE fqdn='c6consig.example';")" "review:recon_20260101" "review row"
    # db_delete_domains (-dd) must also remove correlation rows
    db_delete_domains c6bank.com.br >/dev/null 2>&1
    assert_eq "$(sqlite3 "${collector_db}" "SELECT COUNT(*) FROM correlated_domains WHERE domain='c6bank.com.br';")" "0" "correlation rows deleted with the domain"
}

test_hdc_helper_cluster_signals(){
    t_tmpdir
    printf '%s\n' \
        "c6bank.com	brand_variant	brand" \
        "c6bank.com	html_tag	id=gtm:GTM-WPNQXBF" \
        "c6bank.dev	brand_variant	brand" \
        "c6bank.dev	permutation	generated" \
        "c6bank.org	brand_variant	brand" \
        "c6bank.org	permutation	generated" \
        "6cbank.com	brand_variant	brand" \
        "6cbank.com	permutation	generated" \
        "c6bank.biz	brand_variant	brand" \
        "c6bank.biz	permutation	generated" \
        "c6bank.site	brand_variant	brand" \
        "c6bank.site	permutation	generated" \
        "c6bank.store	brand_variant	brand" \
        "c6bank.store	permutation	generated" \
        "c6bank.capital	brand_variant	brand" \
        "c6bank.capital	permutation	generated" \
        "cbank.biz	brand_variant	brand" \
        "cbank.cash	brand_variant	brand" \
        "c6.org	brand_variant	brand" \
        "cbank.app	brand_variant	brand" \
        "c6b.dev	brand_variant	brand" \
        "cbank.cloud	brand_variant	brand" > "${T_TMP}/cands.tsv"
    printf 'c6bank.com\thtml_tag\tid=gtm:GTM-WPNQXBF\n' > "${T_TMP}/deep.tsv"
    printf '%s\n' \
        "c6bank.dev	meta_ns_pair	damon.ns.cloudflare.com,joan.ns.cloudflare.com" \
        "c6bank.dev	meta_registrar	GoDaddy.com, LLC" \
        "c6bank.dev	meta_created	2019-03-07" \
        "c6bank.dev	meta_mx	hom-c6bank-com.mail.protection.outlook.com" \
        "c6bank.com	meta_ns_pair	damon.ns.cloudflare.com,joan.ns.cloudflare.com" \
        "c6bank.com	meta_registrar	GoDaddy.com, LLC" \
        "c6bank.com	meta_created	2018-03-07" \
        "c6bank.org	meta_ns_pair	imani.ns.cloudflare.com,troy.ns.cloudflare.com" \
        "c6bank.org	meta_registrar	GoDaddy.com, LLC" \
        "c6bank.org	meta_created	2018-06-28" \
        "6cbank.com	meta_ns_pair	imani.ns.cloudflare.com,troy.ns.cloudflare.com" \
        "6cbank.com	meta_registrar	GoDaddy.com, LLC" \
        "6cbank.com	meta_created	2019-12-28" \
        "c6bank.capital	meta_ns_pair	imani.ns.cloudflare.com,troy.ns.cloudflare.com" \
        "c6bank.capital	meta_registrar	GoDaddy.com, LLC" \
        "c6bank.capital	meta_created	2018-06-19" \
        "c6bank.biz	meta_ns_pair	ns05.domaincontrol.com,ns06.domaincontrol.com" \
        "c6bank.biz	meta_registrar	GoDaddy.com, LLC" \
        "c6bank.biz	meta_created	2022-10-24" \
        "c6bank.store	meta_ns_pair	ns57.domaincontrol.com,ns58.domaincontrol.com" \
        "c6bank.store	meta_registrar	GoDaddy.com, LLC" \
        "c6bank.store	meta_created	2022-10-24" \
        "c6bank.site	meta_registrar	GoDaddy.com, LLC" \
        "c6bank.site	meta_created	2022-10-24" \
        "cbank.biz	meta_ns_pair	pdns05.domaincontrol.com,pdns06.domaincontrol.com" \
        "cbank.biz	meta_registrar	GoDaddy.com, LLC" \
        "cbank.biz	meta_created	2014-05-20" \
        "cbank.cash	meta_ns_pair	ns45.domaincontrol.com,ns46.domaincontrol.com" \
        "c6.org	meta_ns_pair	ns1.afternic.com,ns2.afternic.com" \
        "cbank.app	meta_ns_pair	ns1.afternic.com,ns2.afternic.com" \
        "c6b.dev	meta_ns_pair	launch1.spaceship.net,launch2.spaceship.net" \
        "cbank.cloud	meta_ns_pair	launch1.spaceship.net,launch2.spaceship.net" > "${T_TMP}/meta.tsv"
    printf '%s\n' \
        "brand_variant	20" "html_tag	80" "ns_pair_own	70" "ns_cluster	60" \
        "registrar_shared	30" "created_cluster	40" "mx_tenant	70" "permutation	0" > "${T_TMP}/weights.tsv"
    printf '%s\n' \
        "ns_pair	damon.ns.cloudflare.com,joan.ns.cloudflare.com" \
        "registrar	GoDaddy.com, LLC" "created	2018-03-05" \
        "accept	80" "create_days	180" "min_cluster	2" \
        "own	c6bank.com" "own	c6bank.com.br" > "${T_TMP}/seed.tsv"
    local out
    out="$(python3 "${REPO_ROOT}/support/runtime/scripts/hdc_helper.py" clusters \
        "${T_TMP}/cands.tsv" "${T_TMP}/deep.tsv" "${T_TMP}/meta.tsv" \
        "${T_TMP}/weights.tsv" "${T_TMP}/seed.tsv")"
    assert_contains "${out}" "c6bank.dev	ns_pair_own" "NS pair shared with seed"
    assert_contains "${out}" "c6bank.dev	mx_tenant" "MX tenant pointing at known org domain"
    assert_contains "${out}" "c6bank.org	ns_cluster" "brand variants sharing NS pair cluster"
    assert_contains "${out}" "c6bank.org	created_cluster" "creation window near a known org domain"
    assert_contains "${out}" "c6bank.biz	created_cluster	created=2022-10-24;batch=3" "same-day batch"
    assert_contains "${out}" "cbank.biz	registrar_shared" "shared registrar"
    assert_not_contains "${out}" "cbank.biz	created_cluster" "old registration is not a creation-window match"
    assert_contains "${out}" "cbank.cash	registrar_shared	registrar=GoDaddy.com, LLC (via domaincontrol.com NS)" "registrar inferred from GoDaddy DNS when RDAP is unavailable"
    assert_not_contains "${out}" "afternic" "marketplace NS pairs are generic, never clustered"
    assert_not_contains "${out}" "c6.org	ns_cluster" "afternic pair must not create a cluster"
    assert_not_contains "${out}" "spaceship" "non-Cloudflare pairs must not cluster"
}


test_hdc_zone_import(){
    t_tmpdir
    HDC_NO_AUTORUN=yes load_env db_usage.sh
    # shellcheck source=/dev/null
    HDC_NO_AUTORUN=yes source "${REPO_ROOT}/sources/hdc.sh"
    local work="${T_TMP}/zone_work"
    mkdir -p "${work}"
    HDC_WORK="${work}"
    HDC_DOMAIN="c6bank.com"
    HDC_CANDS="${work}/cands.tsv"
    HDC_FAMILY_TOKENS="${work}/family"
    HDC_OWNERS="${work}/owners"
    HDC_OWNER_NORM="${work}/ownernorm"
    HDC_CNPJS="${work}/cnpjs"
    : > "${HDC_CANDS}"
    printf '%s\n' "c6taggy" > "${HDC_FAMILY_TOKENS}"
    printf '%s\n' "BANCO C6 S/A" > "${HDC_OWNERS}"
    printf '%s\n' "banco c6 s a" > "${HDC_OWNER_NORM}"
    printf '%s\n' "31872495000172" > "${HDC_CNPJS}"
    printf '%s\n' \
        "c6taggy.com	BANCO C6 S/A	31.872.495/0001-72" \
        "c6bank-infra.com" \
        "unrelated-example.org" > "${work}/zone.txt"
    hdc_zone_files=("${work}/zone.txt")
    hdc_zone_max_lines=50
    hdc_max_candidates=100
    hdc_pivot_zone
    local out
    out="$(cat "${HDC_CANDS}")"
    assert_contains "${out}" "c6taggy.com	zone_owner" "zone line with matching CNPJ/owner becomes zone_owner"
    assert_contains "${out}" "c6bank-infra.com	zone_match" "zone line with brand token becomes zone_match"
    assert_not_contains "${out}" "unrelated-example.org" "unrelated zone line is ignored"
}
