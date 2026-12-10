#!/bin/bash
#############################################################
# Web application vulnerability scan with nuclei            #
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * nuclei_scan                                           #
#   * nuclei_scan_by_stack                                  #
#   * nuclei_cve_enrich                                     #
#                                                           #
#############################################################

nuclei_scan(){
    local target="$1"
    local urls_file="$2"
    local url
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing nuclei scan... "
    if [ "$#" != 2 ] || [ ! -s "${urls_file}" ]; then
        # echo "Fail!"
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Please, especify just 1 file to get URL from."
        echo -e "Please, especify just 1 file to get URL from." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        message "${target}" failed
        exit 1
    else
        if [ -s "${urls_file}" ]; then
            if [ -d "${report_dir}" ] && [ -d "${nuclei_dir}" ]; then
                nuclei -no-color -silent -update > /dev/null 2>> "${log_execution_file}"
                local nuclei_update_exit="$?"
                nuclei -no-color -silent -update-templates > /dev/null 2>> "${log_execution_file}"
                local nuclei_update_templates_exit="$?"
                # A failed update means the scan below still runs, but
                # against whatever templates were already on disk (stale,
                # or missing entirely on a fresh container with no network
                # at update time) — that's a real, silent gap today: both
                # commands threw stderr away entirely, so there was no way
                # to tell "ran the latest templates" from "network/update
                # failed and ran with whatever was already there".
                if [[ "${nuclei_update_exit}" -ne 0 || "${nuclei_update_templates_exit}" -ne 0 ]]; then
                    log_source_error "nuclei" "template update failed (-update exit ${nuclei_update_exit}, -update-templates exit ${nuclei_update_templates_exit}), scan proceeded with existing templates — see log for details"
                fi
                local -a nucleinpids=()
                while IFS= read -r url; do
                    unset user_agent
                    user_agent="$(get_user_agent)"
                    if [ -n "${use_proxy}" ] && [ "${use_proxy}" == "yes" ]; then
                        echo "echo ${url} | nuclei ${nuclei_options[*]} -H \"User-Agent: ${user_agent}\" -proxy \"http://${proxy_ip}\"" >> "${log_execution_file}"
                        echo "${url}" | nuclei "${nuclei_options[@]}" -H "User-Agent: ${user_agent}" -proxy "http://${proxy_ip}" >> "${nuclei_scan_file}" 2>> "${log_execution_file}" &
                    else
                        echo "echo ${url} | nuclei ${nuclei_options[*]} -H \"User-Agent: ${user_agent}\"" >> "${log_execution_file}"
                        echo "${url}" | nuclei "${nuclei_options[@]}" -H "User-Agent: ${user_agent}" >> "${nuclei_scan_file}" 2>> "${log_execution_file}" &
                    fi
                    nucleinpids+=($!)
                    # Reap finished PIDs and throttle
                    local alive_count=0 newnpids=()
                    for npid in "${nucleinpids[@]}"; do
                        if kill -0 "${npid}" 2>/dev/null; then
                            ((alive_count += 1))
                            newnpids+=("${npid}")
                        fi
                    done
                    nucleinpids=("${newnpids[@]}")
                    while [[ "${alive_count}" -ge "${webapp_enum_total_processes}" ]]; do
                        sleep 1
                        alive_count=0; newnpids=()
                        for npid in "${nucleinpids[@]}"; do
                            if kill -0 "${npid}" 2>/dev/null; then
                                ((alive_count += 1))
                                newnpids+=("${npid}")
                            fi
                        done
                        nucleinpids=("${newnpids[@]}")
                    done
                done < "${urls_file}"
                # Drain all remaining nuclei jobs
                for npid in "${nucleinpids[@]}"; do
                    wait "${npid}" 2>/dev/null
                done
                # echo "Done!"
                # Notifying the finds
                echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Sending nuclei scan notification... "
                grep -Ehr "\[critical\]" "${nuclei_scan_file}" | notify "${notify_options[@]}" -id "${notify_critical_channel}" > /dev/null 2>&1
                grep -Ehr "\[high\]" "${nuclei_scan_file}" | notify "${notify_options[@]}" -id "${notify_high_channel}" > /dev/null 2>&1
                # echo "Done!"
            else
		# echo "Fail!"
                echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Make sure the directories structure was created. Stopping the script!"
                echo -e "Make sure the directories structure was created. Stopping the script!" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
                message "${target}" failed
                exit 1
            fi
        else
	    # echo "Fail!"
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Make sure the ${urls_file} exist and isn't empty."
            echo -e "Make sure the ${urls_file} exist and isn't empty." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
            message "${target}" failed
            exit 1
        fi
    fi
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Web application vunerability scan is done!"
}

