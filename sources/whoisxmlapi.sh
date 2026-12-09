#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * whoisxmlapi                                           #
#                                                           #
#############################################################            

whoisxmlapi-src(){
    if [[ -n "${whoisxmlapi_api_key}" ]] && [[ -n "${whoisxmlapi_subdomain_url}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing whoisxmlapi... "
        unset user_agent
        user_agent="$(get_user_agent)"
        echo -e "\ncurl ${curl_options[@]} -H \"User-agent: ${user_agent}\" -X POST \"${whoisxmlapi_subdomain_url}\" -H \"Content-Type: application/json\" --data '{\"apiKey\": \"${whoisxmlapi_api_key}\", \"domains\": {\"include\": [\"${domain}\"]},\"subdomains\": {\"include\": [],\"exclude\": []}}' | jq -r '.domainsList[]'" >> "${log_execution_file}"
        whoisxmlapi_status="$(curl "${curl_options[@]}" -H "User-agent: ${user_agent}" \
            -X POST "${whoisxmlapi_subdomain_url}" -H "Content-Type: application/json" \
            --data \
            '{"apiKey": "'${whoisxmlapi_api_key}'", "domains": {"include": ["'${domain}'"]},"subdomains": {"include": [],"exclude": []}}' \
            -o "${tmp_dir}/whoisxmlapi_output.json" -w '%{http_code}' \
            2>> "${log_execution_file}")"
        [[ "${whoisxmlapi_status}" =~ ^(4|5)[0-9]{2}$ ]] && log_source_error "whoisxmlapi" "HTTP ${whoisxmlapi_status}"
        # echo "Done!"
    fi
    sleep 1
}

whoisxmlapi-src
