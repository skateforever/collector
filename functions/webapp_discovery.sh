#!/bin/bash
###############################################################################
# This function will try to idenfiy any web application running on subdomain  #
#                                                                             #
# This file is an essential part of collector's execution!                    #
# And is responsible to get the functions:                                    #
#                                                                             #
#   * webapp_alive                                                            #
#   * webapp_risky_content_scan                                              #
#   * webapp_exposure_scan                                                   #
#   * webapp_security_headers_scan                                           #
#   * webapp_cors_scan                                                       #
#   * webapp_http_methods_scan                                               #
#   * aquatone_screeshot                                                      #
#                                                                             #
# get_user_agent moved to functions/utils.sh — it's a generic HTTP helper     #
# used by ~50 files across sources/, scans/ and functions/, not something     #
# specific to web application discovery.                                     #
#                                                                             #
###############################################################################

webapp_alive(){
    local target="$1"
    local alive_file="$2"
    local subdomain port url line http_status_code https_status_code user_agent batch
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Initializing the web application discovery..."
    echo -e "\t\t    ${red}Warning:${reset} It can take a long time to execute the this discovery function!"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Testing subdomains to know if it has a web application... "
    echo -e "\n" >> "${log_execution_file}"
    if [ -s "${alive_file}" ]; then

        # Build explicit proxy arg arrays. The previous approach of `alias curl=`
        # / `alias httpx=` was a no-op: bash does not expand aliases in
        # non-interactive scripts (and `shopt -s expand_aliases` is never set),
        # so --proxy was silently dropped from every call below (report B-04).
        local -a curl_proxy_args=() httpx_proxy_args=()
        if [ -n "${use_proxy}" ] && [ "${use_proxy}" == "yes" ]; then
            curl_proxy_args=(--proxy "${proxy_ip}")
            httpx_proxy_args=(-http-proxy "${proxy_ip}")
        fi

        while IFS= read -r subdomain; do
            [[ -z "${subdomain}" ]] && continue
            user_agent="$(get_user_agent)"
            local batch=0
            for port in "${webapp_port_detect[@]}"; do
                (
                    # Per-worker unique temp file — $BASHPID, not $$:
                    # confirmed live that $$ stays the TOP-LEVEL script's
                    # PID inside a `(...)&` subshell (bash never rebinds
                    # it there), so every single worker across every
                    # subdomain/port/protocol in this whole function call
                    # was writing to the exact same "unique" filename the
                    # comment claimed. Appends happened to survive that in
                    # testing (O_APPEND is safe enough at this concurrency
                    # for individual lines), but it's not the isolated
                    # per-worker file the code was designed around.
                    local worker_tmp="${tmp_dir}/webapp_urls_${BASHPID}.tmp"

                    echo "curl ${curl_options_fast[*]} ${curl_proxy_args[*]} -H \"User-agent: ${user_agent}\" -L -w \"%{response_code}\n\" \"http://${subdomain}:${port}\" -o /dev/null" >> "${log_execution_file}"
                    http_status_code=$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" -H "User-agent: ${user_agent}" -L -w "%{response_code}\n" "http://${subdomain}:${port}" -o /dev/null 2>> "${log_execution_file}")
                    local http_curl_exit=$?

                    # Only add if curl succeeded (exit 0) AND HTTP status is valid
                    if [[ "${http_curl_exit}" -eq 0 ]] && [[ "${http_status_code}" =~ ^[1-5][0-9]{2}$ ]]; then
                        echo "http://${subdomain}:${port}" >> "${worker_tmp}"
                    elif [[ "${http_curl_exit}" -ne 0 ]]; then
                        echo "curl failed for http://${subdomain}:${port} (exit code: ${http_curl_exit})" >> "${log_execution_file}"
                    fi

                    echo "curl ${curl_options_fast[*]} ${curl_proxy_args[*]} -H \"User-agent: ${user_agent}\" -L -w \"%{response_code}\n\" \"https://${subdomain}:${port}\" -o /dev/null" >> "${log_execution_file}"
                    https_status_code=$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" -H "User-agent: ${user_agent}" -L -w "%{response_code}\n" "https://${subdomain}:${port}" -o /dev/null 2>> "${log_execution_file}")
                    local https_curl_exit=$?

                    # Only add if curl succeeded (exit 0) AND HTTP status is valid
                    if [[ "${https_curl_exit}" -eq 0 ]] && [[ "${https_status_code}" =~ ^[1-5][0-9]{2}$ ]]; then
                        echo "https://${subdomain}:${port}" >> "${worker_tmp}"
                    elif [[ "${https_curl_exit}" -ne 0 ]]; then
                        echo "curl failed for https://${subdomain}:${port} (exit code: ${https_curl_exit})" >> "${log_execution_file}"
                    fi
                ) &
                ((batch += 1))
                if [[ "${batch}" -ge 20 ]]; then
                    wait 2>/dev/null
                    batch=0
                fi
            done
            wait 2>/dev/null
        done < "${report_dir}/domains_alive.txt"

        # Merge seguro: todos os workers terminaram, agora consolidar
        cat "${tmp_dir}"/webapp_urls_*.tmp 2>/dev/null | sort -u > "${tmp_dir}/webapp_urls.tmp"
        rm -f "${tmp_dir}"/webapp_urls_*.tmp

        echo "httpx "${httpx_options[@]}" ${httpx_proxy_args[*]} -p $(echo "${webapp_port_detect[@]}" | sed 's/ /,/g') -l ${report_dir}/domains_alive.txt >> ${tmp_dir}/webapp_urls.tmp" >> "${log_execution_file}"
        httpx "${httpx_options[@]}" "${httpx_proxy_args[@]}" -p $(echo "${webapp_port_detect[@]}" | sed 's/ /,/g') -l "${report_dir}/domains_alive.txt" >> "${tmp_dir}/webapp_urls.tmp" 2>> "${log_execution_file}"
        sleep 1

        if [ -s "${tmp_dir}/webapp_urls.tmp" ]; then
            :
            # echo "Done!"
        else
            # echo "Fail!"
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Something got wrong while checking the status of URLs!"
            echo -e "Something got wrong while checking the status of URLs!" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
            message "${target}" failed
            exit 1
        fi

        if [[ -s "${tmp_dir}/webapp_urls.tmp" ]]; then
            # item 1.13: this loop already tested every URL against
            # webapp_waf_regex to decide whether to exclude it from
            # webapp_urls.txt (avoids pointing active scanners at a host
            # that will just block most requests) — but the positive WAF
            # signal itself used to be discarded right after that
            # decision. Record it instead of just filtering on it.
            : > "${report_dir}/webapp_waf_detected.txt"
            while IFS= read -r url; do
                [[ -z "${url}" ]] && continue
                user_agent="$(get_user_agent)"
                if curl "${curl_options[@]}" "${curl_proxy_args[@]}" -H "User-agent: ${user_agent}" "${url}" 2>/dev/null | grep -qiE "${webapp_waf_regex}"; then
                    echo -e "${url}\tWAF detected" >> "${report_dir}/webapp_waf_detected.txt"
                else
                    echo "${url}"
                fi
            done < <(sort -u "${tmp_dir}/webapp_urls.tmp") > "${report_dir}/webapp_urls.txt"
            sed -i -E 's|^(http://.+):80$|\1|; s|^(https://.+):443$|\1|' "${report_dir}/webapp_urls.txt"
            sort -u -o "${report_dir}/webapp_urls.txt" "${report_dir}/webapp_urls.txt"
            [[ -s "${report_dir}/webapp_waf_detected.txt" ]] && sort -u -o "${report_dir}/webapp_waf_detected.txt" "${report_dir}/webapp_waf_detected.txt"
        fi

        # No unalias needed: we no longer create aliases.

        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Separating infrastructure from web application... "
        if [ -s "${report_dir}/webapp_urls.txt" ]; then
            if cp "${report_dir}/domains_alive.txt" "${report_dir}/domains_infrastructure.txt"; then
                while IFS= read -r line; do
                    subdomain=$(echo "${line}" | sed -e "s/http:\/\///" -e "s/https:\/\///" | awk -F":" '{print $1}' | awk -F"/" '{print $1}')
                    if grep -q "${subdomain}" "${report_dir}/domains_infrastructure.txt" 2>> "${log_execution_file}" ; then
                        sed -i "/^${subdomain}$/d" "${report_dir}/domains_infrastructure.txt"
                    else
                        continue
                    fi
                    unset subdomain
                done < "${report_dir}/webapp_urls.txt"
                # echo "Done!"
            else
                # echo "Fail!"
                echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Could not create file for infrastructure domains, something went wrong."
                echo -e "Could not create file for infrastructure domains, something went wrong." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
                message "${target}" failed
                exit 1
            fi
        else
            # echo "Fail!"
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} We probably didn't have any webapp application, something is wrong!"
            echo -e "We probably didn't have any webapp application, something is wrong!" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
            message "${target}" failed
            exit 1
        fi

        if [ -f "${report_dir}/webapp_urls.txt" ] && [ -f "${report_dir}/domains_infrastructure.txt" ]; then
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Probably we have: "
            echo -e "\t\t      * $(awk '{print $1}' "${report_dir}/webapp_urls.txt" | sed -e 's/^http.*\/\/// ; s/:.*$//' | awk -F'/' '{print $1}' | sort -u | wc -l) Web Applications URL(s)."
            echo -e "\t\t      * $(wc -l "${report_dir}/domains_infrastructure.txt" | awk '{print $1}') Infrastructure domain(s)."
            echo -e "Probably we have: \n \
                \t* $(awk '{print $1}' "${report_dir}/webapp_urls.txt" | sed -e 's/^http.*\/\/// ; s/:.*$//' | awk -F'/' '{print $1}' | sort -u | wc -l) Web Applications URL(s).\n \
                \t* $(wc -l "${report_dir}/domains_infrastructure.txt" | awk '{print $1}') Infrastructure domain(s)." \
                | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        fi
    else
        # echo "Fail!"
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} The ${report_dir}/domains_alive.txt does not exist or is empty."
        echo -e "The ${report_dir}/domains_alive.txt does not exist or is empty." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        message "${target}" failed
        exit 1
    fi
}

