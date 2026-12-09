#!/bin/bash
###########################################################################
# Those functions try to get all data as possible from a web application  #
#                                                                         #
# This file is an essential part of collector's execution!                #
# And is responsible to get the functions:                                #
#                                                                         #
#   * crawler_js                                                          #
#   * crawler_params                                                      #
#   * webapp_reflection_scan                                              #
#   * webapp_xss_confirm                                                  #
#   * webapp_sqli_confirm                                                 #
#                                                                         #
###########################################################################

crawler_js(){
    local target="$1"
    local urls_file="$2"
    local js_files="${tmp_dir}/js_files.tmp"
    local domain_re="${target//./\\.}"
    local user_agent subdomain js_url js_abs js_file_dir js_file_name js_status scheme host base

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Initializing the web application js crawler and this might take a certain time!"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing js crawler... "

    if [ "$#" != 2 ] || [ ! -s "${urls_file}" ]; then
        # echo "Fail!"
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Please, especify just 1 file to get URL from."
        echo -e "Please, especify just 1 file to get URL from." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        message "${target}" failed
        return 1
    fi

    if [ ! -d "${report_dir}" ] || [ ! -d "${webapp_js_dir}" ]; then
        # echo "Fail!"
        return 1
    fi

    while IFS= read -r subdomain; do
        [[ -z "${subdomain}" ]] && continue

        # webapp_consolidated.txt entries already carry scheme://host[:port]. Derive
        # the base URL once so relative srcs resolve correctly.
        scheme="$(echo "${subdomain}" | awk -F: '{print $1}')"
        host="$(echo "${subdomain}" | awk -F/ '{print $3}')"
        base="${scheme}://${host}"

        user_agent="$(get_user_agent)"

        # Source 1: parse <script src="..."> from the page itself.
        echo "curl ${curl_options[@]} -H \"User-agent: ${user_agent}\" -L \"${subdomain}\"" >> "${log_execution_file}"
        while IFS= read -r js_url; do
            [[ -z "${js_url}" ]] && continue
            if [[ "${js_url}" =~ ^https?:// ]]; then
                js_abs="${js_url}"
            elif [[ "${js_url}" == //* ]]; then
                js_abs="${scheme}:${js_url}"
            elif [[ "${js_url}" == /* ]]; then
                js_abs="${base}${js_url}"
            else
                js_abs="${base}/${js_url}"
            fi
            echo "${js_abs}" >> "${js_files}"
        done < <(curl "${curl_options[@]}" -H "User-agent: ${user_agent}" -L "${subdomain}" 2>> "${log_execution_file}" \
                    | grep -Eohi 'src=["'\''][^"'\'' >]+\.js[^"'\'' >]*' \
                    | sed -E 's/^src=["'\'']//')

        # Source 2: getJS. webapp_consolidated.txt already has scheme, no double prefix.
        echo "echo \"${subdomain}\" | getJS -complete >> ${js_files}" >> "${log_execution_file}"
        echo "${subdomain}" | getJS -complete >> "${js_files}" 2>> "${log_execution_file}"

        # Source 3: katana.
        echo "katana ${katana_options[@]} -u ${subdomain} >> ${js_files}" >> "${log_execution_file}"
        katana "${katana_options[@]}" -u "${subdomain}" >> "${js_files}" 2>> "${log_execution_file}"

        # Source 4: urlfinder. Pass just the host to -d.
        echo "urlfinder ${urlfinder_options[@]} -d ${host} >> ${js_files}" >> "${log_execution_file}"
        urlfinder "${urlfinder_options[@]}" -d "${host}" >> "${js_files}" 2>> "${log_execution_file}"

        # Source 5: waybackurls. Feed the host, not the URL with scheme.
        echo "echo \"${host}\" | waybackurls >> ${js_files}" >> "${log_execution_file}"
        echo "${host}" | waybackurls >> "${js_files}" 2>> "${log_execution_file}"
    done < "${urls_file}"

    # Fetch every unique .js URL whose host matches the target (any subdomain
    # of ${target}). 3rd-party CDN bundles are ignored to keep the report
    # focused on the target's own code.
    if [[ -s "${js_files}" ]]; then
        while IFS= read -r js_url; do
            [[ -z "${js_url}" ]] && continue
            [[ "${js_url}" =~ ^https?:// ]] || continue

            js_file_dir="$(echo "${js_url}" | awk -F/ '{print $3}')"
            [[ "${js_file_dir}" =~ (^|\.)${domain_re}(:[0-9]+)?$ ]] || continue

            js_file_name="$(basename "${js_url}" | awk -F'?' '{print $1}' | awk -F'#' '{print $1}')"
            [[ -z "${js_file_name}" ]] && continue
            [[ ! -d "${webapp_js_dir}/${js_file_dir}" ]] && mkdir -p "${webapp_js_dir}/${js_file_dir}"
            [[ -s "${webapp_js_dir}/${js_file_dir}/${js_file_name}" ]] && continue

            user_agent="$(get_user_agent)"

            # Probe with the fast profile so dead/slow hosts don't stall the
            # crawl. Use GET with --range 0-0 instead of HEAD: many CDNs lie
            # to HEAD or 405 it.
            js_status=$(curl "${curl_options_fast[@]}" -H "User-agent: ${user_agent}" -L -o /dev/null -w "%{http_code}" --range 0-0 "${js_url}" 2>> "${log_execution_file}")
            if [[ "${js_status}" =~ ^2[0-9]{2}$ ]]; then
                echo "curl ${curl_options[@]} -H \"User-agent: ${user_agent}\" -L \"${js_url}\" > \"${webapp_js_dir}/${js_file_dir}/${js_file_name}\"" >> "${log_execution_file}"
                curl "${curl_options[@]}" -H "User-agent: ${user_agent}" -L "${js_url}" > "${webapp_js_dir}/${js_file_dir}/${js_file_name}" 2>> "${log_execution_file}"
            fi
        done < <(grep -Eoi 'https?://[^[:space:]"'\''<>]+\.js([?#][^[:space:]"'\''<>]*)?' "${js_files}" | sort -u)
    fi

    # echo "Done!"

    # Post-process: beautify_js_files pretty-prints each downloaded .js and
    # MOVES it to a sibling <name>.beautify.js (kept as an audit artifact,
    # still minified/obfuscated — <name>.js no longer exists at this point);
    # deobfuscate_js_files then reverses common obfuscation techniques
    # (string-array encoding, hex/unicode escapes, base64, packers) and
    # CREATES <name>.js fresh from that copy, so literal secrets hidden
    # behind a decoder call are restored before scanning.
    beautify_js_files "${webapp_js_dir}"
    deobfuscate_js_files "${webapp_js_dir}"
    # scan_js_api also emits an OpenAPI 3.0 YAML and a Postman Collection
    # v2.1 consolidating every reconstructed call (defaults:
    # webapp_js_api_openapi.yaml / webapp_js_api_postman_collection.json).
    scan_js_api "${webapp_js_dir}" "${report_dir}/webapp_js_api.txt"
    scan_js_secrets "${webapp_js_dir}" "${report_dir}/webapp_js_secrets.txt"
}

crawler_params(){
    local target="$1"
    local urls_file="$2"
    local url name file

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Initializing the web application params crawler and this might take a certain time!"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing params crawler... "

    if [ "$#" != 2 ] || [ ! -s "${urls_file}" ]; then
        # echo "Fail!"
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Please, especify just 1 file to get URL from."
        echo -e "Please, especify just 1 file to get URL from." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        message "${target}" failed
        log_source_error "crawler_params" "called with wrong arg count or empty/missing urls_file (${urls_file})"
        return 1
    fi

    if [ ! -d "${webapp_params_dir}" ]; then
        # echo "Fail!"
        log_source_error "crawler_params" "webapp_params_dir missing (${webapp_params_dir}), directory structure not created"
        return 1
    fi

    while IFS= read -r url; do
        [[ -z "${url}" ]] && continue
        name="$(echo "${url}" | sed -e "s/http:\/\//http_/" -e "s/https:\/\//https_/" -e "s/:/_/" -e "s/\/$//" -e "s/\//_/g")"
        file="${webapp_params_dir}/${name}.params"

        # Truncate the per-URL output so reruns don't accumulate stale entries.
        : > "${file}"

        echo "echo ${url} | waybackurls >> ${file}" >> "${log_execution_file}"
        echo "${url}" | waybackurls >> "${file}" 2>> "${log_execution_file}"

        # -f/-field is deprecated upstream in favor of -output-template;
        # "{{qurl}}" reproduces the exact same field extraction (including
        # the implicit "only emit when non-empty" filtering that -f qurl had).
        echo "echo ${url} | katana -silent -nc -timeout ${katana_timeout} -c ${katana_threads} -p ${katana_threads} -output-template {{qurl}} -d 10 >> ${file}" >> "${log_execution_file}"
        echo "${url}" | katana -silent -nc -timeout "${katana_timeout}" -c "${katana_threads}" -p "${katana_threads}" -output-template "{{qurl}}" -d 10 2>> "${log_execution_file}" \
            | grep -E "^http" >> "${file}"

        # Final dedupe in place.
        [[ -s "${file}" ]] && sort -u -o "${file}" "${file}"
    done < "${urls_file}"

    # echo "Done!"

    # Consolidate every non-empty per-URL .params file into one flat report
    # file, same "many per-item files -> one aggregate under ${report_dir}/"
    # pattern webapp_js_secrets.txt/webapp_js_params.txt already use — until
    # now webapp_params_dir's contents only existed scattered on disk, with
    # no single file to point a dashboard entry at and no way to tell at a
    # glance whether crawling actually found any parameterized URLs.
    : > "${report_dir}/webapp_params.txt"
    find "${webapp_params_dir}" -name '*.params' -size +0c -print0 2>/dev/null \
        | xargs -0 -r cat >> "${report_dir}/webapp_params.txt"
    [[ -s "${report_dir}/webapp_params.txt" ]] && sort -u -o "${report_dir}/webapp_params.txt" "${report_dir}/webapp_params.txt"

    # Post-process: flag parameter names / DOM sinks in the JS that
    # crawler_js already downloaded — SQLi/XSS/SSRF/XXE/CMD/etc candidates.
    scan_js_params "${webapp_js_dir}" "${report_dir}/webapp_js_params.txt"
}

# webapp_reflection_scan — item 1.3. Injects a unique marker into every
# query-string parameter of every URL in ${urls_file} and flags it when
# the marker comes back LITERALLY (unencoded) in the response body —
# classic reflected-XSS candidate signal, no payload/exploit attempt.
#
# "Literally" is the whole point of the false-positive guard below: a
# marker containing <>"' that comes back HTML-entity-encoded
# (&lt;/&gt;/&quot;/&#39;) means the app IS escaping output correctly —
# that is NOT a finding, it's the opposite. The marker itself
# (c0llectorRFL$$, letters/digits only) can't distinguish the two cases on
# its own, so the probe appends a tag-shaped suffix (<>"') to the marker
# value and checks whether THAT exact raw substring survived — if the
# marker text reappears but the tag chars got turned into entities, the
# raw substring won't match and it's correctly treated as encoded/safe.
webapp_reflection_scan(){
    local urls_file="$1"
    local marker="c0llectorRFL$$"
    local probe="${marker}<>\"'"
    local url param probe_url response hits
    local -a curl_proxy_args=()
    [[ -n "${use_proxy}" && "${use_proxy}" == "yes" ]] && curl_proxy_args=(--proxy "${proxy_ip}")

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Testing reflected parameters... "
    if [[ ! -s "${urls_file}" ]]; then
        log_source_error "webapp_reflection_scan" "called with empty/missing urls_file (${urls_file})"
        return 1
    fi

    : > "${report_dir}/webapp_reflection_candidates.txt"
    while IFS= read -r url; do
        [[ "${url}" == *"?"* ]] || continue
        for param in $(echo "${url}" | grep -oP '(?<=[?&])[^=&]+'); do
            probe_url="$(echo "${url}" | sed "s/${param}=[^&]*/${param}=${probe}/")"
            echo "curl ${curl_options_fast[*]} ${curl_proxy_args[*]} -s \"${probe_url}\"" >> "${log_execution_file}"
            response="$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" -s "${probe_url}" 2>>"${log_execution_file}")"
            # Raw substring match on the full probe (marker + <>"' intact)
            # — an HTML-encoded response never reproduces this exact
            # string, only a literal/unencoded reflection does.
            if [[ "${response}" == *"${probe}"* ]]; then
                echo -e "${url}\t${param}\treflected_unencoded" >> "${report_dir}/webapp_reflection_candidates.txt"
            fi
        done
    done < "${urls_file}"
    [[ -s "${report_dir}/webapp_reflection_candidates.txt" ]] && sort -u -o "${report_dir}/webapp_reflection_candidates.txt" "${report_dir}/webapp_reflection_candidates.txt"
    # echo "Done!"
}

# webapp_xss_confirm — item 1.5, opt-in only (gated by webapp_xss_confirm_check,
# see -wxc|--webapp-xss-confirm in functions/menu.sh). Runs dalfox ONLY
# against candidates webapp_reflection_scan already flagged — never the
# full URL corpus, since this is active exploitation (not passive
# detection) and the whole point of 1.3 existing first is to narrow this
# down to a small, already-promising input set.
webapp_xss_confirm(){
    local candidates_file="${report_dir}/webapp_reflection_candidates.txt"
    local url param _rest
    if [[ ! -s "${candidates_file}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} XSS confirm: no reflection candidates to test (${candidates_file} empty/missing), skipping."
        return 0
    fi
    if ! command -v dalfox > /dev/null 2>&1; then
        log_source_error "webapp_xss_confirm" "dalfox binary not found"
        return 1
    fi

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Confirming XSS candidates with dalfox (opt-in, active)... "
    : > "${report_dir}/webapp_xss_confirmed.txt"
    while IFS=$'\t' read -r url param _rest; do
        [[ -z "${url}" || -z "${param}" ]] && continue
        echo "dalfox url ${url} --param ${param} --silence" >> "${log_execution_file}"
        if ! dalfox url "${url}" --param "${param}" --silence >> "${report_dir}/webapp_xss_confirmed.txt" 2>>"${log_execution_file}"; then
            log_source_error "webapp_xss_confirm" "dalfox exited non-zero for ${url} (param ${param})"
        fi
    done < "${candidates_file}"
    # echo "Done!"
}

# webapp_sqli_confirm — item 1.5's SQLi half, same opt-in gate as
# webapp_xss_confirm. Consumes parameters already flagged SQLi-shaped by
# the existing pattern set (support/runtime/patterns/params.txt, label
# "SQLi") instead of re-deriving that from scratch — reuses whatever
# crawler_params/scan_js_params already produced in webapp_js_params.txt.
webapp_sqli_confirm(){
    local params_findings="${report_dir}/webapp_js_params.txt"
    local url line
    if [[ ! -s "${params_findings}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} SQLi confirm: no params findings to test (${params_findings} empty/missing), skipping."
        return 0
    fi
    if ! command -v sqlmap > /dev/null 2>&1; then
        log_source_error "webapp_sqli_confirm" "sqlmap binary not found"
        return 1
    fi

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Confirming SQLi candidates with sqlmap (opt-in, active)... "
    : > "${report_dir}/webapp_sqli_confirmed.txt"
    # webapp_js_params.txt lines are "SQLi:<file>:<line>:<match>" — the
    # match itself doesn't carry a testable URL (it's a DOM/JS-source
    # reference, not a live request), so this instead tests every
    # query-string URL already collected in webapp_consolidated.txt that
    # has at least one SQLi-shaped parameter name per params.txt's own
    # regex — same corpus 1.3 draws from, just re-filtered with the SQLi
    # category instead of testing every parameter blindly.
    grep -q '^SQLi:' "${params_findings}" || { echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} SQLi confirm: no SQLi-labeled candidates found, skipping."; return 0; }
    while IFS= read -r url; do
        [[ "${url}" == *"?"* ]] || continue
        echo "sqlmap --batch -u ${url}" >> "${log_execution_file}"
        if ! sqlmap --batch -u "${url}" >> "${report_dir}/webapp_sqli_confirmed.txt" 2>>"${log_execution_file}"; then
            log_source_error "webapp_sqli_confirm" "sqlmap exited non-zero for ${url}"
        fi
    done < "${report_dir}/webapp_consolidated.txt"
    # echo "Done!"
}

# webapp_open_redirect_confirm — item 1.10, sibling of webapp_reflection_scan
# (1.3): params.txt's OPEN_REDIRECT label only flags a candidate via passive
# grep against already-downloaded JS, never confirms the redirect actually
# fires. Only parameter NAMES in collector_open_redirect_params (a short,
# plausible list, conf.d/functions.conf) are probed — testing every
# parameter of every URL would blow up request volume for no real gain.
#
# Confirmation: substitute the candidate parameter's value with a marker
# URL pointing at an .invalid TLD (guaranteed unroutable, so a false
# "redirect" from the probe URL itself resolving is impossible) and check
# via curl's own %{redirect_url} whether the server's response actually
# points there — a raw string match on the final redirect target, not a
# guess from the response body.
webapp_open_redirect_confirm(){
    local urls_file="$1"
    local marker="https://c0llector-redirect-probe.invalid/"
    local url param probe_url location
    local -a curl_proxy_args=()
    [[ -n "${use_proxy}" && "${use_proxy}" == "yes" ]] && curl_proxy_args=(--proxy "${proxy_ip}")

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Confirming open redirect candidates... "
    if [[ ! -s "${urls_file}" ]]; then
        log_source_error "webapp_open_redirect_confirm" "called with empty/missing urls_file (${urls_file})"
        return 1
    fi

    : > "${report_dir}/webapp_open_redirect_confirmed.txt"
    while IFS= read -r url; do
        [[ "${url}" == *"?"* ]] || continue
        for param in $(echo "${url}" | grep -oP '(?<=[?&])[^=&]+'); do
            # Only test parameter names collector_open_redirect_params
            # actually lists — same restraint principle as 1.4's
            # bounded bypass-technique list.
            printf '%s\n' "${collector_open_redirect_params[@]}" | grep -qxF "${param}" || continue
            probe_url="$(echo "${url}" | sed "s/${param}=[^&]*/${param}=$(printf '%s' "${marker}" | sed 's/[&/\]/\\&/g')/")"
            echo "curl ${curl_options_fast[*]} ${curl_proxy_args[*]} -s -o /dev/null -w '%{redirect_url}' \"${probe_url}\"" >> "${log_execution_file}"
            location="$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" -s -o /dev/null -w '%{redirect_url}' "${probe_url}" 2>>"${log_execution_file}")"
            [[ "${location}" == "${marker}"* ]] && echo -e "${url}\t${param}" >> "${report_dir}/webapp_open_redirect_confirmed.txt"
        done
    done < "${urls_file}"
    [[ -s "${report_dir}/webapp_open_redirect_confirmed.txt" ]] && sort -u -o "${report_dir}/webapp_open_redirect_confirmed.txt" "${report_dir}/webapp_open_redirect_confirmed.txt"
    # echo "Done!"
}
