#!/bin/bash
#############################################################
# Menu options file for collector script                    #
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#    * check_argument                                       #
#    * menu                                                 #
#                                                           #
#############################################################

# CLI option registry — single source of truth for collector's options.
# collector-docker sources this file and reads these arrays directly; flat
# indexed arrays only (host may be bash 3.2: no associative arrays/mapfile).
collector_options=()
collector_options+=(-d --domain -dd --delete-domains -dh --dns-history -dl --domain-list -dr --dry-run -ed --exclude-domains -el --exclude-domain-list -fs --fdns-snapshot -h --help)
collector_options+=(-l --limit-urls -md --mcp-down -mu --mcp-up -p --proxy -r --recon -rd --report-down -ru --report-up)
collector_options+=(-s --subdomain-brute -sd --shutdown -u --url -vc --vhost-check -vp --vhost-probe -vpw --vhost-probe-wordlist)
collector_options+=(-w --watch -wc --webapp-crawler -wcp --webapp-common-ports -wd --webapp-discovery -we --webapp-enum)
collector_options+=(-wld --webapp-long-detection -ws --webapp-scan -wsd --webapp-short-detection -ww --webapp-wordlists -wxc --webapp-xss-confirm)
collector_shutdown_scopes=(recon url report mcp domain-list all)
collector_docker_image_subcommands=(update build-only pull create rm remove)
collector_option_in(){
    local needle="$1" _option
    shift
    for _option in "$@"; do
        [[ "${_option}" == "${needle}" ]] && return 0
    done
    return 1
}

collector_option_takes_value() {
    case "$1" in
        -d|--domain|-dd|--delete-domains|-dl|--domain-list|-ed|--exclude-domains|-el|--exclude-domain-list|-l|--limit-urls|-p|--proxy|-s|--subdomain-brute|-u|--url|-vpw|--vhost-probe-wordlist|-ww|--webapp-wordlists)
            return 0 ;;
    esac
    return 1
}

collector_option_skip_replay() {
    case "$1" in
        -d|--domain|-dd|--delete-domains|-dl|--domain-list|-ed|--exclude-domains|-el|--exclude-domain-list|-u|--url|-dr|--dry-run|-md|--mcp-down|-mu|--mcp-up|-rd|--report-down|-ru|--report-up|-sd|--shutdown|-w|--watch)
            return 0 ;;
    esac
    return 1
}

collector_target_scope() {
    case "$1" in
        -d|--domain)       printf '%s' "recon" ;;
        -dl|--domain-list) printf '%s' "domain-list" ;;
        -u|--url)          printf '%s' "url" ;;
        *) return 1 ;;
    esac
}

