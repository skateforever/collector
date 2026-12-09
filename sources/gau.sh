#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * gau-src                                               #
#                                                           #
#############################################################

gau-src(){
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing gau... "
    echo -e "\nprintf '%s' \"${domain}\" | gau ${gau_options[*]}" >> "${log_execution_file}"
    printf '%s' "${domain}" | gau "${gau_options[@]}" > "${tmp_dir}/gau_output.tmp" 2>> "${log_execution_file}"
    local gau_exit="$?"
    # gau exits non-zero when every provider (wayback/commoncrawl/otx/
    # urlscan) fails outright (network down, all providers unreachable) —
    # distinct from running fine and returning zero URLs for a domain
    # with no archived history, which is exit 0 with an empty file.
    [[ "${gau_exit}" -ne 0 ]] && log_source_error "gau" "gau exited ${gau_exit}, see log for details"
    # echo "Done!"
    sleep 1
}

gau-src
