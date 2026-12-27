#!/bin/bash
#############################################################
# The main file to handle all results from sources          #
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * joining_subdomains                                    #
#   * organizing_subdomains                                 #
#   * cleanup_etc_hosts                                     #
#   * build_consolidated_urls                               #
#                                                           #
#############################################################

joining_subdomains(){
    local subdomain chaos_root f file files_amass files_gobuster_dns files_dnssearch files_dnsrecon excluded_domain
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Putting all domain search results in one file... "
    if [ -d "${tmp_dir}" ] && [ -d "${report_dir}" ]; then
        if [ -s "${tmp_dir}/alienvault_output.json" ]; then
            echo "Parsing alivenvault" >> "${log_execution_file}"
            jq -r '.passive_dns[]?.hostname' "${tmp_dir}/alienvault_output.json" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/anubis_output.json" ]; then
            echo "Parsing anubis" >> "${log_execution_file}"
            jq -r '.[]' "${tmp_dir}/anubis_output.json" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/amass_output.tmp" ]; then
            echo "Parsing amass search" >> "${log_execution_file}"
            # In v5 the output is already clean, we only filter by the correct domain
            grep -E "^.*\.${domain}" "${tmp_dir}/amass_output.tmp" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/builtwith_subdomain_output.json" ]; then
            echo "Parsing builtwith" >> "${log_execution_file}"
            jq -r '.Results[].Result.Paths[].SubDomain // empty' "${tmp_dir}/builtwith_subdomain_output.json" 2>> "${log_execution_file}" \
                | while IFS= read -r subdomain; do
                    [[ -z "${subdomain}" || "${subdomain}" == "${domain}" ]] && continue
                    echo "${subdomain}.${domain}"
                done | sort -u >> "${tmp_dir}/domains_found.tmp"
        fi

        if [ -s "${tmp_dir}/certspotter_output.json" ]; then
            echo "Parsing cert spotter" >> "${log_execution_file}"
            jq -r '.[].dns_names[]' "${tmp_dir}/certspotter_output.json" \
                | sed 's/\"//g' \
                | sed 's/\*\.//g' \
                | sort -u \
                | grep "${domain}" >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/commoncrawl_output.json" ]; then
            echo "Parsing common crawl" >> "${log_execution_file}"
            jq -r '.url?' "${tmp_dir}/commoncrawl_output.json" \
                | sed 's/\*\.//g' \
                | sed -e 's_https*://__' -e "s/\/.*//" -e 's/:.*//' -e "/@/d" -e 's/\.$//' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/crtsh_output.json" ]; then
            echo "Parsing crt sh" >> "${log_execution_file}"
            jq -r '.[].name_value' "${tmp_dir}/crtsh_output.json" \
                | sed 's/\*\.//g' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        # hdc (horizontal domain correlation) writes accepted correlated
        # root domains to ${tmp_dir}/hdc_output.tmp; unlike subdomain
        # sources these are sibling domains, not <host>.<domain>, so they
        # are appended verbatim after the recon's own sources.
        if [ -s "${tmp_dir}/hdc_output.tmp" ]; then
            echo "Parsing hdc correlated domains" >> "${log_execution_file}"
            sort -u "${tmp_dir}/hdc_output.tmp" >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi
        
        if [ -s "${tmp_dir}/dnsdumpster_output.json" ]; then
            echo "Parsing dns dumpster" >> "${log_execution_file}"
            jq -r '.a[].host' "${tmp_dir}/dnsdumpster_output.json" \
                | sed 's/^\*\.//' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/dnsrepo_output.html" ]; then
            echo "Parsing dnsrepo" >> "${log_execution_file}"
            grep -Ei "domain=.*\.${domain}" "${tmp_dir}/dnsrepo_output.html" \
                | sed 's/\.<.*//g ; s/.*<.*>//g' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/hackertarget_output.tmp" ]; then
            echo "Parsing hackertarget" >> "${log_execution_file}"
            grep -v "API count exceeded - Increase Quota with Membership" "${tmp_dir}/hackertarget_output.tmp" \
                | awk -F',' '{print $1}' \
                | sed 's/^\*\.//' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/katana_output.tmp" ]; then
            echo "Parsing katana" >> "${log_execution_file}"
            awk -F'/' '{print $3}' "${tmp_dir}/katana_output.tmp" \
                | grep -E "^.*\.${domain}" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/netlas_output.json" ]; then
            echo "Parsing  netlas" >> "${log_execution_file}"
            jq -r '.items[].data.domain' "${tmp_dir}/netlas_output.json" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/netcraft_output.tmp" ]; then
            echo "Parsing netcraft" >> "${log_execution_file}"
            grep -Ei "(\.${domain}$|^${domain}$)" "${tmp_dir}/netcraft_output.tmp" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/rapiddns_output.tmp" ]; then
            echo "Parsing rapiddns" >> "${log_execution_file}"
            grep -Ei "<td>.*${domain}</td>" "${tmp_dir}/rapiddns_output.tmp" \
                | sed 's/<td>// ; s/<\/td>//' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/robtex_output.json" ]; then
            echo "Parsing robtex" >> "${log_execution_file}"
            jq -r '.rrname' "${tmp_dir}/robtex_output.json" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/hackerone_output.json" ]; then
            echo "Parsing hackerone" >> "${log_execution_file}"
            jq -r '.data.team.structured_scopes.edges[].node.asset_identifier' \
                "${tmp_dir}/hackerone_output.json" 2>> "${log_execution_file}" \
                | grep -Ei "(\.${domain}$|^${domain}$)" \
                | sort -u >> "${tmp_dir}/domains_found.tmp"
        fi

        if [ -s "${tmp_dir}/securitytrails_output.json" ]; then
            echo "Parsing security trails" >> "${log_execution_file}"
            jq -r '.subdomains[] // empty' "${tmp_dir}/securitytrails_output.json" 2>> "${log_execution_file}" \
                | while IFS= read -r subdomain; do
                    [[ -z "${subdomain}" || "${subdomain}" == "${domain}" ]] && continue
                    echo "${subdomain}.${domain}"
                done | sort -u >> "${tmp_dir}/domains_found.tmp"
        fi

        if [ -s "${tmp_dir}/shodan_output.tmp" ]; then
            echo "Parsing shodan" >> "${log_execution_file}"
            sed -i -e 's/;/\n/g' -e '/^$/d' "${tmp_dir}/shodan_output.tmp"
            sort -u "${tmp_dir}/shodan_output.tmp" \
                | grep -E "^.*\.${domain}" >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/subdomaincenter_output.json" ]; then
            echo "Parsing subdomain center" >> "${log_execution_file}"
            jq -r '.[]' "${tmp_dir}/subdomaincenter_output.json" 2>> "${log_execution_file}" \
                | sort -u >> "${tmp_dir}/domains_found.tmp"
        fi

        if [ -s "${tmp_dir}/subfinder_output.tmp" ]; then
            echo "Parsing subfinder" >> "${log_execution_file}"
            grep -E "^.*\.${domain}" "${tmp_dir}/subfinder_output.tmp" \
                >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/sublist3r_output.tmp" ]; then
            echo "Parsing sublist3r" >> "${log_execution_file}"
            grep -E "^.*\.${domain}" "${tmp_dir}/sublist3r_output.tmp" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/synapsint_output.json" ]; then
            echo "Parsing synapsint" >> "${log_execution_file}"
            jq -r '.Subdomains[]?' "${tmp_dir}/synapsint_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/tlsx_output.json" ]; then
            echo "Parsing tlsx" >> "${log_execution_file}"
            jq -r '.subject_an[]' "${tmp_dir}/tlsx_output.json" \
                | grep -E "^.*\.${domain}" >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/urlfinder_output.tmp" ]; then
            echo "Parsing urlfinder" >> "${log_execution_file}"
            awk -F'/' '{print $3}' "${tmp_dir}/urlfinder_output.tmp" \
                | grep -E "^.*\.${domain}" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/urlscan_output.json" ]; then
            echo "Parsing urlscan" >> "${log_execution_file}"
            # Unlike every other source parsed here, urlscan's search API can
            # surface task.domain values with no relation to the query domain
            # at all (unrelated third-party pages indexed by urlscan.io that
            # merely referenced/linked/redirected to the target) — observed
            # in the wild as plain google.com entries polluting
            # domains_found.txt. Every sibling parser below filters by domain
            # suffix; this one didn't.
            jq -r '.results[].task.domain' "${tmp_dir}/urlscan_output.json" \
                | grep -Ei "(\.${domain}$|^${domain}$)" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/virustotal_output.json" ]; then
            echo "Parsing virus total" >> "${log_execution_file}"
            jq -r '.data[]?.id' "${tmp_dir}/virustotal_output.json" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/waybackurls_output.tmp" ]; then
            echo "Parsing waybackurls" >> "${log_execution_file}"
            awk -F'/' '{print $3}' "${tmp_dir}/waybackurls_output.tmp" \
                | awk -F'?' '{print $1}' \
                | sed 's/:[0-9]*$//g' \
                | grep -E "^.*\.${domain}" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/gau_output.tmp" ]; then
            echo "Parsing gau" >> "${log_execution_file}"
            awk -F'/' '{print $3}' "${tmp_dir}/gau_output.tmp" \
                | awk -F'?' '{print $1}' \
                | sed 's/:[0-9]*$//g' \
                | grep -E "^.*\.${domain}" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/webarchive_output.tmp" ]; then
            echo "Parsing webarchive" >> "${log_execution_file}"
            cat "${tmp_dir}/webarchive_output.tmp" \
                | sed -e 's_https*://__' -e "s/\/.*//" -e 's/:.*//' -e 's/^www\.//' \
                | sed "/@/d" \
                | sed -e 's/\.$//' \
                | sed 's/:[0-9]*$//g' \
                | grep -E "\.${domain}$" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/whoisxmlapi_output.json" ]; then
           echo "Parsing whoisxmlapi" >> "${log_execution_file}"
           jq -r '.domainsList[]' "${tmp_dir}/whoisxmlapi_output.json" \
                | sort -u \
                | grep -E "^.*\.${domain}" 2> /dev/null >> "${tmp_dir}/domains_found.tmp" \
                2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/bufferover_output.json" ]; then
            echo "Parsing bufferover" >> "${log_execution_file}"
            jq -r '(.FDNS_A // [])[], (.RDNS // [])[]' "${tmp_dir}/bufferover_output.json" 2>> "${log_execution_file}" \
                | awk -F',' '{for(i=1;i<=NF;i++) if ($i !~ /^[0-9.]+$/) print $i}' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/jldc_output.json" ]; then
            echo "Parsing jldc" >> "${log_execution_file}"
            jq -r '.[]' "${tmp_dir}/jldc_output.json" 2>> "${log_execution_file}" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/circl_output.tmp" ]; then
            echo "Parsing circl" >> "${log_execution_file}"
            grep -Eo '"rrname"[[:space:]]*:[[:space:]]*"[^"]+"' "${tmp_dir}/circl_output.tmp" \
                | awk -F'"' '{print $4}' \
                | sed 's/\.$//' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/threatminer_output.json" ]; then
            echo "Parsing threatminer" >> "${log_execution_file}"
            jq -r '.results[]?' "${tmp_dir}/threatminer_output.json" 2>> "${log_execution_file}" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/urlhaus_output.json" ]; then
            echo "Parsing urlhaus" >> "${log_execution_file}"
            jq -r '.urls[]?.url?' "${tmp_dir}/urlhaus_output.json" 2>> "${log_execution_file}" \
                | sed -e 's_https*://__' -e 's_/.*__' -e 's_:.*__' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/bing_output.tmp" ]; then
            echo "Parsing bing" >> "${log_execution_file}"
            # The third alternative used to exclude bing.com's own links via
            # a (?!...) negative lookahead — PCRE syntax, not supported by
            # POSIX ERE (grep -E). GNU grep doesn't error on it, it just warns
            # ("? at start of expression") and the whole pattern silently
            # matches nothing, so this source extracted zero domains on every
            # run. Dropped the lookahead — bing.com links get filtered out
            # anyway by the "\.${domain}$" suffix match below.
            grep -Eo 'hover-url="https?://[^"]+"|<cite[^>]*>[^<]+</cite>|href="https?://[^"]+"' "${tmp_dir}/bing_output.tmp" \
                | grep -Eo 'https?://[^/" >]+' \
                | sed -e 's_https*://__' -e 's_/.*__' -e 's_:.*__' -e 's/^www\.//' \
                | grep -E "\.${domain}$" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/grepapp_output.json" ]; then
            echo "Parsing grepapp" >> "${log_execution_file}"
            grep -Eo '[a-zA-Z0-9._-]+\.'"${domain}" "${tmp_dir}/grepapp_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/bevigil_output.json" ]; then
            echo "Parsing bevigil" >> "${log_execution_file}"
            jq -r '.subdomains[]?' "${tmp_dir}/bevigil_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/c99_output.json" ]; then
            echo "Parsing c99" >> "${log_execution_file}"
            jq -r '.subdomains[]? | if type == "string" then . else (.subdomain // .host // .hostname // empty) end' \
                "${tmp_dir}/c99_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/chaos_output.json" ]; then
            echo "Parsing chaos" >> "${log_execution_file}"
            chaos_root="$(jq -r '.domain // empty' "${tmp_dir}/chaos_output.json" 2>/dev/null)"
            [[ -z "${chaos_root}" ]] && chaos_root="${domain}"
            jq -r '.subdomains[]?' "${tmp_dir}/chaos_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sed "s/\$/.${chaos_root}/" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/fofa_output.json" ]; then
            echo "Parsing fofa" >> "${log_execution_file}"
            jq -r '.results[]? | if type == "array" then .[] else . end' "${tmp_dir}/fofa_output.json" \
                | grep -Eo '[a-zA-Z0-9._-]+\.'"${domain}" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/fofa_output.html" ]; then
            echo "Parsing fofa html" >> "${log_execution_file}"
            grep -Eo '[a-zA-Z0-9._-]+\.'"${domain}" "${tmp_dir}/fofa_output.html" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/fullhunt_output.json" ]; then
            echo "Parsing fullhunt" >> "${log_execution_file}"
            jq -r '.hosts[]? | if type == "string" then . else (.host // empty) end' \
                "${tmp_dir}/fullhunt_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/github_output.json" ]; then
            echo "Parsing github" >> "${log_execution_file}"
            grep -Eo '[a-zA-Z0-9._-]+\.'"${domain}" "${tmp_dir}/github_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/grayhatwarfare_output.json" ]; then
            echo "Parsing grayhatwarfare" >> "${log_execution_file}"
            jq -r '.buckets[]?.bucket // empty' "${tmp_dir}/grayhatwarfare_output.json" \
                | grep -Eo '[a-zA-Z0-9._-]+\.'"${domain}" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/greynoise_output.json" ]; then
            echo "Parsing greynoise" >> "${log_execution_file}"
            jq -r '.data[]?.metadata?.rdns // empty' "${tmp_dir}/greynoise_output.json" \
                | sed 's/\.$//' \
                | tr '[:upper:]' '[:lower:]' \
                | grep -E "\.${domain}$" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/hunterhow_output.json" ]; then
            echo "Parsing hunterhow" >> "${log_execution_file}"
            jq -r '.data?.assets[]?.domain // empty' "${tmp_dir}/hunterhow_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/intelx_output.json" ]; then
            echo "Parsing intelx" >> "${log_execution_file}"
            jq -r '.selectors[]?.selectorvalue // empty' "${tmp_dir}/intelx_output.json" \
                | grep -Eo '[a-zA-Z0-9._-]+\.'"${domain}" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/leakix_output.json" ]; then
            echo "Parsing leakix" >> "${log_execution_file}"
            jq -r 'if type == "array" then .[]? | if type == "string" then . else (.subdomain // .host // .hostname // empty) end else empty end' \
                "${tmp_dir}/leakix_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/merklemap_output.json" ]; then
            echo "Parsing merklemap" >> "${log_execution_file}"
            jq -r '.results[]? | if type == "string" then . else (.domain // .hostname // .name // .subdomain // empty) end' \
                "${tmp_dir}/merklemap_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/onyphe_output.json" ]; then
            echo "Parsing onyphe" >> "${log_execution_file}"
            jq -r '.results[]? | (.hostname // .domain // .forward // empty)' "${tmp_dir}/onyphe_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | grep -E "\.${domain}$" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/publicwww_output.tmp" ]; then
            echo "Parsing publicwww" >> "${log_execution_file}"
            grep -Eo '[a-zA-Z0-9._-]+\.'"${domain}" "${tmp_dir}/publicwww_output.tmp" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/pulsedive_output.json" ]; then
            echo "Parsing pulsedive" >> "${log_execution_file}"
            jq -r '(.indicators // .results // [])[]? | select(.type == "domain") | (.value // .indicator // empty)' \
                "${tmp_dir}/pulsedive_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/dns_mining_output.tmp" ]; then
            echo "Parsing dns_mining" >> "${log_execution_file}"
            grep -Ei "(\.${domain}$|^${domain}$)" "${tmp_dir}/dns_mining_output.tmp" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/caa_enum_output.tmp" ]; then
            echo "Parsing caa_enum" >> "${log_execution_file}"
            grep -Ei "(\.${domain}$|^${domain}$)" "${tmp_dir}/caa_enum_output.tmp" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/srv_enum_output.tmp" ]; then
            echo "Parsing srv_enum" >> "${log_execution_file}"
            grep -Ei "(\.${domain}$|^${domain}$)" "${tmp_dir}/srv_enum_output.tmp" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/nsec_walk_output.tmp" ]; then
            echo "Parsing nsec_walk" >> "${log_execution_file}"
            grep -Ei "(\.${domain}$|^${domain}$)" "${tmp_dir}/nsec_walk_output.tmp" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/ns_brute_output.tmp" ]; then
            echo "Parsing ns_brute" >> "${log_execution_file}"
            awk '/IN[[:space:]]+A[[:space:]]/{print $1}' "${tmp_dir}/ns_brute_output.tmp" \
                | sed 's/\.$//' | tr '[:upper:]' '[:lower:]' \
                | grep -Ei "(\.${domain}$|^${domain}$)" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/censys_output.json" ]; then
            echo "Parsing censys" >> "${log_execution_file}"
            jq -r '.result.hits[]?.parsed?.names[]?' "${tmp_dir}/censys_output.json" \
                | tr '[:upper:]' '[:lower:]' \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/robots_sitemap_output.tmp" ]; then
            echo "Parsing robots_sitemap" >> "${log_execution_file}"
            grep -Ei "(\.${domain}$|^${domain}$)" "${tmp_dir}/robots_sitemap_output.tmp" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/spider_output.tmp" ]; then
            echo "Parsing spider" >> "${log_execution_file}"
            grep -Ei "(\.${domain}$|^${domain}$)" "${tmp_dir}/spider_output.tmp" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ -s "${tmp_dir}/vhost_probe_output.tmp" ]; then
            echo "Parsing vhost_probe" >> "${log_execution_file}"
            grep -Ei "(\.${domain}$|^${domain}$)" "${tmp_dir}/vhost_probe_output.tmp" \
                | sort -u >> "${tmp_dir}/domains_found.tmp" 2>> "${log_execution_file}"
        fi

        if [ ${#dns_wordlists[@]} -gt 0 ]; then
            echo "Parsing amass brute" >> "${log_execution_file}"
            mapfile -t files_amass < <(find "${tmp_dir}" -maxdepth 1 -name "amass_brute_output*" -printf '%f\n' 2>/dev/null)
            for f in "${files_amass[@]}"; do
                file="${tmp_dir}"/"${f}"
                if [[ -s "${file}" ]]; then
                    # Adjusted to read the clean output from Amass v5
                    grep -E "^.*\.${domain}" "${file}" \
                        | sort -u >> "${tmp_dir}/domains_found.tmp" \
                        2>> "${log_execution_file}"
                fi
                unset file
            done

            echo "Parsing gobuster brute" >> "${log_execution_file}"
            mapfile -t files_gobuster_dns < <(find "${tmp_dir}" -maxdepth 1 -name "gobuster_dns_output*" -printf '%f\n' 2>/dev/null)
            for f in "${files_gobuster_dns[@]}"; do
                file="${tmp_dir}"/"${f}"
                if [[ -s "${file}" ]]; then
                    awk '{print $2}' "${file}" \
                        | tr '[:upper:]' '[:lower:]' \
                        | grep -E "^.*\.${domain}" \
                        | sort -u >> "${tmp_dir}/domains_found.tmp" \
                        2>> "${log_execution_file}"
                fi
                unset file
            done

            echo "Parsing dnssearch" >> "${log_execution_file}"
            mapfile -t files_dnssearch < <(find "${tmp_dir}" -maxdepth 1 -name "dnssearch_output_*" -printf '%f\n' 2>/dev/null)
            for f in "${files_dnssearch[@]}"; do
                file="${tmp_dir}"/"${f}"
                if [[ -s "${file}" ]]; then
                    awk '{print $1}' "${file}" \
                        | tr '[:upper:]' '[:lower:]' \
                        | grep -E "^.*\.${domain}" \
                        | sort -u >> "${tmp_dir}/domains_found.tmp" \
                        2>> "${log_execution_file}"
                fi
                unset file
            done

            echo "Parsing dnsrecon brute" >> "${log_execution_file}"
            mapfile -t files_dnsrecon < <(find "${tmp_dir}" -maxdepth 1 -name "dnsrecon_output_*.json" -printf '%f\n' 2>/dev/null)
            for f in "${files_dnsrecon[@]}"; do
                file="${tmp_dir}"/"${f}"
                if [[ -s "${file}" ]]; then
                    jq -r '.[] | select(.name != null) | .name' "${file}" 2>/dev/null \
                        | tr '[:upper:]' '[:lower:]' \
                        | grep -E "^.*\.${domain}" \
                        | sort -u >> "${tmp_dir}/domains_found.tmp" \
                        2>> "${log_execution_file}"
                fi
                unset file
            done
        fi

        if [ -s "${tmp_dir}/domains_found.tmp" ]; then
            # echo "Done!"
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Joining the subdomains and removing duplicates... "
            # Removing duplicated subdomains
            cp "${tmp_dir}/domains_found.tmp" "${tmp_dir}/domains_found.tmp.old"
            sed -E -i 's/^null$//g ; s/^\*//g ; s/^@//g ; s/^\.//g ; s/\.$//g ; s/^-//g ; s/^\://g' "${tmp_dir}/domains_found.tmp"
            sed -E -i 's/\.\./\./g ; s/^http(|s):\/\///g ; s/ //g ; s/^$//g ; /^[[:space:]]*$/d' "${tmp_dir}/domains_found.tmp"
            # Removing duplicated domains per subdomain
            # Example: www.domain.com.domain.com
            # The loop condition has to match the exact same end-anchored
            # shape the sed below acts on — grep -qF only checked for the
            # substring ANYWHERE in the file, unanchored. A real OSINT
            # source (Shodan's own "hostnames" field, built from TLS
            # cert SANs, not just live DNS) can return a hostname that
            # CONTAINS "domain.domain" without ending there, e.g.
            # "mail.example.com.example.com.br" (confirmed non-resolving,
            # real noise, not something collector itself constructed).
            # With the old unanchored grep, that line's mere presence
            # kept the condition true forever while the end-anchored sed
            # never touched it — an infinite loop, confirmed live (a
            # container stuck ~17h on exactly this line). Anchoring the
            # grep the same way the sed is anchored means it only loops
            # while a genuine end-anchored duplicate still exists, and
            # leaves lines like the Shodan one above untouched instead of
            # hanging on them.
            local domain_re="${domain//./\\.}"
            while grep -qE "${domain_re}\.${domain_re}\$" "${tmp_dir}/domains_found.tmp"; do
                sed -i "s/${domain_re}\.${domain_re}$/${domain_re}/" "${tmp_dir}/domains_found.tmp"
            done

            if tr '[:upper:]' '[:lower:]' < "${tmp_dir}/domains_found.tmp" \
                | grep -vE "@" \
                | sort -u > "${report_dir}/domains_found.txt" ; then
                sed -i '/owasp.*nonce/d ; /_/d ; /\*/d ; /^[[:blank:]]/d ; /</d ; />/d' "${report_dir}/domains_found.txt"
                # echo "Done!"
            fi

            if [ ${#excluded_domains[@]} -gt 0 ] && [ -s "${report_dir}/domains_found.txt" ]; then
                echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Excluding the subdomains from command line option... "
                for subdomain in "${excluded_domains[@]}"; do
                    local ed_escaped="${subdomain//./\\.}"
                    sed -i "/^${ed_escaped}$/d" "${report_dir}/domains_found.txt"
                done
                unset subdomain
                # Fixing blank lines after excluding domains
                sed -i '/^$/d' "${report_dir}/domains_found.txt"
                # echo "Done!"
            fi

            if [ -s "${excludedomain_list}" ] && [ -s "${report_dir}/domains_found.txt" ]; then
                echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Excluding the subdomains from file list option... "
                cp "${excludedomain_list}" "${report_dir}/domains_excluded.txt"
                while IFS= read -r excluded_domain; do
                    [[ -z "${excluded_domain}" || "${excluded_domain}" =~ ^[[:space:]]*# ]] && continue
                    local ed_escaped="${excluded_domain//./\\.}"
                    ed_escaped="${ed_escaped//\//\\/}"
                    sed -i "/^${ed_escaped}$/d" "${report_dir}/domains_found.txt"
                done < "${excludedomain_list}"
                # echo "Done!"
            fi
        else
            # No subdomain found by any OSINT source is NOT a failed run —
            # the domain itself (apex) is still a valid target. Fall back to
            # the root domain and let the rest of the pipeline continue.
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} No subdomains found for ${domain} — continuing with the root domain."
        fi

        # Also covers the case where domains_found.tmp had lines but all were
        # filtered out (invalid chars, exclusions, duplicates) leaving
        # domains_found.txt empty.
        if [ ! -s "${report_dir}/domains_found.txt" ]; then
            printf '%s\n' "${domain}" > "${report_dir}/domains_found.txt"
        fi

        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Looking for Zone Transfer... "
        if [ -s "${tmp_dir}/zone_transfer.tmp" ]; then
            cp "${tmp_dir}/zone_transfer.tmp" "${report_dir}/zone_transfer.txt"
            # echo "Done!"
        else
            # echo "Fail!"
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Does not possible perfom zone transfer!"
        fi

    else
        # echo "Fail!"
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Make sure the directories structure was created. Stopping the script."
        echo -e "Make sure the directories structure was created. Stopping the script." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        message "${domain}" failed
        exit 1
    fi
}

organizing_subdomains(){
    local subdomains_file="$1"
    local d file_resolution
    if [ -s "${subdomains_file}" ]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Getting the IPs and aliases of the domain and subdomains... "
        if [ -s "${massdns_resolvers_file}" ]; then
            "massdns" -q -r "${massdns_resolvers_file}" -t A -o S \
                -w "${tmp_dir}/resolution_massdns.tmp" "${subdomains_file}" > /dev/null 2>&1
        fi

        local resolve_dir="${tmp_dir}/resolve_$$"
        mkdir -p "${resolve_dir}"
        local ridx=0
        while IFS= read -r d; do
            [[ -z "${d}" ]] && continue
            (
                dig +nocmd +nocomments +noquestion +noqr +nostats +timeout=2 -t A "${d}" \
                    > "${resolve_dir}/dig_${ridx}.tmp" 2>/dev/null
                host -W 2 -t A "${d}" \
                    > "${resolve_dir}/host_${ridx}.tmp" 2>/dev/null
            ) &
            ((ridx += 1))
            [[ $((ridx % 16)) -eq 0 ]] && wait 2>/dev/null
        done < "${subdomains_file}"
        wait 2>/dev/null
        cat "${resolve_dir}"/dig_*.tmp > "${tmp_dir}/resolution_dig.tmp" 2>/dev/null
        cat "${resolve_dir}"/host_*.tmp > "${tmp_dir}/resolution_host.tmp" 2>/dev/null
        rm -rf "${resolve_dir}"
        # echo "Done!"

        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Organizing and handling domain files... "
        for file_resolution in "${tmp_dir}/resolution_massdns.tmp" "${tmp_dir}/resolution_dig.tmp" "${tmp_dir}/resolution_host.tmp"; do
            if [[ -s "${file_resolution}" ]];  then
                # Only subdomain owned by domain with IPv4
                grep -E "${IPv4_regex}$" "${file_resolution}" \
                    | awk '{ sub(/\.$/,"",$1); print $1 "\t" $NF }' \
                    | grep -F "${domain}" >> "${tmp_dir}/domains_external_ipv4.tmp"
                # Only subdomain owned by domain with IPv6
                grep -E "${IPv6_regex}$" "${file_resolution}" \
                    | awk '{ sub(/\.$/,"",$1); print $1 "\t" $NF }' \
                    | grep -F "${domain}" >> "${tmp_dir}/domains_external_ipv6.tmp"
                # Only alias
                grep -E "CNAME|is.an.alias" "${file_resolution}" \
                    | awk '{ sub(/\.$/,"",$1); print $1 "\t" $NF }' \
                    | awk -v dom="${domain}" '$1 == dom || substr($1, length($1)-length(dom)) == "." dom' \
                    | sed 's/\.$//' >> "${tmp_dir}/domains_aliases.tmp"
                # Only third party subdomain and domains
                grep -Fv "${domain}" "${file_resolution}" \
                    | awk '{print $1}' | sed 's/\.$//' \
                    | sort -u >> "${tmp_dir}/domains_thirdpart.tmp"
            fi
        done
        # echo "Done!"

        # Removing private IPs
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Separating internal and external IPs... "
        if  [ -s "${tmp_dir}/domains_external_ipv4.tmp" ]; then
            grep -E '(^\S+\s+\b10\.\b([01]?[0-9][0-9]?|2[0-4][0-9]|25[0-5])\..*|^\S+\s+(127\..*)\b|^\S+\s+172\.1[6789]\..*|^\S+\s+172\.2[0-9]\..*|^\S+\s+172\.3[01]\..*|^\S+\s+192\.168\..*)'$ "${tmp_dir}/domains_external_ipv4.tmp" >> "${tmp_dir}/domains_internal_ipv4.tmp"
            sed -i -E '/\b10\.\b([01]?[0-9][0-9]?|2[0-4][0-9]|25[0-5])\..*$/d ; /^\S+\s+(127\..*)\b$/d; /172\.1[6789]\..*$/d ; /172\.2[0-9]\..*$/d ; /172\.3[01]\..*$/d ; /192\.168\..*$/d' "${tmp_dir}/domains_external_ipv4.tmp"
            # echo "Done!"
        else
            # echo "Fail!"
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Error organizing and handling subdomain IP files!"
            echo "Error organizing and handling subdomain IP files!" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
            message "${domain}" failed
            exit 1
        fi

        # Getting sudomain aliases
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Separating subdomain aliases... "
        if sort -u -o "${report_dir}/domains_aliases.txt" "${tmp_dir}/domains_aliases.tmp"; then
            awk '{print $1}' "${report_dir}/domains_aliases.txt" | sort -u | grep -E "${domain}$" >> "${tmp_dir}/domains_alive.tmp"
            # echo "Done!"
        else
            # echo "Fail!"
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Error organizing and handling subdomain aliases file!"
            echo "Error organizing and handling subdomain aliases file!" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
            message "${domain}" failed
            exit 1
        fi

        # Getting alive subdomains
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Separating live subdomains... "
        if [ -s "${tmp_dir}/domains_external_ipv4.tmp" ] || \
            [ -s "${tmp_dir}/domains_external_ipv6.tmp" ] || \
            [ -s "${tmp_dir}/domains_aliases.tmp" ]; then
            awk '{print $1}' "${tmp_dir}/domains_external_ipv4.tmp" \
                "${tmp_dir}/domains_external_ipv6.tmp" \
                "${tmp_dir}/domains_aliases.tmp" | sort -u >> "${tmp_dir}/domains_alive.tmp"
            # echo "Done!"
        else
            # echo "Fail!"
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Error organizing and handling subdomain alive file!"
            echo "Error organizing and handling subdomain alive file!" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
            message "${domain}" failed
            exit 1
        fi

        # Getting unavailable domains
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Separating unresponsive subdomains... "
        if [ -s "${tmp_dir}/domains_alive.tmp" ]; then
            if cp "${subdomains_file}" "${tmp_dir}/domains_without_resolution.tmp"; then
                if [ -s "${tmp_dir}/domains_without_resolution.tmp" ]; then
                    sort -u "${tmp_dir}/domains_alive.tmp" > "${tmp_dir}/alive_sorted.tmp"
                    grep -vFxf "${tmp_dir}/alive_sorted.tmp" "${tmp_dir}/domains_without_resolution.tmp" \
                        > "${tmp_dir}/domains_without_resolution.tmp.new" \
                        && mv "${tmp_dir}/domains_without_resolution.tmp.new" "${tmp_dir}/domains_without_resolution.tmp"
                    rm -f "${tmp_dir}/alive_sorted.tmp"
                    # echo "Done!"
                else
                    # echo "Fail!"
                    echo "Error separating unresponsive subdomains." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
                    message "${domain}" failed
                    exit 1
                fi
            fi
        else
            # echo "Fail!"
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Error organizing and handling subdomain unresponsive file!"
            echo "Error organizing and handling subdomain unresponsive file!" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
            message "${domain}" failed
            exit 1
        fi
 
        # Sorting out...
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Removing duplicate subdomains... "
        sort -u -o "${report_dir}/domains_aliases.txt" "${tmp_dir}/domains_aliases.tmp" 2> /dev/null
        sort -u -o "${report_dir}/domains_alive.txt" "${tmp_dir}/domains_alive.tmp" 2> /dev/null
        sort -u -o "${report_dir}/domains_internal_ipv4.txt" "${tmp_dir}/domains_internal_ipv4.tmp" 2> /dev/null
        sort -u -o "${report_dir}/domains_external_ipv4.txt" "${tmp_dir}/domains_external_ipv4.tmp" 2> /dev/null
        sort -u -o "${report_dir}/domains_external_ipv6.txt" "${tmp_dir}/domains_external_ipv6.tmp" 2> /dev/null
        sort -u "${tmp_dir}/domains_without_resolution.tmp" | grep -E "${domain}$" > "${report_dir}/domains_without_resolution.txt" 2> /dev/null
        sort -u -o "${report_dir}/domains_thirdpart.txt" "${tmp_dir}/domains_thirdpart.tmp" 2> /dev/null
        # echo "Done!"

    else
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} The file with all domains from initial recon does not exist or is empty."
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Look all files from initial recon in ${tmp_dir} and fix the problem!"
        echo -e "The file with all domains from initial recon does not exist or is empty.\n\tLook all files from initial recon in ${tmp_dir} and fix the problem!" \
            | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        message "${domain}" failed
        exit 1
    fi    
}

# cleanup_etc_hosts — remove the collector-managed block from /etc/hosts.
# Called by build_consolidated_urls before writing new entries and via
# an EXIT trap so a run always leaves the system's hosts file clean.
cleanup_etc_hosts(){
    sed -i '/# collector-vhosts-start/,/# collector-vhosts-end/d' /etc/hosts 2>/dev/null
}

# build_consolidated_urls — merge webapp_urls.txt and vhost_urls.txt into
# a single deduplicated webapp_consolidated.txt, injecting temporary
# /etc/hosts entries when the run has produced etc_hosts_file.txt so
# getent (and by extension every downstream tool) can resolve vhosts.
# URLs that don't resolve after the injection are logged and dropped.
build_consolidated_urls(){
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Building consolidated URL list... "
    : > "${tmp_dir}/webapp_consolidated.tmp"
    [[ -s "${report_dir}/webapp_urls.txt" ]] && cat "${report_dir}/webapp_urls.txt" >> "${tmp_dir}/webapp_consolidated.tmp"
    [[ -s "${report_dir}/vhost_urls.txt" ]]  && cat "${report_dir}/vhost_urls.txt"  >> "${tmp_dir}/webapp_consolidated.tmp"
    [[ ! -s "${tmp_dir}/webapp_consolidated.tmp" ]] && { :; return 0; } # echo "Fail!"
    if [[ -s "${report_dir}/etc_hosts_file.txt" ]]; then
        cleanup_etc_hosts
        if [[ -w "/etc/hosts" ]]; then
            { echo "# collector-vhosts-start"; awk '{print $1"\t"$2}' "${report_dir}/etc_hosts_file.txt"; echo "# collector-vhosts-end"; } >> /etc/hosts
        else
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Warning: /etc/hosts is not writable — vhost entries will not resolve via getent. Run as root or grant write access." >> "${log_execution_file}"
            echo "Warning: /etc/hosts not writable; vhost entries skipped." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        fi
    fi
    sort -u "${tmp_dir}/webapp_consolidated.tmp" > "${tmp_dir}/webapp_consolidated_sorted.tmp"
    : > "${tmp_dir}/webapp_consolidated_validated.tmp"
    # Paralelizar com xargs (16 workers) para getent resolution.
    # NUL-delimited (xargs -0): a malformed line (e.g. tool error text that
    # ended up mixed into the URL list, containing a stray quote) can't be
    # misread as an unterminated quoted word. In the default whitespace-
    # delimited mode, xargs parses quotes itself and aborts the WHOLE batch
    # on "unmatched single quote", silently dropping every URL instead of
    # just the bad line. Lines that aren't even http(s) URLs are filtered
    # out up front and logged, instead of being handed to getent at all.
    local url_line
    while IFS= read -r url_line; do
        if [[ "${url_line}" =~ ^https?:// ]]; then
            printf '%s\0' "${url_line}"
        else
            echo "consolidated [skipped]: ${url_line} (not a URL)" >> "${log_execution_file}"
        fi
    done < "${tmp_dir}/webapp_consolidated_sorted.tmp" \
        | xargs -0 -P 16 -I {} bash -c '
        url="$1"
        host=$(echo "${url}" | sed -E "s|^https?://([^/:]+).*|\1|")
        if getent hosts "${host}" > /dev/null 2>&1; then
            echo "${url}"
            echo "consolidated [ok]:      ${url}" >> "'"${log_execution_file}"'"
        else
            echo "consolidated [skipped]: ${url} (no resolution)" >> "'"${log_execution_file}"'"
        fi
    ' _ {} >> "${tmp_dir}/webapp_consolidated_validated.tmp"
    sort -u -o "${report_dir}/webapp_consolidated.txt" "${tmp_dir}/webapp_consolidated_validated.tmp"
    mv "${report_dir}/webapp_urls.txt" "${tmp_dir}/webapp_urls.old" 2>/dev/null
    mv "${report_dir}/vhost_urls.txt"  "${tmp_dir}/vhost_urls.old"  2>/dev/null
    [[ ! -s "${report_dir}/webapp_consolidated.txt" ]] && { :; return 0; } # echo "Fail! (no resolvable hosts)"
    # echo "Done!"
    #($(wc -l < "${report_dir}/webapp_consolidated.txt") URLs)
}
