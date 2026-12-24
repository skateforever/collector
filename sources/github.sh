#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the function:                   #
#                                                           #
#   * github-src                                            #
#                                                           #
#############################################################
#
# Only github-src() lives here now. It's a one-shot parallel worker like
# every other file in sources/ — sourced inside subdomains_recon()'s
# `( source ... ) &` loop (functions/domains_sources.sh), one subshell per
# source. A function defined inside that subshell doesn't survive it, so
# github_repos_scan_and_wordlist/github_secrets_scan/github_wordlist_build
# (item 1.8, called AFTER subdomains_recon() returns, from
# functions/domains_recon.sh) moved to functions/github_recon.sh instead
# — sourced once, up front, into the main shell, same as every other
# functions/*.sh file. Keeping them here caused a real bug: the caller's
# later `github_secrets_scan` call failed with "command not found" the
# moment this file started being sourced in a subshell for the
# parallelization — confirmed live via a real collector-docker run.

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
