#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * dnsrecon-src                                          #
#                                                           #
#############################################################

dnsrecon-src(){
    if [ "${#dns_wordlists[@]}" -gt 0 ]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing dnsrecon brute force ${#dns_wordlists[@]} time(s)... "
        for list in "${dns_wordlists[@]}"; do
            index=$(printf "%s\n" "${dns_wordlists[@]}" | grep -En "^${list}$" | awk -F":" '{print $1}')
            if [ -s "${list}" ]; then
                echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Execution number ${index}... "
                echo "dnsrecon -d ${domain} -t brt -D ${list} --threads ${dnsrecon_threads} -j ${tmp_dir}/dnsrecon_output_${index}.json" >> "${log_execution_file}"
                dnsrecon -d "${domain}" -t brt -D "${list}" --threads "${dnsrecon_threads}" \
                    -j "${tmp_dir}/dnsrecon_output_${index}.json" 2>> "${log_execution_file}"
                dnsrecon_exit="$?"
                # A wordlist that dnsrecon can't open, or every name server
                # unreachable, exits non-zero — zero hostnames resolving out
                # of a wordlist is a normal exit 0 with a near-empty JSON,
                # not a failure.
                [[ "${dnsrecon_exit}" -ne 0 ]] && log_source_error "dnsrecon" "execution ${index} exited ${dnsrecon_exit}, see log for details"
                sleep 1
            else
                echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Execution number ${index}, error: ${list} does not exist or is empty!"
                continue
            fi
            unset index
        done
        unset list
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} dnsrecon brute force execution is done."
    fi
}

dnsrecon-src
