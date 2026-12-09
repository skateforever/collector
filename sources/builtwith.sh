#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * builitwith                                            #
#                                                           #
#############################################################            

builtwith-src(){
    if [[ -n "${builtwith_api_key}" ]] && [[ -n "${builtwith_api_url}" ]]; then
        unset user_agent
        user_agent="$(get_user_agent)"
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing builtwith subdomain... "
        echo -e "\ncurl ${curl_options[@]} -H \"User-agent: ${user_agent}\" ${builtwith_api_url}/v21/api.json?KEY=${builtwith_api_key}&LOOKUP=${domain}" >> "${log_execution_file}"
        builtwith_status="$(curl "${curl_options[@]}" -H "User-agent: ${user_agent}" -o "${tmp_dir}/builtwith_subdomain_output.json" -w '%{http_code}' "${builtwith_api_url}/v21/api.json?KEY=${builtwith_api_key}&LOOKUP=${domain}" 2>> "${log_execution_file}")"
        [[ "${builtwith_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "builtwith" "HTTP ${builtwith_status}"
        # echo "Done!"
    fi
}

builtwith-src
