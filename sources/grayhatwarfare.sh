#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * grayhatwarfare-src                                    #
#                                                           #
#############################################################

grayhatwarfare-src(){
    [[ -z "${grayhatwarfare_api_key}" ]] && return 0
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing grayhatwarfare... "
    unset user_agent
    user_agent="$(get_user_agent)"
    echo -e "\ncurl ${curl_options[@]} -H \"Authorization: Bearer ${grayhatwarfare_api_key}\" -H \"User-agent: ${user_agent}\" \"https://buckets.grayhatwarfare.com/api/v2/buckets?keywords=${domain}&limit=100\"" >> "${log_execution_file}"
    local grayhatwarfare_status
    grayhatwarfare_status="$(curl "${curl_options[@]}" \
        -H "Authorization: Bearer ${grayhatwarfare_api_key}" \
        -H "User-agent: ${user_agent}" \
        -o "${tmp_dir}/grayhatwarfare_output.json" -w '%{http_code}' \
        "https://buckets.grayhatwarfare.com/api/v2/buckets?keywords=${domain}&limit=100" 2>> "${log_execution_file}")"
    [[ "${grayhatwarfare_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "grayhatwarfare" "HTTP ${grayhatwarfare_status}"
    # echo "Done!"
    sleep 1
}

grayhatwarfare-src
