#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * fullhunt-src                                          #
#                                                           #
#############################################################

fullhunt-src(){
    [[ -z "${fullhunt_api_key}" ]] && return 0
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing fullhunt... "
    unset user_agent
    user_agent="$(get_user_agent)"
    echo -e "\ncurl ${curl_options[@]} -H \"X-API-Key: ${fullhunt_api_key}\" -H \"User-agent: ${user_agent}\" \"https://fullhunt.io/api/v1/domain/${domain}/details\"" >> "${log_execution_file}"
    local fullhunt_status
    fullhunt_status="$(curl "${curl_options[@]}" \
        -H "X-API-Key: ${fullhunt_api_key}" \
        -H "User-agent: ${user_agent}" \
        -o "${tmp_dir}/fullhunt_output.json" -w '%{http_code}' \
        "https://fullhunt.io/api/v1/domain/${domain}/details" 2>> "${log_execution_file}")"
    [[ "${fullhunt_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "fullhunt" "HTTP ${fullhunt_status}"
    # echo "Done!"
    sleep 1
}

fullhunt-src
