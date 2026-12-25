#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * banner                                                #
#   * reset_vars                                            #
#   * get_user_agent                                        #
#   * dig_safe                                              #
#   * dig_timeout                                           #
#   * log_source_error                                      #
#                                                           #
#############################################################

# Always print the banner
banner(){
echo -e "                                 __ __             __
                    ____ ____   / // /___   ____ _/ /_ ____   ____
                   / __// __ \ / // // _ \ / __//_ __// __ \ / __/ 
                  / /__/ /_/ // // // ___// /__ / /_ / /_/ // /  
                  \___/\____//_//_/ \___/ \___/ \__/ \____//_/   

                                                     by skate4ever
"
}

# Always reset the variables to run the collector
reset_vars(){
    unset directory_structure
    unset domain_check
    unset domainlist_check
    unset excluded_domains
    unset excludedomain_check
    unset excludedomain_list
    unset excludedomainlist_check
    unset limit_urls
    unset limiturls_check
    # output_dir intentionally NOT unset here: it's set by conf.d/operation.conf at
    # source-time (currently pinned to /opt/collector/outputs by the
    # Dockerfile) and the collector runs exclusively inside Docker. The
    # CLI flag -o/--output that previously could override it was removed,
    # so the cfg value is now the single source of truth.
    unset use_proxy
    unset recon_check
    unset dns_wordlists
    unset subdomainbrute_check
    unset url_check
    unset url_verify
    unset url_domain
    unset webapp_crawler_check
    unset webapp_discovery_check
    unset webapp_enum_check
    unset webapp_scan_check
    unset webapp_xss_confirm_check
    unset webapp_port_detect
    unset webapp_wordlists
    unset delete_domains_check
    unset delete_domains_tokens
    unset delete_domains
    unset report_up_check
    unset mcp_up_check
    unset shutdown_check
    unset dry_run_check
    unset vhost_check_check
    unset args_count
    unset watch_check
    unset recon_replay_args
    unset dnshistory_check
    unset fdnssnapshot_check
}

# scan_js_secrets and scan_js_params moved to scans/js_scans.sh.

# cleanup_etc_hosts and build_consolidated_urls moved to functions/files.sh.

# llm_emit_artifact and build_llm_prompt moved to functions/llm_prompt.sh.

# db_usage moved to functions/db_usage.sh.


# web-report lifecycle moved to functions/web_report.sh.
# start_cloudflare_tunnel moved to functions/cloudflare_tunnel.sh.

wait_with_timeout(){
    local pattern="$1"
    local max_procs="${2:-1}"
    local timeout_secs="${3:-3600}"
    local elapsed=0
    local proc_count

    while true; do
        # Gets the process count with safe error handling
        proc_count=$(pgrep -cf "${pattern}" 2>/dev/null)
        local pgrep_result=$?

        # If pgrep failed (found nothing or errored)
        if [[ ${pgrep_result} -eq 1 ]]; then
            # Exit code 1 = No processes matched (expected)
            proc_count=0
        elif [[ ${pgrep_result} -ne 0 ]]; then
            # Real error (permission, syntax, etc) - fail openly
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} ERROR: pgrep failed (exit code: ${pgrep_result}) for pattern '${pattern}'. Possible permission issue."
            return 1
        fi

        # Detailed log for debugging
        [[ ${elapsed} -eq 0 ]] && echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Waiting for '${pattern}' to drop below ${max_procs} procs (currently: ${proc_count})"

        # Check the limit condition
        if [[ ${proc_count} -lt ${max_procs} ]]; then
            break
        fi

        sleep 5
        ((elapsed += 5))
        if [[ "${elapsed}" -ge "${timeout_secs}" ]]; then
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} WARNING: wait timed out after ${timeout_secs}s for '${pattern}' (${proc_count} procs still running), killing stale processes"
            pkill -9 -f "${pattern}" 2>/dev/null
            sleep 2
            break
        fi
    done
}

