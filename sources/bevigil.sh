#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * bevigil-src                                           #
#                                                           #
#############################################################

bevigil-src(){
    [[ -z "${bevigil_api_key}" ]] && return 0
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing bevigil... "
    unset user_agent
    user_agent="$(get_user_agent)"
    echo -e "\ncurl ${curl_options[@]} -H \"X-Access-Token: ${bevigil_api_key}\" -H \"User-agent: ${user_agent}\" \"https://osint.bevigil.com/api/${domain}/subdomains/\"" >> "${log_execution_file}"
    local bevigil_status
    bevigil_status="$(curl "${curl_options[@]}" \
        -H "X-Access-Token: ${bevigil_api_key}" \
        -H "User-agent: ${user_agent}" \
        -o "${tmp_dir}/bevigil_output.json" -w '%{http_code}' \
        "https://osint.bevigil.com/api/${domain}/subdomains/" 2>> "${log_execution_file}")"
    [[ "${bevigil_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "bevigil" "HTTP ${bevigil_status}"
    # echo "Done!"
    sleep 1
}

bevigil-src
