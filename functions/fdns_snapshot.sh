#!/bin/bash
#############################################################
#                                                           #
# FDNS snapshot module (-fs|--fdns-snapshot)                #
#                                                           #
# Per-domain "Rapid7 FDNS" equivalent: builds the name      #
# universe for the target (history + recon + CT + wordlist  #
# + NSEC walk/zone transfer), detects the zone wildcard,    #
# resolves every name and stores a dated forward-DNS        #
# snapshot in collector-results (fdns_snapshots). See       #
# docs/dns-monitoring-modules-pt-br.md.                     #
#                                                           #
# Standalone (cron: collector -d domain -fs) or combined    #
# with --recon.                                             #
#                                                           #
# Exposes:                                                  #
#   * fdns_snapshot_run_dir                                 #
#   * fdns_snapshot_run                                     #
#                                                           #
#############################################################

fdns_snapshot_run_dir(){
    printf '%s' "${output_dir}/${domain}/fdns_${date_recon}"
}

# fdns_wildcard_probe — resolve 3 random labels under the zone and record
# every answer value. A non-empty result means the zone answers wildcards;
# rows resolving to one of these values are marked wildcard=1 (kept in the
# raw snapshot, excluded from fdns_snapshot.tsv).
fdns_wildcard_probe(){
    local zone="$1"
    local out_file="$2"
    local i label rt v
    : > "${out_file}"
    for i in 1 2 3; do
        label="$(printf 'x%05d%05d' "${RANDOM}" "${RANDOM}")"
        for rt in A AAAA CNAME; do
            while IFS= read -r v; do
                [[ -z "${v}" ]] && continue
                printf '%s\n' "${v%.}" >> "${out_file}"
            done < <(dig_safe "${rt}" "${label}.${zone}")
        done
    done
    sort -u -o "${out_file}" "${out_file}" 2>/dev/null
}

# fdns_crt_hosts — historical names from crt.sh (keyless, same query the
# crt.sh source uses) scoped to the zone.
fdns_crt_hosts(){
    local zone="$1"
    local out_file="$2"
    local user_agent attempt
    : > "${out_file}"
    unset user_agent
    user_agent="$(get_user_agent)"
    for attempt in 1 2 3; do
        curl "${curl_options_slow[@]}" -H "User-agent: ${user_agent}" \
            "https://crt.sh/?q=%25.${zone}&output=json" > "${out_file}.json" 2>/dev/null
        [[ -s "${out_file}.json" ]] && head -c 1 "${out_file}.json" | grep -qE '^\[|\{' && break
        sleep $(( attempt * 5 ))
    done
    if [[ -s "${out_file}.json" ]]; then
        jq -r '.[]?.name_value // empty' "${out_file}.json" 2>/dev/null \
            | sed 's/^\*\.//' | tr '[:upper:]' '[:lower:]' \
            | grep -Ei "(\.${zone}$|^${zone}$)" | sort -u > "${out_file}"
    fi
    rm -f "${out_file}.json"
}

# fdns_nsec_walk — NSEC zone walk (same per-step logic as the nsec-walk
# source; NSEC3 zones are skipped, they cannot be walked).
fdns_nsec_walk(){
    local zone="$1"
    local out_file="$2"
    local ns ns_ip chk cur owner next ans it=0
    : > "${out_file}"
    ns="$(dig_safe NS "${zone}" | head -1 | sed 's/\.$//')"
    [[ -z "${ns}" ]] && return 0
    ns_ip="$(dig_safe A "${ns}" | grep -Eo "${IPv4_regex}" | head -1)"
    [[ -z "${ns_ip}" ]] && return 0
    chk="$(dig_timeout +dnssec NSEC3PARAM "${zone}" "@${ns_ip}" | grep -c 'NSEC3PARAM')"
    [[ "${chk}" -gt 0 ]] && return 0
    cur="${zone}"
    while [[ "${it}" -lt 2000 ]]; do
        it=$((it + 1))
        ans="$(dig_timeout +dnssec NSEC "${cur}" "@${ns_ip}")"
        owner="$(echo "${ans}" | awk '/NSEC/{print $1}' | sed 's/\.$//' | tr '[:upper:]' '[:lower:]' | head -1)"
        next="$(echo "${ans}" | awk '/NSEC/{print $5}' | sed 's/\.$//' | tr '[:upper:]' '[:lower:]' | head -1)"
        if [[ -n "${owner}" ]]; then
            echo "${owner}" | grep -Ei "(\.${zone}$|^${zone}$)" >> "${out_file}"
        fi
        if [[ -z "${next}" || "${next}" == "${zone}" || "${next}" == "${cur}" ]]; then
            break
        fi
        cur="${next}"
    done
    sort -u -o "${out_file}" "${out_file}" 2>/dev/null
}