# webapp_risky_content_scan — scans the HTTP response BODY of each alive
# URL for generic risk signals (exposed stack traces, debug mode on,
# verbose framework errors, directory listings) — item 0.5.3. Different
# corpus from scan_js_secrets/scan_js_params (downloaded JS files): this
# greps the live response body itself, so it needs its own request loop
# rather than reusing those. Lives here, not scans/js_scans.sh, because it
# shares webapp_alive's "loop over alive URLs with curl" shape, not the
# JS-corpus-scanning shape.
webapp_risky_content_scan(){
    local target="$1"
    local urls_file="$2"
    local url response_file
    local -a curl_proxy_args=()
    [[ -n "${use_proxy}" && "${use_proxy}" == "yes" ]] && curl_proxy_args=(--proxy "${proxy_ip}")

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Scanning response bodies for risky content patterns... "
    if [[ ! -s "${urls_file}" ]]; then
        log_source_error "webapp_risky_content_scan" "input file missing or empty: ${urls_file}"
        return 1
    fi
    if [[ ! -s "${collector_risky_patterns}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Risky content: pattern file missing → ${collector_risky_patterns}"
        log_source_error "webapp_risky_content_scan" "pattern file missing: ${collector_risky_patterns}"
        return 1
    fi

    : > "${report_dir}/webapp_risky_content.txt"
    while IFS= read -r url; do
        [[ -z "${url}" ]] && continue
        response_file="$(mktemp -t collector_risky.XXXXXX)"
        echo "curl ${curl_options[*]} ${curl_proxy_args[*]} -o ${response_file} \"${url}\"" >> "${log_execution_file}"
        if ! curl "${curl_options[@]}" "${curl_proxy_args[@]}" -o "${response_file}" "${url}" 2>>"${log_execution_file}"; then
            log_source_error "webapp_risky_content_scan" "curl failed for ${url}"
            rm -f "${response_file}"
            continue
        fi
        grep -Eof <(grep -v '^#' "${collector_risky_patterns}" | grep -v '^$' | cut -d'|' -f2) "${response_file}" 2>/dev/null \
            | sed "s|^|${url}\t|" >> "${report_dir}/webapp_risky_content.txt"
        rm -f "${response_file}"
    done < "${urls_file}"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Risky content scan done → ${report_dir}/webapp_risky_content.txt"
}

# webapp_exposure_scan — given domains_alive.txt (bare hostnames, same
# input webapp_alive itself consumes) and a <path|regex|service|severity>
# fingerprint file, requests https://<host><path> for every (host, path)
# pair and flags a hit on an empty regex + HTTP 200 (status-only check,
# e.g. a security.txt simply existing) or a regex match in the response
# body (signature check). Written narrowly for item 2.5 (SaaS
# misconfiguration fingerprints) and 2.6 (AEM, as more fingerprint lines
# in the same file) — it does NOT implement item 1.1's full scope yet (no
# generic exposure-paths wordlist, no GraphQL introspection helper, no
# .env/.git/Dockerfile checks). A future session implementing 1.1 can
# extend this same function with that broader wordlist; this first
# version only needs to satisfy the saas-fingerprints use case, so every
# fingerprint row's path must be a literal URL path (leading /), not a
# bare domain like "api.slack.com/apps" — that shape doesn't fit this
# function's per-host-path model and was dropped from saas-fingerprints.txt.
webapp_exposure_scan(){
    local target="$1"
    local alive_file="$2"
    local patterns_file="$3"
    local host path regex service severity url status body match
    local -a curl_proxy_args=()
    [[ -n "${use_proxy}" && "${use_proxy}" == "yes" ]] && curl_proxy_args=(--proxy "${proxy_ip}")

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Probing for SaaS misconfiguration fingerprints... "
    if [[ ! -s "${alive_file}" ]]; then
        log_source_error "webapp_exposure_scan" "input file missing or empty: ${alive_file}"
        return 1
    fi
    if [[ ! -s "${patterns_file}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} SaaS misconfig: pattern file missing → ${patterns_file}"
        log_source_error "webapp_exposure_scan" "pattern file missing: ${patterns_file}"
        return 1
    fi

    : > "${report_dir}/webapp_saas_misconfig.txt"
    while IFS= read -r host; do
        [[ -z "${host}" ]] && continue
        while IFS='|' read -r path regex service severity; do
            [[ -z "${path}" || "${path}" =~ ^[[:space:]]*# ]] && continue
            url="https://${host}${path}"
            echo "curl ${curl_options_fast[*]} ${curl_proxy_args[*]} \"${url}\"" >> "${log_execution_file}"
            if [[ -z "${regex}" ]]; then
                status="$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" -o /dev/null -w '%{http_code}' "${url}" 2>>"${log_execution_file}")"
                [[ "${status}" == "200" ]] && echo -e "${url}\t${service}\t${severity}\tHTTP ${status}" >> "${report_dir}/webapp_saas_misconfig.txt"
            else
                body="$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" "${url}" 2>>"${log_execution_file}")"
                match="$(echo "${body}" | grep -Eo "${regex}" | head -1)"
                [[ -n "${match}" ]] && echo -e "${url}\t${service}\t${severity}\t${match}" >> "${report_dir}/webapp_saas_misconfig.txt"
            fi
        done < "${patterns_file}"
    done < "${alive_file}"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} SaaS misconfiguration scan done → ${report_dir}/webapp_saas_misconfig.txt"
}

# webapp_security_headers_scan — item 1.9. Checks 4 commonly-missing
# security response headers (HSTS, CSP, X-Frame-Options,
# X-Content-Type-Options) per alive host. A missing header is a
# legitimate, common finding (not an error); only a genuine connection
# failure goes through log_source_error().
webapp_security_headers_scan(){
    local target="$1"
    local alive_file="$2"
    local host url headers missing
    local -a curl_proxy_args=()
    [[ -n "${use_proxy}" && "${use_proxy}" == "yes" ]] && curl_proxy_args=(--proxy "${proxy_ip}")

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Checking security headers... "
    if [[ ! -s "${alive_file}" ]]; then
        log_source_error "webapp_security_headers_scan" "input file missing or empty: ${alive_file}"
        return 1
    fi

    : > "${report_dir}/webapp_security_headers.txt"
    while IFS= read -r host; do
        [[ -z "${host}" ]] && continue
        url="https://${host}"
        echo "curl ${curl_options_fast[*]} ${curl_proxy_args[*]} -I \"${url}\"" >> "${log_execution_file}"
        if ! headers="$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" -I "${url}" 2>>"${log_execution_file}")"; then
            log_source_error "webapp_security_headers_scan" "curl failed for ${url}"
            continue
        fi
        missing=""
        echo "${headers}" | grep -qi "strict-transport-security" || missing+="HSTS,"
        echo "${headers}" | grep -qi "content-security-policy"    || missing+="CSP,"
        echo "${headers}" | grep -qi "x-frame-options"            || missing+="X-Frame-Options,"
        echo "${headers}" | grep -qi "x-content-type-options"     || missing+="X-Content-Type-Options,"
        [[ -n "${missing}" ]] && echo -e "${url}\t${missing%,}" >> "${report_dir}/webapp_security_headers.txt"
    done < "${alive_file}"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Security headers scan done → ${report_dir}/webapp_security_headers.txt"
}

# webapp_cors_scan — item 1.11. Sends a forged Origin header and checks
# whether the response reflects it back in Access-Control-Allow-Origin
# combined with Access-Control-Allow-Credentials: true — the classic
# cross-origin-session-theft CORS misconfiguration.
webapp_cors_scan(){
    local target="$1"
    local alive_file="$2"
    local host url probe_origin headers
    local -a curl_proxy_args=()
    [[ -n "${use_proxy}" && "${use_proxy}" == "yes" ]] && curl_proxy_args=(--proxy "${proxy_ip}")
    probe_origin="https://c0llector-cors-probe.invalid"

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Checking CORS misconfiguration... "
    if [[ ! -s "${alive_file}" ]]; then
        log_source_error "webapp_cors_scan" "input file missing or empty: ${alive_file}"
        return 1
    fi

    : > "${report_dir}/webapp_cors_findings.txt"
    while IFS= read -r host; do
        [[ -z "${host}" ]] && continue
        url="https://${host}"
        echo "curl ${curl_options_fast[*]} ${curl_proxy_args[*]} -I -H \"Origin: ${probe_origin}\" \"${url}\"" >> "${log_execution_file}"
        if ! headers="$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" -I -H "Origin: ${probe_origin}" "${url}" 2>>"${log_execution_file}")"; then
            log_source_error "webapp_cors_scan" "curl failed for ${url}"
            continue
        fi
        if echo "${headers}" | grep -qi "access-control-allow-origin: ${probe_origin}"; then
            if echo "${headers}" | grep -qi "access-control-allow-credentials: *true"; then
                echo -e "${url}\treflects-origin-with-credentials" >> "${report_dir}/webapp_cors_findings.txt"
            else
                echo -e "${url}\treflects-origin" >> "${report_dir}/webapp_cors_findings.txt"
            fi
        fi
    done < "${alive_file}"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} CORS scan done → ${report_dir}/webapp_cors_findings.txt"
}

