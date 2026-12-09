#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * c99-src                                               #
#                                                           #
#############################################################

c99-src(){
    [[ -z "${c99_api_key}" ]] && return 0
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing c99... "
    unset user_agent
    user_agent="$(get_user_agent)"
    echo -e "\ncurl ${curl_options[@]} -H \"User-agent: ${user_agent}\" \"https://api.c99.nl/subdomainfinder?key=${c99_api_key}&domain=${domain}&json\"" >> "${log_execution_file}"
    local c99_status
    c99_status="$(curl "${curl_options[@]}" \
        -H "User-agent: ${user_agent}" \
        -o "${tmp_dir}/c99_output.json" -w '%{http_code}' \
        "https://api.c99.nl/subdomainfinder?key=${c99_api_key}&domain=${domain}&json" 2>> "${log_execution_file}")"
    [[ "${c99_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "c99" "HTTP ${c99_status}"
    # echo "Done!"
    sleep 1
}

c99-src