# fdns_zone_transfer_hosts — owner names from an AXFR, when the zone
# allows one (same success test as the zonetransfer source).
fdns_zone_transfer_hosts(){
    local zone="$1"
    local out_file="$2"
    local ns res
    : > "${out_file}"
    for ns in $(dig_safe NS "${zone}" | sed 's/\.$//'); do
        res="$(dig_timeout AXFR "@${ns}" "${zone}")"
        [[ -z "${res}" ]] && continue
        echo "${res}" | grep -qiE "Transfer failed\.|servers could be reached|timed out\.|network unreachable\." && continue
        echo "${res}" | awk 'NF>=5 && $4=="IN" {print $1}' \
            | sed 's/\.$//' | tr '[:upper:]' '[:lower:]' \
            | grep -Ei "(\.${zone}$|^${zone}$)" >> "${out_file}"
    done
    sort -u -o "${out_file}" "${out_file}" 2>/dev/null
}

# fdns_snapshot_run — one execution of the module for ${domain}. The
# snapshot for a day is immutable: run_id = fdns_YYYYMMDD, and a re-run on
# the same day replaces that run's rows inside one transaction.
fdns_snapshot_run(){
    local run_id="fdns_${date_recon}"
    local fdns_dir fsn_tmp fsn_report fsn_log
    local domain_safe started_at finished_at prev_run_id
    local latest_report f wl
    local wc_file universe_raw universe_file
    local resolved_tsv zone_tsv all_tsv flagged_tsv
    local ingest_sql diff_file n_universe n_resolved n_wildcard rc=0

    fdns_dir="$(fdns_snapshot_run_dir)"
    fsn_tmp="${fdns_dir}/tmp"
    fsn_report="${fdns_dir}/report"
    fsn_log="${fdns_dir}/log/fdns_${date_recon}.log"
    mkdir -p "${fsn_tmp}" "${fsn_report}" "${fdns_dir}/log"
    started_at="$(date +"%Y-%m-%dT%H:%M:%S%z")"

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing FDNS snapshot module (${run_id})... "

    if ! db_ensure; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} FDNS snapshot: database not ready (${collector_db})."
        return 1
    fi
    domain_safe="$(sql_escape "${domain}")"

    db_exec "${collector_db}" "INSERT OR IGNORE INTO targets (domain) VALUES ('${domain_safe}');" 2>> "${fsn_log}"
    prev_run_id="$(db_exec "${collector_db}" \
        "SELECT run_id FROM monitor_runs WHERE domain='${domain_safe}' AND module='fdns-snapshot' AND run_id < '${run_id}' ORDER BY run_id DESC LIMIT 1;" \
        2>> "${fsn_log}")"
    db_exec "${collector_db}" \
        "INSERT INTO monitor_runs (domain,run_id,module,run_date,started_at,status) VALUES ('${domain_safe}','${run_id}','fdns-snapshot','${date_recon}','${started_at}','running') ON CONFLICT(domain,run_id) DO UPDATE SET run_date=excluded.run_date, started_at=excluded.started_at, finished_at=NULL, status='running', counters=NULL;" \
        2>> "${fsn_log}"

    # ── 1. wildcard probe (before enumerating; random labels) ──
    wc_file="${fsn_tmp}/wildcard.txt"
    fdns_wildcard_probe "${domain}" "${wc_file}"

    # ── 2. universe ──
    universe_raw="${fsn_tmp}/universe_raw.tmp"
    universe_file="${fsn_tmp}/universe.tmp"
    : > "${universe_raw}"
    printf '%s\n%s\n' "${domain}" "www.${domain}" >> "${universe_raw}"
    latest_report="$(ls -1d "${output_dir}/${domain}"/recon_*/report 2>/dev/null | sort | tail -n1)"
    if [[ -n "${latest_report}" ]]; then
        for f in domains_found.txt domains_alive.txt domains_without_resolution.txt domains_thirdpart.txt; do
            [[ -s "${latest_report}/${f}" ]] && cat "${latest_report}/${f}" >> "${universe_raw}"
        done
    fi
    db_exec "${collector_db}" "SELECT fqdn FROM dns_history_hosts WHERE domain='${domain_safe}';" 2>> "${fsn_log}" >> "${universe_raw}"
    db_exec "${collector_db}" "SELECT DISTINCT fqdn FROM fdns_snapshots WHERE domain='${domain_safe}';" 2>> "${fsn_log}" >> "${universe_raw}"
    # CT history (keyless)
    fdns_crt_hosts "${domain}" "${fsn_tmp}/crt.txt"
    [[ -s "${fsn_tmp}/crt.txt" ]] && cat "${fsn_tmp}/crt.txt" >> "${universe_raw}"
    # wordlist brute-force (same dns_wordlists array as -s|--subdomain-brute)
    if [[ "${#dns_wordlists[@]}" -gt 0 ]]; then
        for wl in "${dns_wordlists[@]}"; do
            [[ -s "${wl}" ]] || continue
            sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "${wl}" \
                | grep -Ev '^$|^#' | sort -u \
                | awk -v d="${domain}" '{printf "%s.%s\n", tolower($0), d}' >> "${universe_raw}"
        done
    else
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} FDNS snapshot: no dns_wordlists configured (conf.d/functions.conf) — continuing with history + CT only."
    fi
    # NSEC walk / zone transfer, when the zone allows them
    fdns_nsec_walk "${domain}" "${fsn_tmp}/nsec.txt"
    [[ -s "${fsn_tmp}/nsec.txt" ]] && cat "${fsn_tmp}/nsec.txt" >> "${universe_raw}"
    fdns_zone_transfer_hosts "${domain}" "${fsn_tmp}/axfr.txt"
    [[ -s "${fsn_tmp}/axfr.txt" ]] && cat "${fsn_tmp}/axfr.txt" >> "${universe_raw}"

    grep -Ei "(\.${domain}$|^${domain}$)" "${universe_raw}" \
        | tr '[:upper:]' '[:lower:]' | sed 's/\.$//' | grep -Ev '^$' | sort -u > "${universe_file}"

    # ── 3. resolve ──
    resolved_tsv="${fsn_tmp}/resolved.tsv"
    zone_tsv="${fsn_tmp}/zone.tsv"
    all_tsv="${fsn_tmp}/all_records.tsv"
    dns_resolve_tsv "${universe_file}" "${resolved_tsv}" "A AAAA CNAME"
    dns_apex_records_tsv "${domain}" "${zone_tsv}"
    { cat "${resolved_tsv}"; cat "${zone_tsv}"; } 2>/dev/null | sort -u > "${all_tsv}"

    # ── 4. mark wildcard rows (value in the wildcard answer set) ──
    flagged_tsv="${fsn_tmp}/flagged.tsv"
    awk -F'\t' -v wcf="${wc_file}" '
        BEGIN { while ((getline line < wcf) > 0) { if (line != "") w[line]=1 } }
        NF>=3 {
            flag=0
            if ($2 != "TXT" && $2 != "MX" && $2 != "NS" && $2 != "CAA" && $2 != "SOA" && ($3 in w)) flag=1
            printf "%s\t%s\t%s\t%d\n", $1, $2, $3, flag
        }' "${all_tsv}" > "${flagged_tsv}"

    # artifacts: raw (all rows + flag), clean view (wildcard=0), diff
    cp "${flagged_tsv}" "${fsn_report}/fdns_snapshot_all.tsv"
    awk -F'\t' '$4 == 0 {print $1"\t"$2"\t"$3}' "${flagged_tsv}" > "${fsn_report}/fdns_snapshot.tsv"

    # ── 5. ingest (snapshot replaced inside one transaction) ──
    ingest_sql="${fsn_tmp}/ingest.sql"
    {
        echo ".bail on"
        echo "BEGIN IMMEDIATE;"
        echo "DELETE FROM fdns_snapshots WHERE domain='${domain_safe}' AND snapshot_run_id='${run_id}';"
        awk -v sq="'" -F'\t' -v d="${domain_safe}" -v r="${run_id}" '
            function esc(s){gsub(sq, sq sq, s); return s}
            NF>=4 {
                printf "INSERT INTO fdns_snapshots (domain,snapshot_run_id,fqdn,rrtype,value,wildcard) VALUES (\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,%s);\n", d, r, esc($1), $2, esc($3), $4
            }' "${flagged_tsv}"
    } > "${ingest_sql}"

    n_universe="$(grep -c . "${universe_file}" 2>/dev/null || true)"
    n_resolved="$(awk -F'\t' '$4 == 0 {print $1}' "${flagged_tsv}" | sort -u | grep -c . 2>/dev/null || true)"
    n_wildcard="$(awk -F'\t' '$4 == 1' "${flagged_tsv}" | grep -c . 2>/dev/null || true)"
    finished_at="$(date +"%Y-%m-%dT%H:%M:%S%z")"
    {
        echo "UPDATE monitor_runs SET finished_at='${finished_at}', status='finished', counters='{\"universe\":${n_universe:-0},\"resolved\":${n_resolved:-0},\"wildcard_rows\":${n_wildcard:-0}}' WHERE domain='${domain_safe}' AND run_id='${run_id}';"
        echo "COMMIT;"
    } >> "${ingest_sql}"

    if ! db_exec "${collector_db}" < "${ingest_sql}" 2>> "${fsn_log}"; then
        db_exec "${collector_db}" "UPDATE monitor_runs SET finished_at='$(date +"%Y-%m-%dT%H:%M:%S%z")', status='failed' WHERE domain='${domain_safe}' AND run_id='${run_id}';" 2>> "${fsn_log}"
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} FDNS snapshot: ingest failed (see ${fsn_log})."
        return 1
    fi

    # ── 6. diff vs the previous snapshot (fqdn set) ──
    diff_file="${fsn_report}/fdns_snapshot_diff.txt"
    {
        echo "# fdns snapshot diff — ${domain} — ${run_id} — previous: ${prev_run_id:-none}"
        echo "# universe: ${n_universe} | resolved names (non-wildcard): ${n_resolved} | wildcard rows: ${n_wildcard}"
        if [[ -z "${prev_run_id}" ]]; then
            echo "## first snapshot — no previous baseline"
        else
            echo "## new fqdns"
            db_exec "${collector_db}" "SELECT fqdn FROM (SELECT DISTINCT fqdn FROM fdns_snapshots WHERE domain='${domain_safe}' AND snapshot_run_id='${run_id}' AND wildcard=0) WHERE fqdn NOT IN (SELECT DISTINCT fqdn FROM fdns_snapshots WHERE domain='${domain_safe}' AND snapshot_run_id='${prev_run_id}' AND wildcard=0) ORDER BY fqdn;" 2>> "${fsn_log}"
            echo "## gone fqdns"
            db_exec "${collector_db}" "SELECT fqdn FROM (SELECT DISTINCT fqdn FROM fdns_snapshots WHERE domain='${domain_safe}' AND snapshot_run_id='${prev_run_id}' AND wildcard=0) WHERE fqdn NOT IN (SELECT DISTINCT fqdn FROM fdns_snapshots WHERE domain='${domain_safe}' AND snapshot_run_id='${run_id}' AND wildcard=0) ORDER BY fqdn;" 2>> "${fsn_log}"
        fi
    } > "${diff_file}" 2>> "${fsn_log}"

    # Combined with --recon: also drop the diff in the recon run's
    # report_dir so llm-prompt / FTS search see it (see the matching note
    # in functions/dns_history.sh).
    if [[ "${recon_check}" == "yes" && -n "${report_dir}" && "${report_dir}" != "${fsn_report}" && -d "${report_dir}" ]]; then
        cp -f "${diff_file}" "${report_dir}/fdns_snapshot_diff.txt"
    fi

    echo -e "\t\t      * universe: ${n_universe} | names resolved (clean): ${n_resolved} | wildcard rows: ${n_wildcard}"
    echo -e "\t\t      * report: ${fsn_report}/fdns_snapshot.tsv"
    echo -e "\t\t      * diff: ${diff_file}"
    return ${rc}
}
