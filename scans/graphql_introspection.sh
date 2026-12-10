#!/bin/bash
#############################################################
# GraphQL introspection exposure check                      #
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * graphql_introspection_scan                            #
#                                                           #
# Input : ${report_dir}/domains_alive.txt                   #
# Output: ${report_dir}/webapp_graphql_introspection.txt    #
#         Format (TAB-separated):                           #
#           url  finding                                    #
#                                                           #
# Why this is a standalone scanner, not another              #
# webapp_exposure_scan()/saas-fingerprints.txt row: that      #
# function (items 2.5/2.6) is a GET + response-body-regex    #
# prober — every fingerprint row is a plain GET against a    #
# fixed path. GraphQL introspection needs a POST with a JSON #
# body, which doesn't fit that path|regex|service|severity   #
# shape at all. It's also the one thing item 1.1's original  #
# scope proposed that a wordlist-based dir-buster (dirsearch/ #
# gobuster/ffuf, already run by webapp_enum()) genuinely      #
# cannot do — a dir-buster only sends GETs, so introspection  #
# needed its own request shape regardless of wordlist         #
# coverage. See docs/TODO.md item 1.1 for the full reasoning  #
# on why its original static-exposure-paths-wordlist scope    #
# was dropped as redundant with dirsearch/gobuster/ffuf.      #
#############################################################

graphql_introspection_scan(){
    local target="$1"
    local alive_file="$2"
    local host url response
    local -a curl_proxy_args=()
    [[ -n "${use_proxy}" && "${use_proxy}" == "yes" ]] && curl_proxy_args=(--proxy "${proxy_ip}")

    local introspection_query='{"query":"query{__schema{types{name}}}"}'

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Probing for GraphQL introspection... "
    if [[ ! -s "${alive_file}" ]]; then
        log_source_error "graphql_introspection_scan" "input file missing or empty: ${alive_file}"
        return 1
    fi

    : > "${report_dir}/webapp_graphql_introspection.txt"
    while IFS= read -r host; do
        [[ -z "${host}" ]] && continue
        url="https://${host}/graphql"
        echo "curl ${curl_options_fast[*]} ${curl_proxy_args[*]} -s -X POST -H \"Content-Type: application/json\" -d '${introspection_query}' \"${url}\"" >> "${log_execution_file}"
        response="$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" -s -X POST -H "Content-Type: application/json" \
            -d "${introspection_query}" "${url}" 2>>"${log_execution_file}")"
        if [[ -z "${response}" ]]; then
            # Empty body: could be a connection failure (nothing listening
            # at /graphql) or a server that just doesn't have the path —
            # neither is a tool error, both are a normal negative result.
            # A real log_source_error candidate would be a non-zero curl
            # exit, which the command above doesn't capture separately
            # here since an empty body already covers both cases cheaply.
            continue
        fi
        if echo "${response}" | grep -q '"__schema"'; then
            echo -e "${url}\tintrospection-enabled" >> "${report_dir}/webapp_graphql_introspection.txt"
        fi
    done < "${alive_file}"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} GraphQL introspection scan done → ${report_dir}/webapp_graphql_introspection.txt"
}