# webapp_http_methods_scan — item 1.12. OPTIONS reveals which methods a
# host accepts; PUT/DELETE/TRACE enabled without auth is a quick-triage
# finding. An empty Allow header (common — plenty of servers don't
# answer OPTIONS meaningfully) is a normal negative result, not logged
# as an error; only the curl call itself failing is.
webapp_http_methods_scan(){
    local target="$1"
    local alive_file="$2"
    local host url allowed
    local -a curl_proxy_args=()
    [[ -n "${use_proxy}" && "${use_proxy}" == "yes" ]] && curl_proxy_args=(--proxy "${proxy_ip}")

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Checking dangerous HTTP methods... "
    if [[ ! -s "${alive_file}" ]]; then
        log_source_error "webapp_http_methods_scan" "input file missing or empty: ${alive_file}"
        return 1
    fi

    : > "${report_dir}/webapp_dangerous_methods.txt"
    while IFS= read -r host; do
        [[ -z "${host}" ]] && continue
        url="https://${host}"
        echo "curl ${curl_options_fast[*]} ${curl_proxy_args[*]} -X OPTIONS -D - \"${url}\"" >> "${log_execution_file}"
        if ! allowed="$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" -X OPTIONS -o /dev/null -D - "${url}" 2>>"${log_execution_file}")"; then
            log_source_error "webapp_http_methods_scan" "curl failed for ${url}"
            continue
        fi
        allowed="$(echo "${allowed}" | grep -i '^allow:')"
        echo "${allowed}" | grep -qiE 'PUT|DELETE|TRACE' && echo -e "${url}\t${allowed#*: }" >> "${report_dir}/webapp_dangerous_methods.txt"
    done < "${alive_file}"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Dangerous HTTP methods scan done → ${report_dir}/webapp_dangerous_methods.txt"
}

