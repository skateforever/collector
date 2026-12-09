#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * dnsdumpster-src                                       #
#                                                           #
#############################################################            

dnsdumpster-src(){
    if [ -n "${dnsdumpster_api_key}" ]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing dns dumpster... "
        unset user_agent
        user_agent="$(get_user_agent)"
        echo -e "\ncurl ${curl_options[@]} -H \"User-agent: ${user_agent}\" -H \"X-API-Key: ${dnsdumpster_api_key}\" ${dnsdumpster_url}/${domain}" >> "${log_execution_file}"
        local dnsdumpster_status
        dnsdumpster_status="$(curl "${curl_options[@]}" -H "User-agent: ${user_agent}" -H "X-API-Key: ${dnsdumpster_api_key}" -o "${tmp_dir}/dnsdumpster_output.json" -w '%{http_code}' "${dnsdumpster_url}/${domain}" 2>> "${log_execution_file}")"
        [[ "${dnsdumpster_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "dnsdumpster" "HTTP ${dnsdumpster_status}"
        # echo "Done!"
        sleep 1
    fi
}

dnsdumpster-src
