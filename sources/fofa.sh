#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * fofa-src                                              #
#                                                           #
#############################################################

fofa-src(){
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing fofa... "
    unset user_agent
    user_agent="$(get_user_agent)"
    if [[ -n "${fofa_api_key}" ]]; then
        fofa_query="$(echo -n "domain=\"${domain}\"" | base64 -w 0)"
        echo -e "\ncurl ${curl_options[@]} -H \"User-agent: ${user_agent}\" \"https://fofa.so/api/v1/search/all?key=${fofa_api_key}&qbase64=${fofa_query}&fields=domain,host&size=1000&full=true\"" >> "${log_execution_file}"
        fofa_result="$(curl "${curl_options[@]}" \
            -H "User-agent: ${user_agent}" \
            "https://fofa.so/api/v1/search/all?key=${fofa_api_key}&qbase64=${fofa_query}&fields=domain,host&size=1000&full=true" 2>> "${log_execution_file}")"
        echo "${fofa_result}" > "${tmp_dir}/fofa_output.json"
        # fofa's search API returns HTTP 200 with {"error": true, "errmsg": "..."}
        # on auth/quota failure — same shape as hunter.how/merklemap, no
        # HTTP-level signal to rely on.
        if [[ "$(echo "${fofa_result}" | jq -r '.error // false' 2>/dev/null)" == "true" ]]; then
            log_source_error "fofa" "$(echo "${fofa_result}" | jq -r '.errmsg // empty' 2>/dev/null)"
        fi
    else
        fofa_query="$(echo -n "domain=\"${domain}\"" | base64 -w 0)"
        echo -e "\ncurl ${curl_options[@]} -H \"User-agent: ${user_agent}\" \"https://fofa.so/result?qbase64=${fofa_query}\"" >> "${log_execution_file}"
        fofa_status="$(curl "${curl_options[@]}" -L \
            -H "User-agent: ${user_agent}" \
            -H "Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8" \
            -o "${tmp_dir}/fofa_output.html" -w '%{http_code}' \
            "https://fofa.so/result?qbase64=${fofa_query}" 2>> "${log_execution_file}")"
        [[ "${fofa_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "fofa" "HTTP ${fofa_status}"
    fi
    # echo "Done!"
    sleep 1
}

fofa-src
