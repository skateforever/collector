#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * shodan-src                                            #
#                                                           #
#############################################################            

shodan-src(){
    shodan_use=$(echo "${shodan_use}" | tr '[:upper:]' '[:lower:]')

    if [ -n "${shodan_use}" ] && [ "${shodan_use}" == "yes" ]; then
        if [ "${shodan_use}" == "yes" ]; then
            [[ -n "${shodan_just_scan_main_domain}" ]] && \
                shodan_just_scan_main_domain=$(echo "${shodan_just_scan_main_domain}" | tr '[:upper:]' '[:lower:]')
            if [ -n "${shodan_apikey}" ] && [ ! -s ~/.shodan/api_key ]; then
                shodan init "${shodan_apikey}" > /dev/null
            fi
        fi
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing shodan... "
        echo -e "\nshodan search --no-color --fields hostnames hostname:${domain}" >> "${log_execution_file}"
        shodan search --no-color --fields hostnames hostname:"${domain}" \
            > "${tmp_dir}/shodan_output.tmp" \
            2>> "${log_execution_file}"
        local shodan_exit="$?"
        # shodan CLI exits non-zero on auth/quota/API errors (it prints
        # the reason to stderr, already captured in log_execution_file
        # above) — a zero exit with an empty result file is a legitimate
        # "no hosts found", not a failure.
        [[ "${shodan_exit}" -ne 0 ]] && log_source_error "shodan" "shodan CLI exited ${shodan_exit}, see log for details"
        # echo "Done!"
        sleep 1
    fi
}

shodan-src
