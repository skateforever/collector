#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * publicwww-src                                         #
#                                                           #
#############################################################

publicwww-src(){
    [[ -z "${publicwww_api_key}" ]] && return 0
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing publicwww... "
    unset user_agent
    user_agent="$(get_user_agent)"
    echo -e "\ncurl ${curl_options[@]} -H \"User-agent: ${user_agent}\" \"https://publicwww.com/websites/%22.${domain}%22/?export=csv&k=${publicwww_api_key}\"" >> "${log_execution_file}"
    local publicwww_status
    publicwww_status="$(curl "${curl_options[@]}" \
        -H "User-agent: ${user_agent}" \
        -o "${tmp_dir}/publicwww_output.tmp" -w '%{http_code}' \
        "https://publicwww.com/websites/%22.${domain}%22/?export=csv&k=${publicwww_api_key}" 2>> "${log_execution_file}")"
    [[ "${publicwww_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "publicwww" "HTTP ${publicwww_status}"
    # echo "Done!"
    sleep 1
}

publicwww-src