# nuclei_scan_by_stack — item 2.3. webapp_tech() (functions/webapp_enum.sh)
# already detects each URL's stack via httpx -tech-detect, but that result
# never selects nuclei templates automatically. This reads webapp_tech()'s
# REAL output shape: one <host>.tech file per URL under ${webapp_tech_dir}
# (curl -I headers + httpx -title -tech-detect output appended), not a
# single consolidated webapp_tech.txt.
#
# TODO.md's original sketch for this item did `grep -l "${fingerprint}"
# "${tech_file}"` against what it assumed was ONE file — with a single
# file, `-l` just echoes that same filename back on a match, so the
# "matched_hosts" variable it built was never usable as a target list.
# Fixed here by recomputing each URL's .tech filename with the exact same
# sed transform webapp_tech() uses to produce the "tech by headers" file
# name (http(s):// → http_/https_, ':' → '_', trailing '/' dropped, '/' →
# '_'), then grepping that specific file's CONTENT for the fingerprint —
# content match decides whether this host's URL feeds the tagged nuclei
# pass, not a cross-file filename collision.
nuclei_scan_by_stack(){
    local target="$1"
    local urls_file="$2"
    local tech_map="${collector_tech_nuclei_map}"
    local url name tech_file fingerprint tag
    local -a matched_urls

    [[ -s "${urls_file}" ]] || return 0
    [[ -s "${tech_map}" ]] || return 0
    [[ -d "${webapp_tech_dir}" ]] || return 0

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Re-running nuclei with stack-specific tags... "

    while IFS='|' read -r fingerprint tag; do
        [[ -z "${fingerprint}" || "${fingerprint}" =~ ^[[:space:]]*# || -z "${tag}" ]] && continue
        matched_urls=()
        while IFS= read -r url; do
            [[ -z "${url}" ]] && continue
            name="$(echo "${url}" | sed -e "s/http:\/\//http_/" -e "s/https:\/\//https_/" -e "s/:/_/" -e "s/\/$//" -e "s/\//_/g")"
            tech_file="${webapp_tech_dir}/${name}.tech"
            [[ -s "${tech_file}" ]] || continue
            grep -qi "${fingerprint}" "${tech_file}" && matched_urls+=("${url}")
        done < "${urls_file}"
        [[ "${#matched_urls[@]}" -eq 0 ]] && continue

        echo "printf '%s\\n' \"\${matched_urls[@]}\" | nuclei ${nuclei_options[*]} -tags ${tag}" >> "${log_execution_file}"
        printf '%s\n' "${matched_urls[@]}" | nuclei "${nuclei_options[@]}" -tags "${tag}" >> "${nuclei_scan_file}" 2>> "${log_execution_file}"
    done < "${tech_map}"

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Nuclei by-stack pass done."
}

# nuclei_cve_enrich — item 2.8. nuclei's own result lines already carry
# the template id as the first bracketed field (see app.py's _NUCLEI_RE),
# and a CVE-detection template's id is conventionally the CVE id itself
# (CVE-YYYY-NNNNN). Querying the NVD's public REST API for each unique id
# found gives the same CVSS/description enrichment God's Eye gets from
# its local-Ollama CVE-correlation step — no LLM/model dependency needed,
# it's a deterministic lookup against data that's already structured.
#
# nuclei_web_fuzzing_file (functions/check_structure.sh) is defined but
# nothing in this pipeline writes it yet — read it anyway (guarded by
# -s) the same defensive way app.py/collector-mcp.py/db_usage.sh already
# do for that same file, so this keeps working once something does.
nuclei_cve_enrich(){
    local -a result_files=("${nuclei_scan_file}" "${nuclei_web_fuzzing_file}")
    local -a existing_files=()
    local f cve_ids cve_id response cvss desc
    local -a nvd_auth=()
    local nvd_sleep_interval="6"   # 5 req/30s without a key = 1 every 6s

    for f in "${result_files[@]}"; do
        [[ -n "${f}" && -s "${f}" ]] && existing_files+=("${f}")
    done
    [[ "${#existing_files[@]}" -eq 0 ]] && return 0

    if [[ -n "${nvd_api_key}" ]]; then
        nvd_auth=(-H "apiKey: ${nvd_api_key}")
        nvd_sleep_interval="0.6"   # 50 req/30s with a key
    fi

    echo -ne "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Enriching CVE findings via NVD... "
    : > "${report_dir}/nuclei_cve_enrichment.txt"

    cve_ids="$(grep -ohE '^\[CVE-[0-9]{4}-[0-9]+\]' "${existing_files[@]}" 2>/dev/null \
        | tr -d '[]' | sort -u)"
    if [[ -z "${cve_ids}" ]]; then
        echo "Done! (no CVE-tagged findings)"
        return 0
    fi

    while IFS= read -r cve_id; do
        [[ -z "${cve_id}" ]] && continue
        echo "curl ${nvd_auth[*]} \"https://services.nvd.nist.gov/rest/json/cves/2.0?cveId=${cve_id}\"" >> "${log_execution_file}"
        response="$(curl "${curl_options[@]}" "${nvd_auth[@]}" \
            "https://services.nvd.nist.gov/rest/json/cves/2.0?cveId=${cve_id}" 2>>"${log_execution_file}")"
        cvss="$(echo "${response}" | jq -r '.vulnerabilities[0].cve.metrics.cvssMetricV31[0].cvssData.baseScore // .vulnerabilities[0].cve.metrics.cvssMetricV2[0].cvssData.baseScore // "n/a"' 2>/dev/null)"
        desc="$(echo "${response}" | jq -r '.vulnerabilities[0].cve.descriptions[0].value // "n/a"' 2>/dev/null | tr '\t\n' '  ')"
        if [[ -n "${cvss}" && "${cvss}" != "n/a" ]] || [[ -n "${desc}" && "${desc}" != "n/a" ]]; then
            echo -e "${cve_id}\t${cvss:-n/a}\t${desc:0:200}" >> "${report_dir}/nuclei_cve_enrichment.txt"
        else
            log_source_error "nuclei_cve_enrich" "no NVD data for ${cve_id}"
        fi
        sleep "${nvd_sleep_interval}"
    done <<< "${cve_ids}"

    echo "Done! → ${report_dir}/nuclei_cve_enrichment.txt"
}
