#!/bin/bash
#############################################################
# Port scan over the target's IPv4 surface                  #
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * nmap_scan                                             #
#                                                           #
#############################################################

nmap_scan(){
    if [ -s "${report_dir}/infra_ipv4.txt" ]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Getting information about IPs with nmap... "
        # -oN keeps the exact same human-readable content the previous
        # plain `> file` redirect produced (so the dashboard's existing
        # RAW_FILES entry for nmap_scan.txt is unaffected); -oG adds a
        # grepable sibling alongside it — one line per host, easy to
        # parse without re-deriving nmap's block format, useful for any
        # future per-finding ingestion (see TODO.md item 2.1) without
        # implementing that item here.
        echo -e "\nnmap ${nmap_options[@]} -iL \"${report_dir}/infra_ipv4.txt\" -oN \"${nmap_dir}/nmap_scan.txt\" -oG \"${nmap_dir}/nmap_scan.gnmap\"" >> "${log_execution_file}"
        nmap "${nmap_options[@]}" -iL "${report_dir}/infra_ipv4.txt" -oN "${nmap_dir}/nmap_scan.txt" -oG "${nmap_dir}/nmap_scan.gnmap" 2>> "${log_execution_file}"
        local nmap_exit="$?"
        # nmap exits non-zero on a real failure (bad target list, invalid
        # options, permission error for a raw-socket scan type, etc) —
        # that's different from scanning cleanly and finding every host
        # closed/filtered, which is exit 0 with an unremarkable result
        # file. Only the former is worth a log entry.
        [[ "${nmap_exit}" -ne 0 ]] && log_source_error "nmap" "nmap exited ${nmap_exit}, see log for details"
        # echo "Done!"
    else
        # Previously silent: infra_ipv4.txt missing/empty (DNS resolution
        # found no live hosts, or ran before infra_data populated it)
        # meant nmap_scan() did nothing with no trace anywhere — looked
        # identical to "ran and found nothing" instead of "never ran".
        log_source_error "nmap" "skipped, ${report_dir}/infra_ipv4.txt missing or empty"
    fi
}
