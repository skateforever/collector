#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * chaos-src                                             #
#                                                           #
#############################################################

chaos-src(){
    [[ -z "${chaos_api_key}" ]] && return 0
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing chaos... "
    unset user_agent
    user_agent="$(get_user_agent)"
    echo -e "\ncurl ${curl_options[@]} -H \"Authorization: ${chaos_api_key}\" -H \"User-agent: ${user_agent}\" \"https://dns.projectdiscovery.io/dns/${domain}/subdomains\"" >> "${log_execution_file}"
    local chaos_status
    chaos_status="$(curl "${curl_options[@]}" \
        -H "Authorization: ${chaos_api_key}" \
        -H "User-agent: ${user_agent}" \
        -o "${tmp_dir}/chaos_output.json" -w '%{http_code}' \
        "https://dns.projectdiscovery.io/dns/${domain}/subdomains" 2>> "${log_execution_file}")"
    [[ "${chaos_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "chaos" "HTTP ${chaos_status}"
    # echo "Done!"
    sleep 1
}

chaos-src