# Validates a domain/hostname string before it is interpolated into URLs
# and filesystem paths. Allows: letters, digits, hyphen, underscore, dot.
# Rejects path separators, shell metacharacters, whitespace, schemes, etc.
# Returns 0 on valid, 1 on invalid (and prints to stderr).
validate_domain(){
    local candidate="$1"
    if [[ -z "${candidate}" ]]; then
        echo -e "Empty domain is not allowed." >&2
        return 1
    fi
    if [[ ${#candidate} -gt 253 ]]; then
        echo -e "Domain is too long (>253 chars): ${candidate}" >&2
        return 1
    fi
    if ! [[ "${candidate}" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$ ]]; then
        echo -e "Invalid domain format: ${yellow}${candidate}${reset}" >&2
        return 1
    fi
    return 0
}

check_argument(){
    local argument=$2
    if [[ -z "${argument}" ]]; then
        echo -e "The argument of ${yellow}\"$1\"${reset} it can not be ${red}\"empty\"${reset} or you forgot to inform it, please, ${yellow}specify a valid one${reset}.\n"
        usage
    elif collector_option_in "${argument}" "${collector_options[@]}"; then
        echo -e "The argument of ${yellow}\"$1\"${reset} it can not be ${red}\"$2\"${reset}, please, ${yellow}specify a valid one${reset}.\n"
        usage
    fi
}

menu(){
    args_count="$#"   # GLOBAL — lido por check_parameter_dependency() em check_execution.sh
    # recon_replay_args — GLOBAL array, item 3.5's --watch daemon replay
    # input: every recon-SHAPING flag (and its value, for the ones that
    # take one), excluding target-selection (-d/-dl/-u/-ed/-el — a watch
    # cycle always supplies its OWN "-d <domain>" fresh, from the
    # targets table, never a stale persisted one — replaying -dl here
    # would also collide with check_execution()'s "only ONE of -d/-dl/-u"
    # rule once -d is added back) and lifecycle/meta flags that must
    # never be replayed (-ru/-mu/-sd/-dr/-w itself). A plain token-match
    # skip isn't enough: several excluded flags (-d, -dl, -u, -ed, -el)
    # take a following value token that has to be dropped WITH them, or
    # that value (a domain, a path, a URL) would leak into the replay
    # array as if it were its own flag. Walk by index, mirroring which
    # flags below consume one extra token via `shift 2` vs `shift 1`, so
    # dropping a flag drops exactly the tokens menu() itself would have
    # consumed for it — not threaded into the real parsing loop below
    # (that would mean annotating 15+ branches and risking missing one);
    # this pre-pass only has to agree with menu() on each flag's ARITY,
    # not duplicate its validation. See _collector_watch_loop (collector)
    # for how this gets replayed — always via array-expansion into a
    # real subprocess argv, never `eval`/`sh -c` over a persisted string.
    recon_replay_args=()
    local -a _menu_args=("$@")
    local _i=0 _tok
    while [[ "${_i}" -lt "${#_menu_args[@]}" ]]; do
        _tok="${_menu_args[${_i}]}"
        if collector_option_skip_replay "${_tok}"; then
            # Drop the flag alone (lifecycle/meta) or with its value
            # (target-selection) — never replayed by --watch.
            if collector_option_takes_value "${_tok}"; then
                ((_i += 2))
            else
                ((_i += 1))
            fi
        elif collector_option_takes_value "${_tok}"; then
            recon_replay_args+=("${_tok}" "${_menu_args[$((_i + 1))]}")
            ((_i += 2))
        else
            recon_replay_args+=("${_tok}")
            ((_i += 1))
        fi
    done
    while [ $# -ne 0 ]; do
        # The option registry is authoritative for what exists.
        if ! collector_option_in "$1" "${collector_options[@]}"; then
            echo -e "You are specifying the parameter ${yellow}$1${reset}, which is invalid.\n"
            usage
        fi
        case $1 in
            -d|--domain)
                check_argument "$1" "$2"
                if ! validate_domain "$2"; then
                    usage
                fi
                domain="$2"
                domain_check="yes"
                [[ -n "${domain}" && "${domain_check}" == "yes" ]] && directory_structure="domain"
                shift 2
                ;;
            -dd|--delete-domains)
                check_argument "$1" "$2"
                IFS="," read -ra _dd_parts <<< "$2"
                local _dd
                for _dd in "${_dd_parts[@]}"; do
                    _dd="${_dd//[[:space:]]/}"
                    if [[ -z "${_dd}" ]]; then
                        echo -e "Empty domain in ${yellow}\"$1\"${reset} value — use comma-separated domains.\n"
                        usage
                    fi
                    if ! validate_domain "${_dd}"; then
                        usage
                    fi
                    delete_domains+=("${_dd}")
                done
                delete_domains_check="yes"
                delete_domains_tokens=$((delete_domains_tokens + 2))
                shift 2
                ;;
            -dh|--dns-history)
                # Per-domain DNS history module (functions/dns_history.sh).
                # Standalone (cron) or combined with --recon; only with
                # -d|--domain (conflict rules in functions/check_execution.sh).
                dnshistory_check="yes"
                shift
                ;;
            -dl|--domain-list)
                check_argument "$1" "$2"
                if [ -s "$2" ]; then
                    domain_list=$2
                    domainlist_check="yes"
                    directory_structure="domain"
                    shift 2
                else
                    echo -e "Please provide a valid file with domains.\n"
                    usage
                fi
                ;;
            -ed|--exclude-domains)
                check_argument "$1" "$2"
                IFS="," read -ra ed_parts <<< "$2"
                excluded_domains+=("${ed_parts[@]}")
                excludedomain_check="yes"
                shift 2
                ;;
            -el|--exclude-domain-list)
                check_argument "$1" "$2"
                if [ -s "$2" ]; then
                    excludedomain_list="$2"
                    excludedomainlist_check="yes"
                else
                    echo -e "Please provide a valid file with domains to exclude them.\n"
                    usage
                fi
                shift 2
                ;;
            -h|--help)
                usage
                ;;
            -fs|--fdns-snapshot)
                # Per-domain FDNS snapshot module (functions/fdns_snapshot.sh).
                # Standalone (cron) or combined with --recon; only with
                # -d|--domain (conflict rules in functions/check_execution.sh).
                fdnssnapshot_check="yes"
                shift
                ;;
            -l|--limit-urls)
                check_argument "$1" "$2"
                if [[ -n "$2" && "$2" =~ ^-?[0-9]+$ ]]; then
                    limit_urls="$2"
                    limiturls_check="yes"
                    shift 2
                else
                    echo -e "Specify the total number of URLs you want to test!\n"
                    usage
                fi
                ;;
            -p|--proxy)
                check_argument "$1" "$2"
                use_proxy="yes"
                proxy_ip="$(echo "$2" | sed -E 's/^\s*.*:\/\///g')"
                shift 2
                ;;
            -r|--recon)
                recon_check="yes"
                shift
                ;;
            -vc|--vhost-check)
                vhost_check_check="yes"
                shift
                ;;
            -vp|--vhost-probe)
                vhost_probe_check="yes"
                shift
                ;;
            -vpw|--vhost-probe-wordlist)
                check_argument "$1" "$2"
                if [[ -s "$2" ]]; then
                    # Scalar, not an array (unlike -ww/-s) — vhost_probe reads
                    # a single wordlist, so one file in, one file used.
                    collector_vhost_probe_words="$2"
                    shift 2
                else
                    # Same host-vs-container pitfall as --webapp-wordlists:
                    # the -s test runs inside the container, so a plain
                    # host path (~/foo.txt) or an unmounted path looks
                    # missing here even though it exists on the host.
                    echo -e "${yellow}${2}${reset} is not a valid file ${red}inside the container${reset}."
                    echo -e "  hint: the path you passed is resolved inside the container, not on the host."
                    echo -e "  Place the wordlist under ${yellow}\${WORDLISTS_DIR}${reset} on the host"
                    echo -e "  (default: ${yellow}<root>/wordlists${reset}, mounted at ${yellow}/opt/collector/wordlists${reset}),"
                    echo -e "  then pass: ${yellow}--vhost-probe-wordlist /opt/collector/wordlists/${2##*/}${reset}"
                    echo -e "  Or set ${yellow}WORDLISTS_DIR=<dir-that-contains-your-file>${reset} when running collector-docker.\n"
                    usage
                fi
                ;;
            -mu|--mcp-up)
                # Requests the collector-mcp.py server. Alone (no target
                # flag), starts it and keeps the process alive — handled
                # early in collector (right after menu) so target/lock/
                # validation blocks are skipped entirely, exec-replacing
                # this shell with collector-mcp.py. Combined with a target
                # flag + --recon, the server comes up in the background
                # after recon finishes (AFTER --report-up's own dashboard,
                # if that was passed too) and collector blocks (holding
                # the container open) until stopped — see
                # _collector_hold_for_mcp_server in collector. Requires
                # collector_mcp_transport="streamable-http" in
                # conf.d/operation.conf — see run_mcp_server in
                # functions/mcp_server.sh for why stdio can't serve this.
                mcp_up_check="yes"
                shift
                ;;
            -ru|--report-up)
                # Requests the web-report dashboard. Alone (no target flag),
                # opens the dashboard against the existing outputs/ directory
                # (read paths open SQLite mode=ro; the only write is the explicit
                # domain delete)
                # without triggering recon — handled early in collector
                # (right after menu) so target/lock/validation blocks are
                # skipped entirely, exec-replacing this shell with gunicorn.
                # Combined with a target flag + --recon, the dashboard comes
                # up in the background after recon finishes and collector
                # blocks (holding the container open) until stopped — see
                # _collector_hold_for_dashboard in collector.
                report_up_check="yes"
                shift
                ;;
            -s|--subdomain-brute)
                check_argument "$1" "$2"
                IFS="," read -ra sb_parts <<< "$2"
                local dw
                for dw in "${sb_parts[@]}"; do
                    if [[ -s "${dw}" ]]; then
                        # Append the split element (a single path), not the
                        # raw comma-joined $2. Previous code (`+=("$2")`)
                        # stored the literal "/a.txt,/b.txt" as one array
                        # element (report B-07).
                        dns_wordlists+=("${dw}")
                    else
                        # Same host-vs-container pitfall as --webapp-wordlists:
                        # the -s test runs inside the container, so a plain
                        # host path (~/foo.txt) or an unmounted path looks
                        # missing here even though it exists on the host.
                        echo -e "${yellow}${dw}${reset} is not a valid file ${red}inside the container${reset}."
                        echo -e "  hint: the path you passed is resolved inside the container, not on the host."
                        echo -e "  Place the wordlist under ${yellow}\${WORDLISTS_DIR}${reset} on the host"
                        echo -e "  (default: ${yellow}<root>/wordlists${reset}, mounted at ${yellow}/opt/collector/wordlists${reset}),"
                        echo -e "  then pass: ${yellow}--subdomain-brute /opt/collector/wordlists/${dw##*/}${reset}"
                        echo -e "  Or set ${yellow}WORDLISTS_DIR=<dir-that-contains-your-file>${reset} when running collector-docker.\n"
                        usage
                    fi
                done
                subdomainbrute_check="yes"
                shift 2
                ;;
            -sd|--shutdown)
                # Unconditionally tears down this container — web-report
                # and/or the MCP server, whichever (if any) are running.
                # Replaces the old --report-down/--mcp-down split: there's
                # no cirurgical "stop just one service" mode anymore, this
                # always calls both stop_* functions (see collector, where
                # shutdown_check is handled — they're no-ops when their
                # service isn't running). Also handled early in collector;
                # no target needed.
                shutdown_check="yes"
                shift
                ;;
            -rd|--report-down)
                # Internal-only, undocumented in --help: stops ONLY the
                # web-report dashboard (stop_web_report), leaving the MCP
                # server (if also running in this same container) alone.
                # Reintroduced solely so collector-docker's host-side
                # `--shutdown report` scope can reach it via `docker exec
                # <container> /opt/collector/collector --report-down`
                # without tearing down the whole container the way
                # -sd|--shutdown does — there's no reason for an operator
                # to type this directly, so it's deliberately left out of
                # usage()'s listed options. Same "must be used alone" rule
                # as -sd|--shutdown, enforced in collector.
                report_down_check="yes"
                shift
                ;;
            -md|--mcp-down)
                # Internal-only, undocumented in --help: stops ONLY the MCP
                # server (stop_mcp_server), leaving the web-report dashboard
                # (if also running in this same container) alone. Same
                # rationale and "must be used alone" rule as
                # -rd|--report-down above — reachable only via
                # collector-docker's host-side `--shutdown mcp` scope
                # through `docker exec <container> /opt/collector/collector
                # --mcp-down`.
                mcp_down_check="yes"
                shift
                ;;
            -u|--url)
                check_argument "$1" "$2"
                url_verify="$2"
                url_check="yes"
                [[ -n "${url_verify}" && "${url_check}" == "yes" ]] && directory_structure="url"
                url_domain=$(echo "${url_verify}" | sed -E 's|^https?://||' | awk -F'[/:#?]' '{print $1}')
                shift 2
                ;;
            -wc|--webapp-crawler)
                webapp_crawler_check="yes"
                shift
                ;;
            -wd|--webapp-discovery)
                webapp_discovery_check="yes"
                shift
                ;;
            -we|--webapp-enum)
                webapp_enum_check=yes
                shift
                ;;
            -ws|--webapp-scan)
                webapp_scan_check="yes"
                shift
                ;;
            -wxc|--webapp-xss-confirm)
                webapp_xss_confirm_check="yes"
                shift
                ;;
            -wcp|--webapp-common-ports)
                webapp_port_detect=("${webapp_http_ports[@]}" "${webapp_tls_ports[@]}")
                shift
                ;;
            -wld|--webapp-long-detection)
                webapp_port_detect=("${webapp_http_ports[@]}" "${webapp_tls_ports[@]}" "${webapp_multiple_ports[@]}")
                shift
                ;;
            -wsd|--webapp-short-detection)
                webapp_port_detect=("${webapp_http_ports[@]}")
                shift
                ;;
            -ww|--webapp-wordlists)
                check_argument "$1" "$2"
                IFS="," read -ra ww_parts <<< "$2"
                local ww
                for ww in "${ww_parts[@]}"; do
                    if [[ -s "${ww}" ]]; then
                        # Append the split element (single path), not $2
                        # (same bug as -s/--subdomain-brute — report B-07).
                        webapp_wordlists+=("${ww}")
                    else
                        # The path is resolved INSIDE the container. When
                        # the operator passes a host path (e.g. ~/my.txt)
                        # or a plain filename without staging the file
                        # under the wordlists mount, the -s test fails
                        # here even though the file exists on the host.
                        # The old error ('is not a valid file, please
                        # enter a valid one') gave no hint about that
                        # host-vs-container distinction — the new message
                        # spells it out and shows how to fix it.
                        echo -e "${yellow}${ww}${reset} is not a valid file ${red}inside the container${reset}."
                        echo -e "  hint: the path you passed is resolved inside the container, not on the host."
                        echo -e "  Place the wordlist under ${yellow}\${WORDLISTS_DIR}${reset} on the host"
                        echo -e "  (default: ${yellow}<root>/wordlists${reset}, mounted at ${yellow}/opt/collector/wordlists${reset}),"
                        echo -e "  then pass: ${yellow}--webapp-wordlists /opt/collector/wordlists/${ww##*/}${reset}"
                        echo -e "  Or set ${yellow}WORDLISTS_DIR=<dir-that-contains-your-file>${reset} when running collector-docker.\n"
                        usage
                    fi
                done
                shift 2
                ;;
            -dr|--dry-run)
                dry_run_check="yes"
                shift
                ;;
            -w|--watch)
                # Pairs with -ru|--report-up (enforced in
                # check_parameter_conflicts, check_execution.sh): once the
                # dashboard container is up, periodically re-run recon for
                # every already-known target (functions/db_usage.sh
                # persists each one's recon_replay_args into
                # targets.last_recon_args) instead of requiring the
                # operator to re-invoke collector-docker every cycle. See
                # _collector_watch_loop in collector.
                watch_check="yes"
                shift
                ;;
            *)
                echo -e "You are specifying the parameter ${yellow}$1${reset}, which is invalid.\n"
                usage
                break
        esac
    done
}
