# Shared help output. usage() adds exit 1; collector-docker calls
# collector_usage_body with-image so its -i|--image option sits in the same menu.

collector_usage_body(){
    local _shutdown_scopes
    _shutdown_scopes="$(IFS='|'; printf '%s' "${collector_shutdown_scopes[*]}")"
    (
    echo "Basic usage:"
    echo -e "       ${yellow}$0${reset} ${green}-d domain.com --recon${reset}"
    echo -e "       ${yellow}$0${reset} ${green}-dl /path/file/domain_list.txt --recon${reset}"
    echo -e "       ${yellow}$0${reset} ${green}-u http://domain.com --webapp-wordlists /path/file/wordlist.txt${reset}"
    echo ""
    echo "Options: "
    echo -e "\t-d  |--domain                  - Specify a valid domain [${red}needed${reset}]."
    echo -e "\t-dd |--delete-domains          - Delete one or more domains from the database and remove their"
    echo -e "\t\t\t\t        outputs/<domain> directories. Accepts comma-separated domains; may be repeated."
    echo -e "\t\t\t\t        ${red}Must be used alone${reset}."
    echo -e "\t-dh |--dns-history             - Per-domain DNS history module: resolves every name already known for the"
    echo -e "\t\t\t\t        domain and keeps host + record history (first/last seen per run, new/gone)"
    echo -e "\t\t\t\t        in ${yellow}collector-results${reset} (tables ${yellow}dns_history_hosts${reset}/${yellow}dns_history_records${reset})."
    echo -e "\t\t\t\t        ${red}used only with${reset} ${yellow}-d|--domain${reset}; runs standalone (cron) or with ${yellow}-r|--recon${reset}."
    echo -e "\t-dl |--domain-list             - Specify a valid domain [${red}needed${reset}]."
    echo -e "\t-dr |--dry-run                 - Validate configuration and pre-flight checks without executing any recon."
    echo -e "\t\t\t\t        Prints target, wordlists, port detection, proxy settings, and exits."
    echo -e "\t-ed |--exclude-domains         - Specify excluded subdomains after all treated files, ${red}used only with${reset}"
    echo -e "\t\t\t\t        ${yellow}-d|--domain${reset}: use ${yellow}-ed domain1.com,domain2.com${reset} OR ${yellow}--exclude-domains"
    echo -e "\t\t\t\t        domain1.com,domain2.com${reset}"
    echo -e "\t-el |--exclude-domain-list     - Specify excluded subdomains from a file after all treated files, ${red}used only"
    echo -e "\t\t\t\t        with${reset} ${yellow}-d|--domain${reset} or ${yellow}-dl|--domain-list${reset}: use ${yellow}-el"
    echo -e "\t\t\t\t        /path/file/excluded_domains_list.txt${reset} OR ${yellow}--exclude-domain-list"
    echo -e "\t\t\t\t        /path/file/excluded_domains_list.txt${reset}"
    echo -e "\t-fs |--fdns-snapshot           - Per-domain FDNS snapshot module: builds the name universe (history + CT +"
    echo -e "\t\t\t\t        ${yellow}dns_wordlists${reset} + NSEC walk/zone transfer), detects the zone wildcard and stores a"
    echo -e "\t\t\t\t        dated forward-DNS snapshot in ${yellow}fdns_snapshots${reset} (diff vs previous snapshot)."
    echo -e "\t\t\t\t        ${red}used only with${reset} ${yellow}-d|--domain${reset}; runs standalone (cron) or with ${yellow}-r|--recon${reset}."
    echo -e "\t-h  |--help                    - Show this help."
    if [[ "${1:-}" == "with-image" ]]; then
    echo -e "\t-i  |--image <subcommand>      - Manage the collector Docker image: Subcommands: update (Pull latest changes,"
    echo -e "\t\t\t\t        rebuild only if structural files changed), build-only (Skip git pull,"
    echo -e "\t\t\t\t        rebuild the image), pull (Pull latest changes without rebuilding), create"
    echo -e "\t\t\t\t        (Full clean rebuild from scratch: --no-cache --pull), rm|remove (Remove the"
    echo -e "\t\t\t\t        local image). Options: --no-cache (pass to docker build; implied by"
    echo -e "\t\t\t\t        'create'), --progress=<mode> (plain default, auto, tty), --force-build"
    echo -e "\t\t\t\t        (update only), --force (rm|remove only)."
    fi
    echo -e "\t-l  |--limit-urls              - Specify the url quantity to run dirsearch and gobuster for dirs and files"
    echo -e "\t\t\t\t        enumeration [${red}used only with${reset} ${yellow}-d|--domain${reset}]: use ${yellow}-l 10${reset} OR ${yellow}--limit-urls 10${reset}"
    echo -e "\t-mu |--mcp-up                  - Requests the collector-mcp.py server. The server never starts unless this"
    echo -e "\t\t\t\t        flag is passed. Alone (no target flag): starts it and keeps the process"
    echo -e "\t\t\t\t        alive until stopped. Skips recon entirely. Requires"
    echo -e "\t\t\t\t        ${yellow}collector_mcp_transport=\"streamable-http\"${reset} in ${yellow}conf.d/operation.conf${reset} — fails"
    echo -e "\t\t\t\t        with a clear message otherwise (stdio has no port for a"
    echo -e "\t\t\t\t        background/foreground service to bind). Combined with ${yellow}-d|--domain${reset} (or"
    echo -e "\t\t\t\t        ${yellow}-dl${reset}/${yellow}-u${reset}) and ${yellow}-r|--recon${reset}: runs recon first, then starts the server (after"
    echo -e "\t\t\t\t        ${yellow}--report-up${reset}'s own dashboard, if both are passed) and keeps the process alive"
    echo -e "\t\t\t\t        afterward. Either way, Ctrl-C, ${yellow}--shutdown${reset}, or ${yellow}docker stop${reset} on the host stops"
    echo -e "\t\t\t\t        the server and exits."
    echo -e "\t-p  |--proxy                   - This option will use a provided proxy (with port) to avoid or bypass WAF"
    echo -e "\t\t\t\t        block."
    echo -e "\t-r  |--recon                   - Will execute a recon until you find out what domains are web application:"
    echo -e "\t\t\t\t        ${red}used only with${reset} ${yellow}-d|--domain${reset} The webapp_enum function will be ignored, and the"
    echo -e "\t\t\t\t        recon execution will be finished."
    echo -e "\t-ru |--report-up               - Requests the web-report dashboard. The dashboard never starts unless this"
    echo -e "\t\t\t\t        flag is passed. Alone (no target flag): opens the dashboard against the"
    echo -e "\t\t\t\t        existing outputs directory (read paths use mode=ro; the only write is the"
    echo -e "\t\t\t\t        explicit domain delete) and exits when stopped. Skips recon entirely."
    echo -e "\t\t\t\t        Requires ${yellow}collector-results${reset} inside ${yellow}support/database${reset} — fails with a clear"
    echo -e "\t\t\t\t        message if no recon has completed yet. Combined with ${yellow}-d|--domain${reset} (or ${yellow}-dl${reset}/${yellow}-u${reset})"
    echo -e "\t\t\t\t        and ${yellow}-r|--recon${reset}: runs recon first, then brings the dashboard up and keeps the"
    echo -e "\t\t\t\t        process alive afterward. Either way, Ctrl-C, ${yellow}--shutdown${reset}, or ${yellow}docker stop${reset} on"
    echo -e "\t\t\t\t        the host stops the dashboard and exits."
    echo -e "\t-s  |--subdomain-brute         - Specify the wordlist to put in dns_wordlist array and execute gobuster and"
    echo -e "\t\t\t\t        dnssearch brute force, ${red}used only with${reset} ${yellow}-d|--domain${reset}. By default the array is"
    echo -e "\t\t\t\t        empty and not execute amass, gobuster and dnssearch. This option take a long"
    echo -e "\t\t\t\t        time to finish, use this own your need! The success of use those tools is a"
    echo -e "\t\t\t\t        good wordlist: use ${yellow}-s /path/to/wordlist1,/path/to/wordlist2${reset} OR"
    echo -e "\t\t\t\t        ${yellow}--subdomain-brute /path/to/wordlist1,/path/to/wordlist2${reset}"
    echo -e "\t-sd |--shutdown [scope]        - Inside a container (this script): stops ${red}everything running in it${reset} — the"
    echo -e "\t\t\t\t        web-report dashboard AND the MCP server, whichever (if either) are running."
    echo -e "\t\t\t\t        Equivalent to ${yellow}docker stop${reset} on the container; there is no partial/surgical"
    echo -e "\t\t\t\t        stop from here. Sends SIGTERM to each running service pid, waits up to 5s,"
    echo -e "\t\t\t\t        then SIGKILLs if needed. No-op for a service that is not running. ${red}Must be"
    echo -e "\t\t\t\t        used alone${reset} — passing any other parameter alongside it is rejected. From the"
    echo -e "\t\t\t\t        host (${yellow}collector-docker --shutdown${reset}): takes an optional scope right after it —"
    echo -e "\t\t\t\t        ${_shutdown_scopes} (default: all). ${yellow}all${reset} tears down"
    echo -e "\t\t\t\t        everything; ${yellow}report${reset}/${yellow}mcp${reset} stop just that one service inside the persistent"
    echo -e "\t\t\t\t        dashboard/MCP container, leaving the other running; ${yellow}recon${reset}/${yellow}url${reset}/${yellow}domain-list${reset}"
    echo -e "\t\t\t\t        remove only the matching ${yellow}-d/-u/-dl${reset} Docker containers, identified by a"
    echo -e "\t\t\t\t        ${yellow}collector.scope${reset} Docker label collector-docker attaches at launch. ${red}Containers"
    echo -e "\t\t\t\t        launched before this label existed are never matched${reset} by"
    echo -e "\t\t\t\t        ${yellow}recon${reset}/${yellow}url${reset}/${yellow}domain-list${reset}/${yellow}all${reset} — only ${yellow}report${reset}/${yellow}mcp${reset} (and the fixed part of ${yellow}all${reset})"
    echo -e "\t\t\t\t        still find the persistent container by its fixed name."
    echo -e "\t-u  |--url                     - Specify a valid url [${red}needed${reset}] to retrieve information from specified URL"
    echo -e "\t\t\t\t        using the webapp_enum function."
    echo -e "\t-vc |--vhost-check             - Will execute vhost_check against live IPs to discover virtual hosts among"
    echo -e "\t\t\t\t        candidates with prior evidence (domains_without_resolution.txt), dual-tool"
    echo -e "\t\t\t\t        (curl+httpx) STRONG/WEAK confidence. ${red}used only with${reset} ${yellow}-d|--domain${reset} and"
    echo -e "\t\t\t\t        ${yellow}-wd|--webapp-discovery${reset}. Independent of ${yellow}-vp|--vhost-probe${reset} — use either or"
    echo -e "\t\t\t\t        both."
    echo -e "\t-vp |--vhost-probe             - Will execute vhost_probe against live IPs to discover virtual hosts by"
    echo -e "\t\t\t\t        brute-forcing a wordlist (no prior evidence needed), confirmed by"
    echo -e "\t\t\t\t        reproducibility. ${red}used only with${reset} ${yellow}-d|--domain${reset}, ${yellow}-wd|--webapp-discovery${reset} and"
    echo -e "\t\t\t\t        ${yellow}-vpw|--vhost-probe-wordlist${reset} [${red}needed${reset}]. Independent of ${yellow}-vc|--vhost-check${reset} — use"
    echo -e "\t\t\t\t        either or both."
    echo -e "\t-vpw|--vhost-probe-wordlist    - Specify the wordlist ${yellow}-vp|--vhost-probe${reset} brute-forces vhost names from [${red}needed"
    echo -e "\t\t\t\t        with${reset} ${yellow}-vp|--vhost-probe${reset}]: use ${yellow}-vpw /path/to/wordlist.txt${reset} OR"
    echo -e "\t\t\t\t        ${yellow}--vhost-probe-wordlist /path/to/wordlist.txt${reset}"
    echo -e "\t-w  |--watch                   - Native continuous-monitoring daemon, ${red}used only with${reset} ${yellow}-ru|--report-up${reset} ${red}alone${reset}"
    echo -e "\t\t\t\t        (no target flag). Periodically re-runs recon for every already-known target"
    echo -e "\t\t\t\t        (conf.d/operation.conf's ${yellow}watch_interval_hours${reset}, default 24h), reusing each"
    echo -e "\t\t\t\t        target's own recon-shaping flags from its last run — no need to re-invoke"
    echo -e "\t\t\t\t        collector-docker every cycle. Ctrl-C, ${yellow}--shutdown${reset}, or ${yellow}docker stop${reset} on the host"
    echo -e "\t\t\t\t        stops it along with the dashboard."
    echo -e "\t-wc |--webapp-crawler          - Will execute web application crawler to get js files and look for url"
    echo -e "\t\t\t\t        parameters${reset},"
    echo -e "\t-wd |--webapp-discovery        - Will execute the function webapp_alive, ${yellow}execute only with the -r|--recon and"
    echo -e "\t\t\t\t        -wsd|--webapp-short-detection, -wld|--webapp-long-detection, or"
    echo -e "\t\t\t\t        -wcp|--webapp-common-ports options${reset}, without this option the collector will"
    echo -e "\t\t\t\t        reduce time execution and receive only domains and subdomains"
    echo -e "\t-we |--webapp-enum             - By default, a function called webapp_enum will be executed, ${red}unless${reset} the"
    echo -e "\t\t\t\t        collector is run recon-only option (${yellow}-r${reset} OR ${yellow}--recon${reset}). After the use the"
    echo -e "\t\t\t\t        collector with the recon-only option (${yellow}-r${reset} OR ${yellow}--recon${reset}) you can use this option"
    echo -e "\t\t\t\t        (${yellow}-we${reset} OR ${yellow}--webapp-enum${reset}) retrieve information from the web application: ${red}used"
    echo -e "\t\t\t\t        only with${reset} ${yellow}-d|--domain${reset}"
    echo -e "\t-ws |--webapp-scan             - Will execute web application scan with nuclei and acunetix${reset},"
    echo -e "\t-wxc|--webapp-xss-confirm      - ${red}Opt-in, active exploitation${reset}: confirms reflected-XSS/SQLi candidates already"
    echo -e "\t\t\t\t        flagged by the crawler with dalfox/sqlmap, ${red}used only with${reset}"
    echo -e "\t\t\t\t        ${yellow}-wc|--webapp-crawler${reset}."
    echo -e "\t-wcp|--webapp-common-ports     - Will probe the union of webapp_http_ports and webapp_tls_ports"
    echo -e "\t\t\t\t        (conf.d/functions.conf) — the plain-HTTP and TLS ports whose protocol is"
    echo -e "\t\t\t\t        fixed by convention."
    echo -e "\t-wld|--webapp-long-detection   - Will execute the full port list: webapp_http_ports + webapp_tls_ports +"
    echo -e "\t\t\t\t        webapp_multiple_ports (conf.d/functions.conf) — the comprehensive/slow"
    echo -e "\t\t\t\t        option."
    echo -e "\t-wsd|--webapp-short-detection  - Will execute the list of ports setup in conf.d/functions.conf as variable"
    echo -e "\t\t\t\t        webapp_http_ports (ports fixed as plain HTTP by convention)."
    echo -e "\t-ww |--webapp-wordlists        - Specity more wordlists to put in web_wordlist array as the first wordlist to"
    echo -e "\t\t\t\t        enumerate dirs and files from website. use ${yellow}-ww"
    echo -e "\t\t\t\t        /path/to/wordlist1,/path/to/wordlist2${reset} OR ${yellow}--webapp-wordlists"
    echo -e "\t\t\t\t        /path/to/wordlist1,/path/to/wordlist2${reset}"
    echo ""
    echo "Notes:"
    echo -e "\t- To stop a running collector, use ${yellow}docker stop <container>${reset} on the host."
    echo -e "\t- To remove a target's results, ${yellow}rm -rf${reset} the corresponding directory on the host."
    echo -e "\t- Output directory is fixed at ${yellow}/opt/collector/outputs${reset} inside the container."
    echo -e "\t  To control where results land on the host, change the ${yellow}-v"
    echo -e "\t  <host_path>:/opt/collector/outputs${reset} mount in collector-docker / docker run."
    echo ""
    ) 1>&2
}