aquatone_screenshot(){
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Starting aquatone screenshot... "
    local target="$1"
    local urls_file="$2"
    if [ -s "${urls_file}" ]; then
        if [ ! -d "${aquatone_files_dir}" ]; then
            if mkdir -p "${aquatone_files_dir}" ; then
                echo "aquatone -chrome-path ${chromium_bin} -out ${aquatone_files_dir} -threads ${aquatone_threads} < ${urls_file}" >> "${log_execution_file}"
                aquatone -chrome-path "${chromium_bin}" -out "${aquatone_files_dir}" -threads "${aquatone_threads}" < "${urls_file}" >> "${aquatone_log}" 2>> "${log_execution_file}"
                # echo "Done!"
            else
                # echo "Fail!"
                echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Something got wrong, wasnt possible create directory ${aquatone_files_dir}."
                echo -e "Something got wrong, wasnt possible create directory ${aquatone_files_dir}.\n\tPlease, look what got wrong and run the script again. Stopping the script!" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
                message "${target}" failed
                exit 1
            fi
        else
            echo "aquatone -chrome-path ${chromium_bin} -out ${aquatone_files_dir} -threads ${aquatone_threads} < ${urls_file}" >> "${log_execution_file}"
            aquatone -chrome-path "${chromium_bin}" -out "${aquatone_files_dir}" -threads "${aquatone_threads}" < "${urls_file}" >> "${aquatone_log}" 2>> "${log_execution_file}"
            # echo "Done!"
        fi
    else
        # echo "Fail!"
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Make sure the ${urls_file} exist and isn't empty."
        echo -e "Make sure the ${urls_file} exist and isn't empty." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        message "${target}" failed
        exit 1
    fi
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Finish aquatone screenshot!"
    echo -e "Finish aquatone screenshot!" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
}
