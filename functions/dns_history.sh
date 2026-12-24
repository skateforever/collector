#!/bin/bash
#############################################################
#                                                           #
# DNS history module (-dh|--dns-history)                    #
#                                                           #
# Per-domain DNS history: resolves every name already known #
# for the target (last recon lists + everything the module  #
# recorded before) and keeps host + record history with     #
# first/last seen in collector-results. The per-domain      #
# equivalent of a SecurityTrails history lookup — see       #
# docs/dns-monitoring-modules-pt-br.md.                     #
#                                                           #
# Standalone (cron: collector -d domain -dh) or combined    #
# with --recon.                                             #
#                                                           #
# Exposes:                                                  #
#   * dns_history_run_dir                                   #
#   * dns_history_run                                       #
#                                                           #
#############################################################

dns_history_run_dir(){
    printf '%s' "${output_dir}/${domain}/history_${date_recon}"
}

# dns_history_run — one execution of the module for ${domain}. Idempotent
# per day: run_id is history_YYYYMMDD, a second run on the same day
# updates in place (first_seen never regresses, last_seen advances).
dns_history_run(){
    local run_id="history_${date_recon}"
    local hist_dir dhn_tmp dhn_report dhn_log
    local domain_safe started_at finished_at
    local prev_run_id latest_report f
    local hosts_file universe_file seen_file seen_norm
    local resolved_tsv zone_tsv all_tsv ingest_sql changes_file
    local n_hosts n_records n_seen rc=0

    hist_dir="$(dns_history_run_dir)"
    dhn_tmp="${hist_dir}/tmp"
    dhn_report="${hist_dir}/report"
    dhn_log="${hist_dir}/log/history_${date_recon}.log"
    mkdir -p "${dhn_tmp}" "${dhn_report}" "${hist_dir}/log"
    started_at="$(date +"%Y-%m-%dT%H:%M:%S%z")"

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing DNS history module (${run_id})... "

    if ! db_ensure; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} DNS history: database not ready (${collector_db})."
        return 1
    fi
    domain_safe="$(sql_escape "${domain}")"

    db_exec "${collector_db}" "INSERT OR IGNORE INTO targets (domain) VALUES ('${domain_safe}');" 2>> "${dhn_log}"
    # Previous run of THIS module strictly before today's run_id — the
    # baseline for "what disappeared". Empty on the first run ever.
    prev_run_id="$(db_exec "${collector_db}" \
        "SELECT run_id FROM monitor_runs WHERE domain='${domain_safe}' AND module='dns-history' AND run_id < '${run_id}' ORDER BY run_id DESC LIMIT 1;" \
        2>> "${dhn_log}")"
    db_exec "${collector_db}" \
        "INSERT INTO monitor_runs (domain,run_id,module,run_date,started_at,status) VALUES ('${domain_safe}','${run_id}','dns-history','${date_recon}','${started_at}','running') ON CONFLICT(domain,run_id) DO UPDATE SET run_date=excluded.run_date, started_at=excluded.started_at, finished_at=NULL, status='running', counters=NULL;" \
        2>> "${dhn_log}"

    # ── universe: recon lists + everything already recorded + fdns snapshot ──
    hosts_file="${dhn_tmp}/hosts.tmp"
    : > "${hosts_file}"
    latest_report="$(ls -1d "${output_dir}/${domain}"/recon_*/report 2>/dev/null | sort | tail -n1)"
    if [[ -n "${latest_report}" ]]; then
        for f in domains_found.txt domains_alive.txt domains_without_resolution.txt domains_thirdpart.txt; do
            [[ -s "${latest_report}/${f}" ]] && cat "${latest_report}/${f}" >> "${hosts_file}"
        done
    fi
    db_exec "${collector_db}" "SELECT fqdn FROM dns_history_hosts WHERE domain='${domain_safe}';" 2>> "${dhn_log}" >> "${hosts_file}"
    db_exec "${collector_db}" "SELECT DISTINCT fqdn FROM fdns_snapshots WHERE domain='${domain_safe}';" 2>> "${dhn_log}" >> "${hosts_file}"
    if [[ ! -s "${hosts_file}" ]]; then
        printf '%s\n%s\n' "${domain}" "www.${domain}" >> "${hosts_file}"
    fi
    universe_file="${dhn_tmp}/universe.tmp"
    grep -Ei "(\.${domain}$|^${domain}$)" "${hosts_file}" \
        | tr '[:upper:]' '[:lower:]' | sed 's/\.$//' | grep -Ev '^$' | sort -u > "${universe_file}"

    # ── resolve: A/AAAA/CNAME per host + zone records at the apex ──
    resolved_tsv="${dhn_tmp}/resolved.tsv"
    zone_tsv="${dhn_tmp}/zone.tsv"
    all_tsv="${dhn_tmp}/all_records.tsv"
    dns_resolve_tsv "${universe_file}" "${resolved_tsv}" "A AAAA CNAME"
    dns_apex_records_tsv "${domain}" "${zone_tsv}"
    { cat "${resolved_tsv}"; cat "${zone_tsv}"; } 2>/dev/null | sort -u > "${all_tsv}"

    # ── seen today: recon lists + names that answered today. A host from
    # the history that is NOT in today's recon lists and did NOT resolve
    # today simply stops advancing last_seen_run_id — that's "gone". ──
    seen_file="${dhn_tmp}/seen_today.tmp"
    seen_norm="${dhn_tmp}/seen_today_norm.tmp"
    : > "${seen_file}"
    if [[ -n "${latest_report}" ]]; then
        for f in domains_found.txt domains_alive.txt domains_without_resolution.txt domains_thirdpart.txt; do
            [[ -s "${latest_report}/${f}" ]] && cat "${latest_report}/${f}" >> "${seen_file}"
        done
    fi
    cut -f1 "${all_tsv}" >> "${seen_file}"
    grep -Ei "(\.${domain}$|^${domain}$)" "${seen_file}" \
        | tr '[:upper:]' '[:lower:]' | sed 's/\.$//' | grep -Ev '^$' | sort -u > "${seen_norm}"

    # snapshot artifact for this run (same TSV shape the DB ingests)
    cp "${all_tsv}" "${dhn_report}/dns_history_${date_recon}.txt"

    # ── ingest (single transaction) ──
    ingest_sql="${dhn_tmp}/ingest.sql"
    {
        echo ".bail on"
        echo "BEGIN IMMEDIATE;"
        awk -v sq="'" -v d="${domain_safe}" -v r="${run_id}" -v ts="${started_at}" '
            function esc(s){gsub(sq, sq sq, s); return s}
            NF {
                fqdn=esc($1)
                printf "INSERT INTO dns_history_hosts (domain,fqdn,first_seen_run_id,last_seen_run_id,first_seen_at,last_seen_at,source) VALUES (\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047observed\047) ON CONFLICT(domain,fqdn) DO UPDATE SET last_seen_run_id=excluded.last_seen_run_id, last_seen_at=excluded.last_seen_at;\n", d, fqdn, r, r, ts, ts
            }' "${seen_norm}"
        awk -v sq="'" -F'\t' -v d="${domain_safe}" -v r="${run_id}" -v ts="${started_at}" '
            function esc(s){gsub(sq, sq sq, s); return s}
            NF>=3 {
                fqdn=esc($1); val=esc($3)
                printf "INSERT INTO dns_history_records (domain,fqdn,rrtype,value,first_seen_run_id,last_seen_run_id,first_seen_at,last_seen_at) VALUES (\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047) ON CONFLICT(domain,fqdn,rrtype,value) DO UPDATE SET last_seen_run_id=excluded.last_seen_run_id, last_seen_at=excluded.last_seen_at;\n", d, fqdn, $2, val, r, r, ts, ts
            }' "${all_tsv}"
    } > "${ingest_sql}"

    n_hosts="$(grep -c . "${seen_norm}" 2>/dev/null || true)"
    n_records="$(grep -c . "${all_tsv}" 2>/dev/null || true)"
    finished_at="$(date +"%Y-%m-%dT%H:%M:%S%z")"
    {
        echo "UPDATE monitor_runs SET finished_at='${finished_at}', status='finished', counters='{\"hosts\":${n_hosts:-0},\"records\":${n_records:-0}}' WHERE domain='${domain_safe}' AND run_id='${run_id}';"
        echo "COMMIT;"
    } >> "${ingest_sql}"

    if ! db_exec "${collector_db}" < "${ingest_sql}" 2>> "${dhn_log}"; then
        db_exec "${collector_db}" "UPDATE monitor_runs SET finished_at='$(date +"%Y-%m-%dT%H:%M:%S%z")', status='failed' WHERE domain='${domain_safe}' AND run_id='${run_id}';" 2>> "${dhn_log}"
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} DNS history: ingest failed (see ${dhn_log})."
        return 1
    fi

    # ── changes vs previous run (derived from the DB, not from files) ──
    changes_file="${dhn_report}/dns_history_changes.txt"
    {
        echo "# dns_history changes — ${domain} — run ${run_id} — previous: ${prev_run_id:-none}"
        echo "# hosts seen today: ${n_hosts} | records resolved today: ${n_records}"
        if [[ -z "${prev_run_id}" ]]; then
            echo "## first run — no previous baseline (${n_hosts} hosts, ${n_records} records recorded)"
        else
            echo "## new hosts"
            db_exec "${collector_db}" "SELECT fqdn FROM dns_history_hosts WHERE domain='${domain_safe}' AND first_seen_run_id='${run_id}' ORDER BY fqdn;" 2>> "${dhn_log}"
            echo "## gone hosts"
            db_exec "${collector_db}" "SELECT fqdn FROM dns_history_hosts WHERE domain='${domain_safe}' AND last_seen_run_id='${prev_run_id}' ORDER BY fqdn;" 2>> "${dhn_log}"
            echo "## new records on previously known hosts"
            db_exec "${collector_db}" "SELECT r.fqdn||' '||r.rrtype||' '||r.value FROM dns_history_records r JOIN dns_history_hosts h ON h.domain=r.domain AND h.fqdn=r.fqdn WHERE r.domain='${domain_safe}' AND r.first_seen_run_id='${run_id}' AND h.first_seen_run_id != '${run_id}' ORDER BY r.fqdn, r.rrtype;" 2>> "${dhn_log}"
            echo "## gone records"
            db_exec "${collector_db}" "SELECT fqdn||' '||rrtype||' '||value FROM dns_history_records WHERE domain='${domain_safe}' AND last_seen_run_id='${prev_run_id}' ORDER BY fqdn, rrtype;" 2>> "${dhn_log}"
        fi
    } > "${changes_file}" 2>> "${dhn_log}"

    echo -e "\t\t      * hosts today: ${n_hosts} | records today: ${n_records}"
    echo -e "\t\t      * report: ${dhn_report}/dns_history_${date_recon}.txt"
    echo -e "\t\t      * changes: ${changes_file}"
    return ${rc}
}