usage(){
    collector_usage_body
    exit 1
}

collector_docker_usage(){
    collector_usage_body with-image
}

# collector-docker image-management usage (host-side wrapper). Sourced from
# this same functions/usage.sh by collector-docker; the option/subcommand
# names come from functions/menu.sh's collector_docker_image_* arrays.
collector_docker_image_usage(){
    cat <<EOF
Usage: $0 -i|--image <subcommand> [--no-cache] [--force-build] [--force]

Subcommands:
  update              Pull latest changes, rebuild only if structural files changed
  build-only          Skip git pull, rebuild the image (uses Docker's build cache)
  pull                Pull latest changes without rebuilding
  create              Full clean rebuild from scratch (--no-cache --pull), ignoring git
  rm|remove           Remove the local image (docker rmi)

Options:
  --no-cache          Pass --no-cache to docker build (implied by 'create')
  --progress=<mode>   Docker build progress output: plain (default), auto, tty
  --force-build       Rebuild even if no structural changes were detected (update only)
  --force             Force removal even if a stopped container still references it (rm|remove only)

The image is only rebuilt when structural files change (Dockerfiles, binary
dependencies). Script changes are picked up automatically via host volume
mounts (see SECTION 2 / 'collector-docker -d ...').

Environment:
  COLLECTOR_IMAGE=${COLLECTOR_IMAGE:-collector:latest}
  DOCKERFILE=${DOCKERFILE:-Dockerfile}
  BUILD_PROGRESS=${BUILD_PROGRESS:-plain}
EOF
}
