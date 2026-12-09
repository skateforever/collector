#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * synapsint-src                                         #
#                                                           #
#############################################################

synapsint-src(){
    [[ -z "${synapsint_api_key}" ]] && return 0
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing synapsint... "
    echo -e "\ncurl ${curl_options[@]} -H \"X-API-KEY: ${synapsint_api_key}\" \"https://synapsint.pythonanywhere.com/subdomains/${domain}\"" >> "${log_execution_file}"
    local synapsint_status
    synapsint_status="$(curl "${curl_options[@]}" \
        -H "X-API-KEY: ${synapsint_api_key}" \
        -o "${tmp_dir}/synapsint_output.json" -w '%{http_code}' \
        "https://synapsint.pythonanywhere.com/subdomains/${domain}" 2>> "${log_execution_file}")"
    [[ "${synapsint_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "synapsint" "HTTP ${synapsint_status}"
    # echo "Done!"
    sleep 1
}

synapsint-src