validate_ipv4_file(){
    local file="$1"
    if [[ ! -s "${file}" ]]; then return 0; fi
    local total valid invalid
    total=$(wc -l < "${file}")
    valid=$(awk '{print $NF}' "${file}" | grep -cE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || echo 0)
    invalid=$((total - valid))
    if [[ "${invalid}" -gt 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} WARNING: ${file} has ${invalid}/${total} invalid entries. Cleaning..."
        awk '{if ($NF ~ /^([0-9]{1,3}\.){3}[0-9]{1,3}$/) print}' "${file}" > "${file}.clean" && mv "${file}.clean" "${file}"
    fi
}

# Escape dots in a domain name for use in regex patterns.
escape_domain_re(){
    printf '%s' "${1//./\\.}"
}

# count_lines — safe `wc -l` for files that may not exist yet (e.g. a scan
# type that wasn't enabled this run). A plain `wc -l < "$file" 2>/dev/null`
# doesn't actually suppress a missing file: redirections apply left to
# right, so the failing `<` open error prints to the terminal BEFORE
# `2>/dev/null` takes effect. Checking existence first avoids that failing
# redirect altogether.
count_lines(){
    [[ -s "$1" ]] && wc -l < "$1" || echo 0
}

# run_summary_dns_monitor — closing line for a standalone -dh/-fs run.
# run_summary() above is built around the recon counters (domains_found,
# infra_ipv4, nuclei results), which a monitor-only run does not produce;
# this one reports the module rows the run just wrote to monitor_runs.
run_summary_dns_monitor(){
    local rows line
    rows="$(db_exec "${collector_db}" \
        "SELECT module||': '||run_id||' — '||COALESCE(counters,'-')||' ('||COALESCE(status,'-')||')' FROM monitor_runs WHERE domain='$(sql_escape "${domain}")' AND run_id IN ('history_${date_recon}','fdns_${date_recon}') ORDER BY run_id;" \
        2>/dev/null)"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Monitor Summary:"
    if [[ -n "${rows}" ]]; then
        while IFS= read -r line; do
            [[ -z "${line}" ]] && continue
            echo -e "\t\t      * ${line}"
        done <<< "${rows}"
    fi
    echo -e "\t\t      * Duration:          $((SECONDS / 60))m $((SECONDS % 60))s"
}

# run_summary — end-of-run summary + notify
run_summary(){
    local summary_target="${1:-${domain}}"
    local n_found n_alive n_ips n_webapps n_findings
    n_found="$(count_lines "${report_dir}/domains_found.txt")"
    n_alive="$(count_lines "${report_dir}/domains_alive.txt")"
    n_ips="$(count_lines "${report_dir}/infra_ipv4.txt")"
    n_webapps="$(count_lines "${report_dir}/webapp_consolidated.txt")"
    n_findings="$(count_lines "${nuclei_scan_file}")"

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Run Summary:"
    echo -e "\t\t      * Subdomains found:  ${n_found}"
    echo -e "\t\t      * Subdomains alive:  ${n_alive}"
    echo -e "\t\t      * Unique IPs:        ${n_ips}"
    echo -e "\t\t      * Web apps:          ${n_webapps}"
    echo -e "\t\t      * Nuclei findings:   ${n_findings}"
    echo -e "\t\t      * Duration:          $((SECONDS / 60))m $((SECONDS % 60))s"

    # A run that found nothing at all reads identically to a clean run in
    # this channel — same neutral tone, operator has to read the numbers
    # to notice. Zero subdomains AND zero alive hosts is as likely to mean
    # "wrong domain / broken DNS in the container / expired API key" as
    # "target genuinely has no footprint," so it earns a distinct message
    # instead of blending into every other "Run complete: ..." line.
    if [[ "${n_found}" -eq 0 && "${n_alive}" -eq 0 ]]; then
        printf "Run complete but found NOTHING: %s — check target reachability/config (%dm%ds)" \
            "${summary_target}" "$((SECONDS / 60))" "$((SECONDS % 60))" \
            | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
    else
        printf "Run complete: %s | %s subdomains | %s alive | %s webapps | %s findings | %dm%ds" \
            "${summary_target}" "${n_found}" "${n_alive}" "${n_webapps}" "${n_findings}" \
            "$((SECONDS / 60))" "$((SECONDS % 60))" \
            | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
    fi
}

# vhost_dedupe_fingerprint_clusters — drop hits that are really a shared
# default/catch-all page, not N distinct vhosts. vhost_check/vhost_probe's
# baseline+reproducibility check only proves a candidate differs from random
# noise and repeats the same way twice — it does NOT prove the candidate
# routes to a genuinely distinct backend. A target whose "no such vhost"
# handler returns the exact same byte-identical page for every plausible-
# looking Host header (as opposed to the random baseline strings) clears
# that bar for EVERY candidate in the wordlist, because the response is
# stable, just not meaningfully different across candidates — it's one
# generic page, not dozens of real applications.
#
# Any (ip, port, fingerprint) combination hit by at least
# vhost_fingerprint_cluster_min DIFFERENT candidate hostnames is treated as
# that generic bucket and every line sharing it is dropped. Two or three
# real vhosts legitimately serving identical content (e.g. aliases of the
# same app) are expected to happen by chance; dozens of unrelated wordlist
# entries landing on the exact same bytes is not — observed in the wild as
# a ~30-candidate cluster that, on inspection, lacked public DNS records
# entirely.
#
# Args: $1=input file (tab-separated)
#       $2=1-based field number identifying the candidate (hostname)
#       $3=comma-separated 1-based field numbers that make up the
#          (ip, port, fingerprint) grouping key, e.g. "1,2,6"
# Prints surviving lines to stdout; input file is untouched.
vhost_dedupe_fingerprint_clusters(){
    local in_file="$1" host_field="$2" key_fields="$3"
    local min="${vhost_fingerprint_cluster_min:-3}"
    [[ -s "${in_file}" ]] || return 0
    awk -F'\t' -v hf="${host_field}" -v kf="${key_fields}" -v min="${min}" '
    BEGIN { nk = split(kf, kfa, ",") }
    {
        key = ""
        for (i = 1; i <= nk; i++) key = key SUBSEP $(kfa[i])
        hostkey = key SUBSEP $hf
        if (!(hostkey in seen_host)) {
            seen_host[hostkey] = 1
            count[key]++
        }
        lines[NR] = $0
        linekey[NR] = key
        total = NR
    }
    END {
        for (i = 1; i <= total; i++) {
            if (count[linekey[i]] < min) print lines[i]
        }
    }
    ' "${in_file}"
}

# get_user_agent — picks one random User-Agent string from the shared
# wordlist, used to rotate UAs across requests (curl/httpx/dig-adjacent
# HTTP calls) in sources/*.sh, scans/*.sh and several functions/*.sh.
# Moved here from functions/webapp_discovery.sh: despite living there, it
# was never specific to web application discovery — it's a generic HTTP
# helper reused by ~50 files across the whole codebase.
get_user_agent(){
    local user_agent_file="${collector_user_agents}"
    # Strip blank lines and # comments before sampling so the wordlist
    # can carry section headers like "# === Desktop ===" without ever
    # producing them as a chosen UA.
    grep -Ev '^[[:space:]]*(#|$)' "${user_agent_file}" | shuf -n 1
}

# log_source_error — record that a sources/*.sh API call actually failed
# (bad/expired key, rate-limit, quota, malformed response), as opposed to
# the call succeeding with zero results — zero hits is a legitimate
# outcome for plenty of sources (a small target with no Shodan/HackerOne
# footprint) and flagging it as a failure would just be noise the
# operator learns to ignore.
#
# Usage: log_source_error <source_name> <reason>
# Example: log_source_error censys "HTTP 401 — token invalid or expired"
#
# Writes to log_execution_file only, never stdout: a paired
# `echo -ne "Executing X... "` / `echo "Fail!"` used to rely on both
# writes landing on the same terminal line, which `docker logs`/
# `docker logs -f` only flushes on a trailing newline — the status line
# stayed invisible for the whole call, then both appeared at once (fixed
# in 18dd91f). Keeping this signal in the log file sidesteps that
# entirely: the log isn't something an operator tails for live progress,
# so there's no flush-timing constraint to get wrong here.
log_source_error(){
    local source_name="$1"
    local reason="$2"
    [[ -z "${source_name}" || -z "${reason}" ]] && return 0
    echo "[source-error] ${source_name}: ${reason}" >> "${log_execution_file}"
}

# Safe wrapper for dig with timeout
dig_safe(){
    # Usage: dig_safe <record_type> <hostname>
    # Example: dig_safe A example.com
    # Example: dig_safe CNAME www.example.com
    # Example: dig_safe PTR 1.2.3.4   (reverse lookup — becomes `dig -x`)
    local record_type="${1:-A}"
    local hostname="$2"

    [[ -z "${hostname}" ]] && return 1

    local -a dig_type_args=("${record_type}" "${hostname}")
    [[ "${record_type}" == "PTR" || "${record_type}" == "ptr" ]] && dig_type_args=(-x "${hostname}")

    # +time=2: 2-second timeout
    # +tries=1: single attempt (no retry)
    # +short: clean output format
    #
    # dig prints its OWN connectivity errors ("communications error to
    # X#53: timed out", "no servers could be reached") to STDOUT, not
    # stderr — confirmed: `2>/dev/null` alone does not suppress them, so
    # every caller piping dig_safe's output straight into a result file
    # was at risk of writing a literal error string as if it were a
    # resolved value (reproduced against a flaky resolver: a timed-out
    # reverse lookup landed in ptr_sweep_output.tmp as if it were a real
    # PTR record). Every such line starts with `;;` (dig's own
    # diagnostic-line prefix) and a real answer never does, so filtering
    # it out here — once, centrally — protects every caller instead of
    # requiring each one to remember to do it.
    dig +short +time=2 +tries=1 "${dig_type_args[@]}" 2>/dev/null | grep -vE '^;;'
}

# dig_timeout — same two fixes as dig_safe (2s/1-try timeout instead of
# dig's own multi-retry default; strip dig's own "communications error"/
# "no servers could be reached" diagnostic lines, which it prints to
# STDOUT, not stderr, so plain `2>/dev/null` never catches them), but as
# a plain passthrough — every argument goes straight to dig untouched.
# dig_safe can't cover queries that need a specific nameserver (@ip),
# extra flags (+dnssec), a non-+short query type (AXFR/IXFR), or more
# than one record/hostname pair; dig_timeout takes whatever args the
# caller already had instead of reshaping them. Usage: dig_timeout
# <args...> — e.g. dig_timeout +dnssec NSEC "${name}" "@${ns_ip}" or
# dig_timeout AXFR "${domain}" "@${ns_ip}".
dig_timeout(){
    dig +time=2 +tries=1 "$@" 2>/dev/null | grep -vE '^;;'
}

# dns_resolve_tsv — bulk-resolve a one-per-line host list into TSV rows
# `fqdn<TAB>rrtype<TAB>value` (lowercased names, trailing dot stripped,
# sorted, deduped). Shared by the two DNS monitoring modules
# (functions/dns_history.sh, functions/fdns_snapshot.sh) so the
# "name -> records" pass exists once. Same shape as organizing_subdomains'
# own resolver loop: dig_safe per record type, 16 hosts in flight.
# Usage: dns_resolve_tsv <hosts_file> <out_tsv> [rrtypes]
dns_resolve_tsv(){
    local hosts_file="$1"
    local out_tsv="$2"
    local rrtype="${3:-A AAAA CNAME}"
    local resdir out idx=0 h rt v
    : > "${out_tsv}"
    [[ -s "${hosts_file}" ]] || return 0
    resdir="$(mktemp -d "${tmp_dir:-/tmp}/resolve_tsv.XXXXXX")" || return 1
    while IFS= read -r h; do
        [[ -z "${h}" ]] && continue
        (
            out="${resdir}/r_${idx}.tmp"
            for rt in ${rrtype}; do
                while IFS= read -r v; do
                    [[ -z "${v}" ]] && continue
                    v="${v//$'\t'/ }"
                    printf '%s\t%s\t%s\n' "${h}" "${rt}" "${v}" >> "${out}"
                done < <(dig_safe "${rt}" "${h}")
            done
        ) &
        idx=$((idx + 1))
        [ $((idx % 16)) -eq 0 ] && wait 2>/dev/null
    done < "${hosts_file}"
    wait 2>/dev/null
    cat "${resdir}"/r_*.tmp 2>/dev/null \
        | awk -F'\t' '{gsub(/\.$/,"",$1); gsub(/\.$/,"",$3); printf "%s\t%s\t%s\n", tolower($1), toupper($2), tolower($3)}' \
        | sort -u > "${out_tsv}"
    rm -rf "${resdir}"
}

# dns_apex_records_tsv — zone-level records (NS/MX/TXT/CAA/SOA) for the
# domain apex, same `fqdn<TAB>rrtype<TAB>value` shape as dns_resolve_tsv.
# Usage: dns_apex_records_tsv <zone> <out_tsv>
dns_apex_records_tsv(){
    local zone="$1"
    local out_tsv="$2"
    local rt v
    : > "${out_tsv}"
    for rt in NS MX TXT CAA SOA; do
        while IFS= read -r v; do
            [[ -z "${v}" ]] && continue
            v="${v//$'\t'/ }"
            printf '%s\t%s\t%s\n' "${zone}" "${rt}" "${v}" >> "${out_tsv}"
        done < <(dig_safe "${rt}" "${zone}")
    done
    sort -u -o "${out_tsv}" "${out_tsv}"
}
