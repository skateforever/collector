#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * github-src                                            #
#                                                           #
#############################################################

github-src(){
    [[ -z "${github_token}" ]] && return 0
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing github... "
    : > "${tmp_dir}/github_output.json"
    for github_page in $(seq 1 10); do
        echo -e "\ncurl ${curl_options[*]} -H \"Authorization: token [REDACTED]\" -H \"Accept: application/vnd.github.v3.text-match+json\" -H \"X-GitHub-Api-Version: 2022-11-28\" \"https://api.github.com/search/code?q=${domain}&per_page=100&page=${github_page}\"" >> "${log_execution_file}"
        github_result="$(curl "${curl_options[@]}" \
            -H "Authorization: token ${github_token}" \
            -H "Accept: application/vnd.github.v3.text-match+json" \
            -H "X-GitHub-Api-Version: 2022-11-28" \
            "https://api.github.com/search/code?q=${domain}&per_page=100&page=${github_page}" 2>> "${log_execution_file}")"
        echo "${github_result}" >> "${tmp_dir}/github_output.json"
        # GitHub's search API returns HTTP 200 with a {"message": "..."}
        # body on auth/rate-limit failures (no .items key at all) — a
        # zero-length .items on a genuinely successful page looks
        # identical to "no more results", so distinguish them by the
        # presence of .message instead of relying on the HTTP status.
        github_error_message="$(echo "${github_result}" | jq -r '.message // empty' 2>/dev/null)"
        if [[ -n "${github_error_message}" ]]; then
            log_source_error "github" "${github_error_message}"
            break
        fi
        [[ "$(echo "${github_result}" | jq -r '.items | length' 2>/dev/null)" -eq 0 ]] && break
        sleep 2
    done
    # echo "Done!"
}

github-src
