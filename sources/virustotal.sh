#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * virustotal                                            #
#                                                           #
#############################################################            

virustotal-src(){
    if [[ -n "${virustotal_api_url}" ]] && [[ -n "${virustotal_api_key}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing virus total... "
        unset user_agent
        user_agent="$(get_user_agent)"
        echo -e "\ncurl ${curl_options[@]} -H \"User-agent: ${user_agent}\" -H \"X-Apikey: ${virustotal_api_key}\" \"${virustotal_api_url}/${domain}/subdomains?limit=40\"" >> "${log_execution_file}"
        virustotal_status="$(curl "${curl_options[@]}" -H "User-agent: ${user_agent}" -H "X-Apikey: ${virustotal_api_key}" \
            -o "${tmp_dir}/virustotal_output.json" -w '%{http_code}' "${virustotal_api_url}/${domain}/subdomains?limit=40" \
            2>> "${log_execution_file}")"
        [[ "${virustotal_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "virustotal" "HTTP ${virustotal_status}"
        sleep 1
        # echo "Done!"
    fi
}

virustotal-src
