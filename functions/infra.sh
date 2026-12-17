#!/bin/bash
#############################################################
# Getting information about infrastructure (IPs, ASN, CIDR) #
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * infra_data                                            #
#                                                           #
# nmap_scan / shodan_scan moved to scans/{nmap,shodan}.sh.  #
#############################################################

infra_data(){
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Getting information about infrastructure... "
    if [ -s "${report_dir}/domains_external_ipv4.txt" ]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Getting AS information... "
        # To avoid the warning message: "Warning: RIPE flags used with a traditional server."
        # The -- option is needed.
        echo "AS      | IP               | BGP Prefix          | CC | Registry | Allocated  | AS Name" >> "${report_dir}/infra_as.txt"
        local IP ownerid whois_domain_out ownerid_field ownerid_candidate ib_whois
        # Bulk mode (TODO.md: "infra_data() consulta whois IP por IP").
        # The old loop here opened one whois process/TCP round-trip per
        # IP. whois.cymru.com's single "-v IP1 IP2 ..." query does NOT
        # batch — verified live: extra IPs after the first just get
        # echoed back into the reply's own "Info" field instead of being
        # queried. collector_whois_bulk_asn (support/runtime/scripts/
        # whois_bulk_asn.py) speaks the server's real raw-socket bulk
        # protocol instead — see that script's own docstring for why —
        # and prints the same 7-field pipe-delimited shape (AS|IP|BGP
        # Prefix|CC|Registry|Allocated|AS Name) the old per-IP loop did,
        # so every downstream reader (infra_cloud_provider_label below,
        # functions/llm_prompt.sh's _llm_infra_summary) needs no change.
        echo -e "\n" >> "${log_execution_file}"
        echo "awk '{print \$2}' domains_external_ipv4.txt | sort -u | python3 \"${collector_whois_bulk_asn}\" >> infra_as.txt" >> "${log_execution_file}"
        if ! awk '{print $2}' "${report_dir}/domains_external_ipv4.txt" | sort -u \
            | python3 "${collector_whois_bulk_asn}" >> "${report_dir}/infra_as.txt" 2>>"${log_execution_file}"; then
            log_source_error "infra_data" "bulk whois.cymru.com query failed"
        fi
        # echo "Done!"

        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Getting target IPv4... "
        if [ -s "${report_dir}/domains_external_ipv4.txt" ] ; then
            awk '{print $2}' "${report_dir}/domains_external_ipv4.txt" | sort -u >> "${tmp_dir}/infra_ipv4.tmp"
            if [[ -s "${tmp_dir}/infra_ipv4.tmp" ]]; then
                sort -u -o "${report_dir}/infra_ipv4.txt" "${tmp_dir}/infra_ipv4.tmp"
            	# echo "Done!"
            fi
        else
            :
            # echo "Fail!"
        fi

        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Getting target IPv6... "
        if [ -s "${report_dir}/domains_external_ipv6.txt" ] ; then
            awk '{print $2}' "${report_dir}/domains_external_ipv6.txt" | sort -u >> "${tmp_dir}/infra_ipv6.tmp"
            if [[ -s "${tmp_dir}/infra_ipv6.tmp" ]]; then
                sort -u -o "${report_dir}/infra_ipv6.txt" "${tmp_dir}/infra_ipv6.tmp"
            	# echo "Done!"
            fi
        else
            :
            # echo "Fail!"
        fi

        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Getting target blocks... "
        if [ -s "${report_dir}/infra_as.txt" ]; then
            # Generalised owner fingerprint (report C-10): the previous code only
            # checked `ownerid:` which is specific to whois.registro.br (.br ccTLD).
            # For .com / .net / .org / .io / ... that field is absent and the
            # whole AS-block sweep silently did nothing. Try several common
            # registry-owner fields in order of specificity, and pick the first
            # non-empty value.
            ownerid=""
            whois_domain_out="$(whois "${domain}" 2>/dev/null)"
            for ownerid_field in "ownerid" "OrgName" "org-name" "Registrant Organization" "Organization" "netname"; do
                ownerid_candidate="$(echo "${whois_domain_out}" \
                    | grep -Ei "^[[:space:]]*${ownerid_field}[[:space:]]*:" \
                    | head -1 | sed -E 's/^[^:]+:[[:space:]]*//' \
                    | sed -E 's/[[:space:]]+$//')"
                # Require ≥ 5 chars to avoid trash tokens like 'Inc', 'NA', '-'.
                if [[ -n "${ownerid_candidate}" && "${#ownerid_candidate}" -ge 5 ]]; then
                    ownerid="${ownerid_candidate}"
                    break
                fi
            done

            local -a ip_batch=()
            while IFS= read -r IP; do
                if [[ -n "${ownerid}" ]]; then
                    ip_batch+=("${IP}")
                    if [[ ${#ip_batch[@]} -ge 5 ]]; then
                        for batch_ip in "${ip_batch[@]}"; do
                            ib_whois="$(whois "${batch_ip}" 2>/dev/null)"
                            if echo "${ib_whois}" | grep -qiF "${ownerid}"; then
                                echo "${ib_whois}" | grep -E "^[[:space:]]*(${batch_ip%%.*}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}/[0-9]{1,2})" >> "${tmp_dir}/infra_blocks.tmp"
                            fi
                        done &
                        ip_batch=()
                    fi
                fi
            done < <(grep -Ev "Google|Microsoft|Azure|AWS|Amazon|Cloudflare" "${report_dir}/infra_as.txt" | tail -n+2 | awk '{print $3}')
            if [[ ${#ip_batch[@]} -gt 0 ]]; then
                for batch_ip in "${ip_batch[@]}"; do
                    ib_whois="$(whois "${batch_ip}" 2>/dev/null)"
                    if echo "${ib_whois}" | grep -qiF "${ownerid}"; then
                        echo "${ib_whois}" | grep -E "^[[:space:]]*(${batch_ip%%.*}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}/[0-9]{1,2})" >> "${tmp_dir}/infra_blocks.tmp"
                    fi
                done &
            fi
            wait 2>/dev/null
        fi

        [[ -s "${tmp_dir}/infra_blocks.tmp" ]] && \
            sort -u -o "${report_dir}/infra_blocks.txt" "${tmp_dir}/infra_blocks.tmp"
        # echo "Done!"
    else
        # echo "Fail!"
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} File ${yellow}${report_dir}/domains_external_ipv4.txt${reset} ${red}does not exist${reset} or ${red}is empty!${reset}"
        echo -e "File ${report_dir}/domains_external_ipv4.txt does not exist or is empty!" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        message "${domain}" failed
    fi
}

# infra_cloud_provider_label — item 2.7. infra_as.txt (populated above by
# infra_data(), whois.cymru.com -v output, pipe-separated with AS Name as
# field 7 — same real format functions/llm_prompt.sh's _llm_infra_summary()
# already parses for item 2.2) carries raw ASN data per IP, never
# classified into a provider label. infra_data()'s own netblock sweep a
# few lines above already greps a short provider list (Google, Microsoft,
# Azure, AWS, Amazon, Cloudflare) OUT of the AS Name field to skip
# cloud-provider IPs before the whois-block sweep — same real substrings,
# reused here (plus a few more) as a label map instead of an exclusion
# filter. Zero network call: this only reads+labels a file infra_data()
# already wrote to disk, so there's nothing for log_source_error() to
# report on a real failure — the only failure mode is a missing/empty
# input, handled by a silent early return like _llm_infra_summary() does
# for the same file.
infra_cloud_provider_label(){
    local as_file="${report_dir}/infra_as.txt"
    [[ -s "${as_file}" ]] || return 0
    [[ -s "${collector_asn_provider_map}" ]] || return 0
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Labeling cloud providers from ASN... "
    : > "${report_dir}/infra_cloud_providers.txt"
    local fragment provider
    while IFS='|' read -r fragment provider; do
        [[ -z "${fragment}" || "${fragment}" =~ ^[[:space:]]*# ]] && continue
        # NR>1 skips the one-time header line infra_data() writes before
        # the whois loop; NF>=7 guards a malformed/short whois reply from
        # producing a bogus match. Both the AS Name (field 7) and IP
        # (field 2) are whitespace-padded in the real whois.cymru.com -v
        # output, trimmed here the same way _llm_infra_summary() already
        # does for field 7.
        awk -F'|' -v frag="${fragment}" -v prov="${provider}" '
            NR>1 && NF>=7 {
                name=$7; gsub(/^[ \t]+|[ \t]+$/, "", name)
                ip=$2;   gsub(/^[ \t]+|[ \t]+$/, "", ip)
                if (name != "" && index(toupper(name), toupper(frag)) > 0) {
                    print ip "\t" name "\t" prov
                }
            }
        ' "${as_file}" >> "${report_dir}/infra_cloud_providers.txt"
    done < "${collector_asn_provider_map}"
    [[ -s "${report_dir}/infra_cloud_providers.txt" ]] && \
        sort -u -o "${report_dir}/infra_cloud_providers.txt" "${report_dir}/infra_cloud_providers.txt"
    # echo "Done!"
}

# nmap_scan and shodan_scan were moved to scans/nmap.sh and scans/shodan.sh
# so the IP-surface scanners live next to nuclei_scan (web vuln scan) in
# one dedicated directory. The collector main sources scans/*.sh after
# functions/*.sh so the call sites in domains_recon.sh keep working.
