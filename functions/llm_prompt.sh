#!/bin/bash
#############################################################
#                                                           #
# LLM prompt bundle builder.                                #
#                                                           #
# Concatenates every artifact produced by a recon run into  #
# ${report_dir}/llm-prompt.txt so the operator can paste    #
# (or upload) a single self-contained file to an LLM for    #
# triage/analysis.                                          #
#                                                           #
# Exposes:                                                  #
#   * llm_emit_artifact   (per-file section writer)         #
#   * build_llm_prompt    (top-level orchestrator)          #
#                                                           #
#############################################################

# _llm_infra_summary — item 2.2. infra_as.txt/infra_blocks.txt (from
# functions/infra.sh) already exist on disk by the time build_llm_prompt()
# runs, but only as raw artifacts an LLM has to re-derive structure from
# itself. This formats the same data into a 2-3 line plain-English summary
# instead — zero new scan, just reading+formatting files that already
# exist.
#
# infra_as.txt's real format (whois.cymru.com -v output, piped through
# `tail -n +2` so only the header line below survives as line 1):
#   AS      | IP               | BGP Prefix          | CC | Registry | Allocated  | AS Name
#   15169   | 8.8.8.8          | 8.8.8.0/24          | US | arin     | 1992-12-01 | GOOGLE, US
# Pipe-separated, not a 2nd whitespace field like TODO.md's original sketch
# assumed — field 7 (AS Name) is what's actually useful for a "hosted on"
# summary, not field 2. `-F'|'` + trimming whitespace per field.
#
# infra_blocks.txt is one CIDR-looking whois line per block (e.g.
# "inetnum:        203.0.113.0/24" or a bare "203.0.113.0/24" depending on
# which registry's whois format matched) — already one entry per line as
# TODO.md assumed, no field extraction needed.
_llm_infra_summary(){
    [[ -s "${report_dir}/infra_as.txt" ]] || return 0
    local as_names
    as_names="$(awk -F'|' 'NR>1 && NF>=7 {gsub(/^[ \t]+|[ \t]+$/, "", $7); if ($7 != "") print $7}' "${report_dir}/infra_as.txt" | sort -u | paste -sd, -)"
    [[ -n "${as_names}" ]] && echo "Hosted on: ${as_names}"
    if [[ -s "${report_dir}/infra_blocks.txt" ]]; then
        echo "Netblocks: $(grep -oE '[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}' "${report_dir}/infra_blocks.txt" | sort -u | paste -sd, -)"
    fi
}

# Internal helper: emits a delimited + optionally truncated section for
# one artifact file into an already-open output file descriptor.
# Args: $1=out_file $2=report_dir $3=relative_path $4=max_lines
llm_emit_artifact(){
    local out_file="$1" base="$2" rel="$3"
    local f="${base}/${rel}"
    [[ ! -s "${f}" ]] && return 0
    echo "===== BEGIN ${rel} =====" >> "${out_file}"
    cat "${f}" >> "${out_file}"
    echo "===== END ${rel} =====" >> "${out_file}"
    echo >> "${out_file}"
}

