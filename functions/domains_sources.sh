#!/bin/bash

#############################################################
# Load all source files to domains_recon function           #
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * subdomains_recon                                      #
#                                                           #
#############################################################            

subdomains_recon(){
    if [ -d "${tmp_dir}" ]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Initializing the subdomains discovery and this might take a certain time!"
        # asn-sweep.sh and ptr-sweep.sh are NOT in this list — they need the
        # full infra_ipv4.txt (every discovered IP, not just the root
        # domain's), which only exists after infra_data() runs later in
        # domains_recon.sh. They're sourced and called explicitly there.
        source_files=(alienvault.sh amass.sh anubis.sh bevigil.sh bing.sh bruteforce.sh bufferover.sh builtwith.sh \
            c99.sh caa-enum.sh censys.sh certspotter.sh chaos.sh circl.sh commoncrawl.sh crt.sh dns-mining.sh dnsdumpster.sh \
            dnsrecon.sh dnsrepo.sh fofa.sh fullhunt.sh gau.sh github.sh grayhatwarfare.sh grepapp.sh greynoise.sh hackerone.sh hackertarget.sh hdc.sh \
            hunterhow.sh intelx.sh jldc.sh katana.sh leakix.sh merklemap.sh netcraft.sh netlas.sh ns-brute.sh nsec-walk.sh \
            onyphe.sh publicwww.sh pulsedive.sh rapiddns.sh robots-sitemap.sh robtex.sh securitytrails.sh shodan.sh \
            srv-enum.sh subdomaincenter.sh subfinder.sh sublist3r.sh synapsint.sh threatminer.sh tlsx.sh urlfinder.sh urlhaus.sh urlscan.sh \
            virustotal.sh waybackurls.sh webarchive.sh whoisxmlapi.sh zonetransfer.sh)
        # docs/TODO.md item 1: each file above is independent and writes
        # only its own ${tmp_dir}/<source>_output.{tmp,json} — confirmed
        # by grep, no source reads another's file — so there's nothing to
        # throttle or time-box here. Same "launch a known, fixed N, wait
        # for all" shape as dns_parallel_worker/merge_parallel_dns_results
        # above, just no chunking needed since each source is already its
        # own unit of work. Each one still runs exactly as long as it
        # needs (no timeout) — a legitimately slow tool (amass, subfinder)
        # finishing late doesn't block anything else, it just means
        # subdomains_recon() itself doesn't return until the slowest one
        # is done, same guarantee the old serial loop gave, just without
        # every fast source waiting behind it first. github_secrets_scan()
        # (called by the caller right after this function returns) depends
        # on every one of these — including github.sh's own
        # github_output.json — having actually finished, which the `wait`
        # loop below guarantees regardless of which source ends up slowest.
        local -a src_pids=()
        for src in "${source_files[@]}"; do
            ( source "${collector_path}/sources/${src}" ) &
            src_pids+=($!)
        done
        for pid in "${src_pids[@]}"; do
            wait "${pid}" 2>/dev/null
        done
    else
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Make sure the directories structure was created. Stopping the script!"
        echo -e "Make sure the directories structure was created. Stopping the script!" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        message "${domain}" failed
        exit 1
    fi
}