# Generates a single LLM prompt bundle from the current run containing all
# artifacts produced by collector. Written to ${report_dir}/llm-prompt.txt.
# Header is read from ${collector_path}/support/runtime/prompts/llm-header.txt with
# __TARGET__, __TS__ and __REPORT_DIR__ replaced at generation time.
build_llm_prompt(){
    local target="${domain:-${url_domain:-unknown}}"
    local ts="$(date +"%Y-%m-%d %H:%M:%S %z")"
    local rel f lines size
    local header_file="${collector_llm_header}"
    local out="${report_dir}/llm-prompt.txt"

    [[ ! -d "${report_dir}" ]] && return 0
    [[ ! -s "${header_file}" ]] && { echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} build_llm_prompt: header template missing → ${header_file}"; return 1; }

    local -a artifacts=(
        "domains_found.txt"
        "domains_diff.txt"
        "domains_alive.txt"
        "domains_without_resolution.txt"
        "domains_excluded.txt"
        "domains_takeover.txt"
        "domains_aliases.txt"
        "domains_thirdpart.txt"
        "domains_infrastructure.txt"
        "domains_internal_ipv4.txt"
        "domains_external_ipv4.txt"
        "domains_external_ipv6.txt"
        "zone_transfer.txt"
        "infra_as.txt"
        "infra_ipv4.txt"
        "infra_ipv4_diff.txt"
        "infra_ipv6.txt"
        "infra_blocks.txt"
        "webapp_consolidated.txt"
        "webapp_consolidated_diff.txt"
        "etc_hosts_file.txt"
        "vhost_subdomains_strong.txt"
        "vhost_subdomains_weak.txt"
        "vhost_subdomains_diff.txt"
        "vhost_probe_hits.txt"
        "email_recon.txt"
        "email_recon_diff.txt"
        "robots_urls.txt"
        "sitemap_urls.txt"
        "webapp_js_secrets.txt"
        "webapp_js_secrets_imported.txt"
        "webapp_pii.txt"
        "webapp_js_params.txt"
        "webapp_params.txt"
        "webapp_reflection_candidates.txt"
        "webapp_xss_confirmed.txt"
        "webapp_sqli_confirmed.txt"
        "webapp_403_bypass.txt"
        "webapp_internal_packages.txt"
        "dependency_confusion_candidates.txt"
        "webapp_jwt_findings.txt"
        "webapp_keyhack_results.txt"
        "webapp_risky_content.txt"
        "webapp_saas_misconfig.txt"
        "webapp_graphql_introspection.txt"
        "github_secrets_findings.txt"
        "github_derived_wordlist.txt"
        "s3_buckets_found.txt"
        "dns_history_changes.txt"
        "fdns_snapshot_diff.txt"
        "domains_correlation_found.txt"
        "domains_correlation_review.txt"
        "domains_correlation_evidence.tsv"
        "domains_correlation_summary.txt"
        # The 5 entries below are produced by scanners this session's
        # concurrent agents are implementing in parallel with item 0.4
        # (items 1.9/1.11/1.12/1.13, 1.10, 2.7, 2.8) — added speculatively
        # from docs/TODO.md's own spec since the producing code hadn't
        # landed on `testing` yet when this array was last synced. Each
        # one is a no-op via llm_emit_artifact's existing `[[ ! -s ]]`
        # guard until its scanner actually lands and writes the file, so
        # listing them early is safe either way.
        "webapp_security_headers.txt"
        "webapp_cors_findings.txt"
        "webapp_open_redirect_confirmed.txt"
        "webapp_dangerous_methods.txt"
        "webapp_waf_detected.txt"
        "infra_cloud_providers.txt"
        "nuclei_cve_enrichment.txt"
        "scan/nmap/nmap_scan.txt"
        "scan/nuclei/nuclei_scan.result"
        "scan/nuclei/nuclei_scan_diff.txt"
        "scan/nuclei/nuclei_web_fuzzing.result"
        "scan/shodan/shodan_scan.txt"
    )

    : > "${out}"
    sed \
        -e "s|__TARGET__|${target}|g" \
        -e "s|__TS__|${ts}|g" \
        -e "s|__REPORT_DIR__|${report_dir}|g" \
        "${header_file}" >> "${out}"
    echo >> "${out}"
    local infra_summary
    infra_summary="$(_llm_infra_summary)"
    if [[ -n "${infra_summary}" ]]; then
        {
            echo "===== INFRA SUMMARY ====="
            echo "${infra_summary}"
            echo "===== END INFRA SUMMARY ====="
            echo
        } >> "${out}"
    fi
    {
        echo "===== INDEX ====="
        for rel in "${artifacts[@]}"; do
            f="${report_dir}/${rel}"
            if [[ -s "${f}" ]]; then
                lines=$(wc -l < "${f}" 2>/dev/null | tr -d ' ')
                size=$(wc -c < "${f}" 2>/dev/null | tr -d ' ')
                printf '  [present] %-44s lines=%s size=%s\n' "${rel}" "${lines}" "${size}"
            else
                printf '  [empty]   %s\n' "${rel}"
            fi
        done
        echo "===== END INDEX ====="
        echo
    } >> "${out}"
    for rel in "${artifacts[@]}"; do
        llm_emit_artifact "${out}" "${report_dir}" "${rel}"
    done
    {
        echo "===== END OF BUNDLE ====="
        echo "# Total artifacts included : $(grep -c '^===== BEGIN ' "${out}")"
        echo "# Bundle size              : $(wc -c < "${out}" | tr -d ' ') bytes"
    } >> "${out}"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} LLM prompt written → ${out}"
}
