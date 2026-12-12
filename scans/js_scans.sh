#!/bin/bash
#############################################################
#                                                           #
# JavaScript static-scan helpers.                           #
#                                                           #
# All functions consume files downloaded by the crawler     #
# (crawler_js). scan_js_secrets and scan_js_params grep them #
# against a pattern set from conf.d/operation.conf, and     #
# emit tagged findings in the standard format:               #
#                                                           #
#     <label|category>:<file>:<line>:<match>                #
#                                                           #
# scan_js_api instead drives js_api_extractor.py (support/    #
# runtime/scripts/) to reconstruct API calls (method/url/body)#
# via structural, string-aware scanning — not a fixed grep     #
# pattern — and emits THREE artifacts: the script's own human-  #
# readable block format (text report), an OpenAPI 3.0 YAML,     #
# and a Postman Collection v2.1 (JSON), consolidating every      #
# reconstructed call from every file into one API surface.       #
# See its own comment for details.                                #
#                                                           #
# Findings are notified via the notify pipeline. scan_js_api,    #
# scan_js_secrets and scan_js_params never mutate the JS files   #
# themselves.                                                     #
#                                                           #
# beautify_js_files and deobfuscate_js_files run first, and    #
# between them a downloaded <name>.js goes through TWO          #
# on-disk states before scanning:                                #
#                                                           #
#   1. beautify_js_files MOVES <name>.js to <name>.beautify.js  #
#      (pretty-printed by js-beautify) — <name>.js no longer     #
#      exists on disk at this point. This copy is kept           #
#      permanently as an audit artifact: the downloaded code,     #
#      still minified/obfuscated, just readable.                  #
#   2. deobfuscate_js_files reads <name>.beautify.js and          #
#      CREATES <name>.js from scratch with js_deobfuscator.py's   #
#      (support/runtime/scripts/) result, reversing hex/unicode   #
#      string escapes, base64-in-atob, the Dean Edwards packer    #
#      and javascript-obfuscator's string-array encoding so        #
#      literal values — including hardcoded secrets — come back   #
#      as plain strings. If the file wasn't actually obfuscated   #
#      (no technique applied), <name>.js is a plain byte-for-byte  #
#      copy of <name>.beautify.js instead — see deobfuscate_js_files#
#      for why. <name>.beautify.js itself is never modified by     #
#      this step. <name>.js is the file scan_js_secrets /          #
#      scan_js_params below actually scan.                         #
#                                                           #
# If beautify_js_files was skipped or failed for a given file     #
# (js-beautify missing, or it errored on that file), <name>.js     #
# never got moved away — deobfuscate_js_files then reads/writes    #
# that same <name>.js path directly (see its own comment).         #
# If deobfuscate_js_files itself can't run at all (python3/jq      #
# missing, or the script is missing), it still promotes every      #
# <name>.beautify.js into <name>.js via a plain copy, so the       #
# scans below always have a <name>.js to read — without this,      #
# beautify's move would otherwise leave the file invisible to      #
# them (they deliberately exclude *.beautify.js).                   #
#                                                           #
# Both scans below exclude *.beautify.js from their grep so a     #
# secret restored by deobfuscate_js_files is counted once, from    #
# <name>.js, not twice. Without the deobfuscate step, a secret      #
# hidden inside an obfuscator's string array (e.g. decoder(0x1a2)  #
# instead of the literal "sk_live_...") would never surface to      #
# scan_js_secrets below.                                             #
#                                                           #
# Exposes:                                                  #
#   * beautify_js_files    (move downloaded JS into <name>.beautify.js)
#   * deobfuscate_js_files (detect + reverse JS obfuscation, creating <name>.js)
#   * scan_js_api          (reconstruct API calls: method / url / body)
#   * scan_js_secrets      (API keys / tokens / credentials)
#   * scan_js_params       (parameter names + injection sinks)
#   * jwt_analyze          (decode/confusion-test/crack a single JWT)
#   * keyhack_validate     (check whether a found API key is still active)
#                                                           #
#############################################################

# Pretty-print every downloaded .js file and MOVE it to a sibling
# <name>.beautify.js — <name>.js no longer exists after this (deobfuscate_js_files
# creates it fresh from the beautified copy). The .beautify.js copy is a
# permanent audit artifact (pretty but still minified/obfuscated) and also
# becomes deobfuscate_js_files' input, since beautified source is easier to
# pattern-match structurally. Requires the js-beautify binary (pip package:
# jsbeautifier); skips quietly if it's not installed, leaving every
# <name>.js as-is for deobfuscate_js_files to handle directly. If js-beautify
# itself errors on a specific file, that one file is left as <name>.js too
# (never moved) rather than losing it.
#
# Skips any <name>.js whose <name>.beautify.js sibling already exists: that
# means a previous crawler_js pass (this function runs once per call, and
# crawler_js runs multiple times per host across a recon) already moved it
# and deobfuscate_js_files has since (re)created <name>.js from it — without
# this guard, re-running would beautify the ALREADY-DEOBFUSCATED <name>.js
# and overwrite the original audit copy with it, losing the "still
# obfuscated" reference.
#
# Args:
#   $1 - directory to beautify recursively (default: ${webapp_js_dir})
beautify_js_files(){
    local scan_dir="${1:-${webapp_js_dir}}"
    local js_file beautify_file total=0

    [[ ! -d "${scan_dir}" ]] && return 0
    if ! command -v js-beautify > /dev/null 2>&1; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS beautify: js-beautify binary not found, skipping."
        return 1
    fi

    while IFS= read -r js_file; do
        [[ -z "${js_file}" ]] && continue
        beautify_file="${js_file%.js}.beautify.js"

        [[ -s "${beautify_file}" ]] && continue

        echo "js-beautify --quiet -o \"${beautify_file}\" \"${js_file}\"" >> "${log_execution_file}"
        if js-beautify --quiet -o "${beautify_file}" "${js_file}" >> "${log_execution_file}" 2>&1 \
            && [[ -s "${beautify_file}" ]]; then
            rm -f "${js_file}"
            total=$((total+1))
        else
            rm -f "${beautify_file}"
        fi
    done < <(find "${scan_dir}" -type f -name '*.js' ! -name '*.beautify.js')

    if [[ "${total}" -gt 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS beautify: ${total} file(s) formatted and moved to *.beautify.js."
    fi
}

# Detect and reverse common JavaScript obfuscation techniques (hex/unicode
# string escapes, base64-in-atob, Dean Edwards packer, javascript-obfuscator's
# string-array + decoder encoding) by driving js_deobfuscator.py (support/
# runtime/scripts/) against every candidate left by beautify_js_files.
#
# Each candidate is either a <name>.beautify.js (the common case — moved
# there by beautify_js_files) or a bare <name>.js that beautify_js_files
# left untouched (js-beautify missing entirely, or it errored on that one
# file). For a .beautify.js candidate, the result is written to a NEW
# <name>.js (created here, never existed before this point); for a bare
# <name>.js candidate, the result replaces that same path. Either way,
# <name>.beautify.js — when it exists — is never modified by this function;
# it stays as the pretty-but-still-obfuscated reference.
#
# js_deobfuscator.py reports which techniques it actually reversed in
# --relatorio-json's "acoes_aplicadas" list. When that list is empty (file
# wasn't obfuscated, just minified/plain), we discard the tool's own stdout
# and byte-copy the input straight into <name>.js instead of trusting its
# rewritten output: the script reads/writes text as UTF-8 with
# errors="replace" (see processar_arquivo()/Path.read_text), so
# re-serializing a file it didn't actually need to touch risks silently
# mangling any non-UTF-8 byte in it. A plain copy has no such risk.
#
# If python3/jq are missing, or the script itself is missing, the function
# can't run the deobfuscator at all — but it still copies every
# <name>.beautify.js into <name>.js (skipped only for bare <name>.js
# candidates, which are already at their final path). Without this, a host
# missing those dependencies would have every downloaded file sitting only
# as <name>.beautify.js, invisible to scan_js_secrets/scan_js_params below
# (they deliberately exclude *.beautify.js).
#
# Run this AFTER beautify_js_files and BEFORE scan_js_secrets /
# scan_js_params so the secret/sink grep below sees restored literals
# instead of obfuscator-decoder calls. js_deobfuscator.py itself degrades
# gracefully when `node` is absent (only the string-array and Dean Edwards
# passes need it; every other technique is pure-Python regex).
#
# Args:
#   $1 - directory to deobfuscate recursively (default: ${webapp_js_dir})
deobfuscate_js_files(){
    local scan_dir="${1:-${webapp_js_dir}}"
    local script="${collector_js_deobfuscator}"
    local input_file final_js tmp_out tmp_report actions
    local total=0 copied=0 failed=0
    local runnable=1

    [[ ! -d "${scan_dir}" ]] && return 0

    if ! command -v python3 > /dev/null 2>&1; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS deobfuscate: python3 not found — promoting *.beautify.js copies as-is."
        runnable=0
    elif ! command -v jq > /dev/null 2>&1; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS deobfuscate: jq not found — promoting *.beautify.js copies as-is."
        runnable=0
    elif [[ ! -s "${script}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS deobfuscate: script missing → ${script} — promoting *.beautify.js copies as-is."
        runnable=0
    fi

    while IFS= read -r input_file; do
        [[ -z "${input_file}" ]] && continue
        if [[ "${input_file}" == *.beautify.js ]]; then
            final_js="${input_file%.beautify.js}.js"
            # <name>.js already produced by an earlier crawler_js pass over
            # this same webapp_js_dir (crawler_js runs multiple times per
            # host across a recon) — don't reprocess, don't reclobber.
            [[ -s "${final_js}" ]] && continue
        else
            final_js="${input_file}"
            # A bare <name>.js that already has a <name>.beautify.js
            # sibling can only be the finalized output of an earlier
            # deobfuscate_js_files pass — a fresh raw download never
            # coexists with its own .beautify.js (beautify_js_files moves
            # it away). Skip reprocessing it through the deobfuscator again.
            [[ -s "${input_file%.js}.beautify.js" ]] && continue
        fi

        if [[ "${runnable}" -eq 0 ]]; then
            [[ "${final_js}" != "${input_file}" ]] && cp -f "${input_file}" "${final_js}"
            continue
        fi

        tmp_out="${final_js}.deof.tmp"
        tmp_report="${final_js}.deof.report.tmp"

        echo "timeout ${js_deobfuscate_timeout} python3 \"${script}\" \"${input_file}\" -o \"${tmp_out}\" --relatorio-json \"${tmp_report}\"" >> "${log_execution_file}"
        if timeout "${js_deobfuscate_timeout}" python3 "${script}" "${input_file}" -o "${tmp_out}" --relatorio-json "${tmp_report}" >> "${log_execution_file}" 2>&1 \
            && [[ -s "${tmp_out}" ]] && [[ -s "${tmp_report}" ]]; then
            actions="$(jq '.acoes_aplicadas | length' "${tmp_report}" 2>/dev/null)"
            if [[ "${actions}" =~ ^[0-9]+$ ]] && [[ "${actions}" -gt 0 ]]; then
                mv -f "${tmp_out}" "${final_js}"
                total=$((total+1))
            else
                # No technique actually applied — keep the original bytes
                # as-is instead of the tool's UTF-8-round-tripped stdout.
                # Skip the copy when final_js IS input_file already (bare
                # <name>.js candidate, nothing to copy from) — cp refuses a
                # no-op self-copy as an error.
                rm -f "${tmp_out}"
                [[ "${final_js}" != "${input_file}" ]] && cp -f "${input_file}" "${final_js}"
                copied=$((copied+1))
            fi
        else
            rm -f "${tmp_out}"
            [[ "${final_js}" != "${input_file}" ]] && cp -f "${input_file}" "${final_js}"
            failed=$((failed+1))
        fi
        rm -f "${tmp_report}"
    done < <(find "${scan_dir}" -type f -name '*.js')

    if [[ "${total}" -gt 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS deobfuscate: ${total} file(s) deobfuscated."
    fi
    if [[ "${copied}" -gt 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS deobfuscate: ${copied} file(s) had no obfuscation to reverse, copied as-is."
    fi
    if [[ "${failed}" -gt 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS deobfuscate: ${failed} file(s) failed or timed out."
    fi
}

# Reconstruct API calls (HTTP method, URL expression, request body) found
# across every scanned .js file by driving js_api_extractor.py (support/
# runtime/scripts/) against all of them in a SINGLE invocation — unlike
# scan_js_secrets/scan_js_params below, this isn't a grep over a fixed
# pattern set, so output doesn't accumulate per-file; the script locates
# common HTTP client call shapes (Angular HttpClient, axios, fetch,
# jQuery.ajax) via paren/brace-balanced, string-aware scanning (same
# structural approach as js_deobfuscator.py's detectors — not a full JS
# parser) and reports each call's method/url/body as raw source text. A
# URL or body that's itself an expression (e.g. `this.baseUrl + '/foo'`)
# is reported as written, not resolved — this is a static reconstruction
# for manual triage, same spirit as scan_js_params: a hit means "here's
# an API call worth looking at", not "this is exploitable". No code is
# ever executed.
#
# Besides the human-readable $2 report (js_api_extractor.py's own block
# format, reused as-is), this ALSO emits two importable artifacts
# consolidating every reconstructed call from every file into one API
# surface:
#   $3 - an OpenAPI 3.0 document (YAML, no 3rd-party yaml package needed —
#        js_api_extractor.py ships its own minimal emitter)
#   $4 - a Postman Collection v2.1 (JSON), with the base URL as a
#        collection variable so it imports and runs with no setup
# Both use "https://${domain}" as the default base URL/server — the
# recon's own target, since that's the only "the API probably lives
# here" signal scan_js_api has. Unresolved URLs/bodies (bare variables,
# function calls — can't be resolved statically) become "<expr>"
# placeholders in both outputs rather than guessed values, and every
# OpenAPI operation carries an x-source extension (file:line) pointing
# back at the original call for manual verification.
#
# Designed to run after deobfuscate_js_files, same reasoning as
# scan_js_secrets/scan_js_params: an obfuscator's member-bracket access
# (this.http[decoder(0x1f1)](...)) only reads as this.http["post"](...) —
# matchable by this script's regex — once the decoder call has already
# been resolved to its literal string.
#
# --exclude *.beautify.js for the same reason as the other two scans.
# Requires python3 (stdlib only); skips quietly if it's not installed.
#
# Args:
#   $1 - directory to scan recursively          (default: ${webapp_js_dir})
#   $2 - text report output file                (default: ${report_dir}/webapp_js_api.txt)
#   $3 - OpenAPI 3.0 YAML output file            (default: ${report_dir}/webapp_js_api_openapi.yaml)
#   $4 - Postman Collection v2.1 JSON output file (default: ${report_dir}/webapp_js_api_postman_collection.json)
scan_js_api(){
    local scan_dir="${1:-${webapp_js_dir}}"
    local out_file="${2:-${report_dir}/webapp_js_api.txt}"
    local openapi_file="${3:-${report_dir}/webapp_js_api_openapi.yaml}"
    local postman_file="${4:-${report_dir}/webapp_js_api_postman_collection.json}"
    local script="${collector_js_api_extractor}"
    local channel="${notify_recon_channel}"
    local js_file js_files=() tmp_json block count total_timeout server_url

    [[ ! -d "${scan_dir}" ]] && return 0
    if ! command -v python3 > /dev/null 2>&1; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS API: python3 not found, skipping."
        return 1
    fi
    if [[ ! -s "${script}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS API: script missing → ${script}"
        return 1
    fi

    while IFS= read -r js_file; do
        [[ -z "${js_file}" ]] && continue
        js_files+=("${js_file}")
    done < <(find "${scan_dir}" -type f -name '*.js' ! -name '*.beautify.js')

    [[ "${#js_files[@]}" -eq 0 ]] && return 0

    # The script processes every file in one process now (so the OpenAPI/
    # Postman output consolidates the whole app's API surface into a
    # single document, instead of one subprocess's worth of output per
    # file) — scale the outer timeout with file count accordingly.
    total_timeout=$(( js_api_extract_timeout * ${#js_files[@]} ))
    server_url="https://${domain}"
    tmp_json="${out_file}.calls.tmp"

    : > "${out_file}"
    {
        echo "# JS API-reconstruction report for ${domain}"
        echo "# scan_dir: ${scan_dir}"
        echo "# script: ${script}"
        echo "# date: $(date +"%Y-%m-%d %H:%M:%S")"
        echo "# NOTE: method/url/body are raw source text, not resolved values."
        echo "# A hit means \"here's an API call worth a manual look\", not \"this is exploitable\"."
        echo "# See also: ${openapi_file} (OpenAPI 3.0) and ${postman_file} (Postman collection)."
        echo
    } >> "${out_file}"

    echo "timeout ${total_timeout} python3 \"${script}\" ${js_files[*]} --relatorio-json \"${tmp_json}\" --openapi \"${openapi_file}\" --postman \"${postman_file}\" --title \"${domain} API\" --server-url \"${server_url}\"" >> "${log_execution_file}"
    block="$(timeout "${total_timeout}" python3 "${script}" "${js_files[@]}" \
        --relatorio-json "${tmp_json}" --openapi "${openapi_file}" --postman "${postman_file}" \
        --title "${domain} API" --server-url "${server_url}" 2>>"${log_execution_file}")"
    [[ -n "${block}" ]] && printf '%s\n' "${block}" >> "${out_file}"

    count="$(jq 'length' "${tmp_json}" 2>/dev/null)"
    rm -f "${tmp_json}"
    [[ "${count}" =~ ^[0-9]+$ ]] || count=0

    if [[ "${count}" -gt 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS API: ${count} call(s) reconstructed → ${out_file}"
        [[ -s "${openapi_file}" ]] && echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS API: OpenAPI spec → ${openapi_file}"
        [[ -s "${postman_file}" ]] && echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS API: Postman collection → ${postman_file}"
        {
            echo "JS API calls reconstructed for ${domain}: ${count}"
            echo "Report: ${out_file}"
            echo "OpenAPI: ${openapi_file}"
            echo "Postman collection: ${postman_file}"
            echo
            grep -v '^#' "${out_file}" | grep -v '^$' | head -n 60
            [[ "${count}" -gt 20 ]] && echo "... (see ${out_file} for the rest)"
        } | notify "${notify_options[@]}" -id "${channel}" > /dev/null 2>&1
    fi
}

# Scan downloaded JavaScript files for likely API keys, tokens, secrets,
# credentials and PII. Designed to run after crawler_js, so the input is
# already scoped to the target's own code (the crawler filters by domain
# before downloading). Each hit is written as one line:
#
#     <label>:<file>:<line>:<match>
#
# collector_secrets_patterns (conf.d/operation.conf) is an array of 3
# pattern files, each a different source/confidence tier — item 0.5.4
# splits the single combined output this used to produce into 3 separate
# files, one per tier, instead of concatenating every pattern file into
# one grep pass and losing which source a hit came from:
#   secrets.txt           -> curated_out   (hand-picked, high confidence)
#   secrets-imported.txt  -> imported_out  (bulk gitleaks import, 0.5.1)
#   pii.txt                -> pii_out       (personal data, 0.5.2)
# Matched by basename rather than array position, so reordering
# collector_secrets_patterns doesn't silently misroute a tier. Any
# OTHER file someone adds to the array later falls back to curated_out
# — the safest default, matching this function's pre-0.5.4 behavior.
#
# Args:
#   $1 - directory to scan recursively (default: ${webapp_js_dir})
#   $2 - output file for the CURATED tier only (default: ${report_dir}/webapp_js_secrets.txt)
#        (the imported/PII tiers always write to their own fixed paths below —
#        nothing calls this function with a custom name for those today)
scan_js_secrets(){
    local scan_dir="${1:-${webapp_js_dir}}"
    local curated_out="${2:-${report_dir}/webapp_js_secrets.txt}"
    local imported_out="${report_dir}/webapp_js_secrets_imported.txt"
    local pii_out="${report_dir}/webapp_pii.txt"
    local f out_file label regex hits line ext
    local total=0 total_curated=0 total_imported=0 total_pii=0
    local channel="${notify_high_channel:-${notify_recon_channel}}"
    local any_pattern_file=0
    local -a secrets_scan_include_args=()

    [[ ! -d "${scan_dir}" ]] && return 0

    for ext in "${collector_secrets_scan_extensions[@]}"; do
        secrets_scan_include_args+=(--include="${ext}")
    done

    for f in "${curated_out}" "${imported_out}" "${pii_out}"; do
        : > "${f}"
        {
            echo "# JS secret-scan report for ${domain}"
            echo "# scan_dir: ${scan_dir}"
            echo "# date: $(date +"%Y-%m-%d %H:%M:%S")"
            echo "# format: <label>:<file>:<line>:<match>"
            echo
        } >> "${f}"
    done

    for f in "${collector_secrets_patterns[@]}"; do
        [[ -s "${f}" ]] || continue
        any_pattern_file=1
        case "$(basename "${f}")" in
            secrets-imported.txt) out_file="${imported_out}" ;;
            pii.txt)               out_file="${pii_out}" ;;
            *)                      out_file="${curated_out}" ;;  # secrets.txt and any unrecognized addition
        esac

        while IFS='|' read -r label regex; do
            # Skip blanks and comments. Require both fields.
            [[ -z "${label}" || "${label}" =~ ^[[:space:]]*# || -z "${regex}" ]] && continue
            # --exclude *.beautify.js: that copy is deobfuscate_js_files' input,
            # not its output — scanning it too would double-count every hit
            # that survived (or never needed) deobfuscation. File types come
            # from collector_secrets_scan_extensions (conf.d/functions.conf),
            # not a hardcoded *.js — this function is also reused as-is
            # against a full git clone (github_repos_scan_and_wordlist()),
            # where a secret commonly sits outside a .js file.
            hits="$(grep -rEHnIoi "${secrets_scan_include_args[@]}" --exclude='*.beautify.js' "${regex}" "${scan_dir}" 2>/dev/null)"
            [[ -z "${hits}" ]] && continue
            while IFS= read -r line; do
                printf '%s:%s\n' "${label}" "${line}" >> "${out_file}"
                total=$((total+1))
                case "${out_file}" in
                    "${imported_out}") total_imported=$((total_imported+1)) ;;
                    "${pii_out}")       total_pii=$((total_pii+1)) ;;
                    *)                  total_curated=$((total_curated+1)) ;;
                esac
            done <<< "${hits}"
        done < "${f}"
    done

    if [[ "${any_pattern_file}" -eq 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS secrets: no pattern file found in collector_secrets_patterns (${collector_secrets_patterns[*]})"
        log_source_error "scan_js_secrets" "no pattern file found in collector_secrets_patterns (${collector_secrets_patterns[*]})"
        return 1
    fi

    # Post-process every hit across all 3 tiers: jwt_analyze (0.5.5) picks
    # up every JWT-labeled hit, keyhack_validate (0.5.6) checks every hit
    # whose label has a template registered — both are no-ops on a label
    # they don't recognize/apply to, so running this over the imported/PII
    # tiers too is harmless (a JWT or leaked-key label landing in the bulk
    # import or, implausibly, in pii.txt still deserves the same follow-up
    # as one found in the curated set) — no second grep over the JS corpus
    # either way, just reading the 3 output files' own lines.
    if [[ "${total}" -gt 0 ]]; then
        local secret_line secret_label secret_rest secret_file secret_lineno secret_match
        for f in "${curated_out}" "${imported_out}" "${pii_out}"; do
            [[ -s "${f}" ]] || continue
            while IFS= read -r secret_line; do
                [[ -z "${secret_line}" || "${secret_line}" =~ ^[[:space:]]*# ]] && continue
                secret_label="${secret_line%%:*}"
                secret_rest="${secret_line#*:}"
                secret_file="${secret_rest%%:*}"
                secret_rest="${secret_rest#*:}"
                secret_lineno="${secret_rest%%:*}"
                secret_match="${secret_rest#*:}"
                [[ -z "${secret_match}" ]] && continue

                if [[ "${secret_label}" == "JWT" ]]; then
                    jwt_analyze "${secret_match}"
                fi
                keyhack_validate "${secret_label}" "${secret_match}"
            done < "${f}"
        done
    fi

    if [[ "${total}" -gt 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS secrets: ${total_curated} curated, ${total_imported} imported, ${total_pii} PII candidate(s) flagged."
        {
            echo "JS secret candidates for ${domain}: ${total_curated} curated / ${total_imported} imported / ${total_pii} PII"
            echo "Reports: ${curated_out} / ${imported_out} / ${pii_out}"
            echo
            grep -h -v '^#' "${curated_out}" "${imported_out}" "${pii_out}" 2>/dev/null | grep -v '^$' | head -n 30
            [[ "${total}" -gt 30 ]] && echo "... ($((total - 30)) more)"
        } | notify "${notify_options[@]}" -id "${channel}" > /dev/null 2>&1
    fi
}

# Scan downloaded JavaScript files for parameter names and DOM/JS sinks that
# commonly mark injection-prone code paths. The goal isn't to prove a bug —
# it's to give the operator a starting list of "places worth poking at"
# during manual testing.
#
# For each pattern category (SQLi, XSS, SSRF, XXE, CMD, OPEN_REDIRECT, PATH,
# DOM_SINK, EVAL_SINK, POSTMSG, CRYPTO_WEAK) the function emits hits in:
#
#     <category>:<file>:<line>:<match>
#
# Categories are intentionally broad: a hit means "this name or sink appears
# in the code", not "this is exploitable". Triage in the manual phase.
#
# Args:
#   $1 - directory to scan recursively (default: ${webapp_js_dir})
#   $2 - output file              (default: ${report_dir}/webapp_js_params.txt)
scan_js_params(){
    local scan_dir="${1:-${webapp_js_dir}}"
    local out_file="${2:-${report_dir}/webapp_js_params.txt}"
    local patterns_file="${collector_params_patterns}"
    local label regex hits line total ext
    local channel="${notify_recon_channel}"
    local -a secrets_scan_include_args=()

    [[ ! -d "${scan_dir}" ]] && return 0
    if [[ ! -s "${patterns_file}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS sinks: pattern file missing → ${patterns_file}"
        return 1
    fi

    for ext in "${collector_secrets_scan_extensions[@]}"; do
        secrets_scan_include_args+=(--include="${ext}")
    done

    : > "${out_file}"
    {
        echo "# JS param/sink scan report for ${domain}"
        echo "# scan_dir: ${scan_dir}"
        echo "# patterns: ${patterns_file}"
        echo "# date: $(date +"%Y-%m-%d %H:%M:%S")"
        echo "# format: <category>:<file>:<line>:<match>"
        echo "# NOTE: a hit means \"worth a manual look\", not \"vulnerable\"."
        echo
    } >> "${out_file}"

    total=0
    while IFS='|' read -r label regex; do
        [[ -z "${label}" || "${label}" =~ ^[[:space:]]*# || -z "${regex}" ]] && continue
        # --exclude *.beautify.js: see scan_js_secrets for why. File types:
        # see scan_js_secrets for why this isn't hardcoded to *.js either.
        hits="$(grep -rEHnIoi "${secrets_scan_include_args[@]}" --exclude='*.beautify.js' "${regex}" "${scan_dir}" 2>/dev/null)"
        [[ -z "${hits}" ]] && continue
        while IFS= read -r line; do
            printf '%s:%s\n' "${label}" "${line}" >> "${out_file}"
            total=$((total+1))
        done <<< "${hits}"
    done < "${patterns_file}"

    if [[ "${total}" -gt 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} JS sinks: ${total} candidate(s) flagged → ${out_file}"
        {
            echo "JS injection-sink candidates for ${domain}: ${total}"
            echo "Report: ${out_file}"
            echo
            echo "Per-category counts:"
            grep -v '^#' "${out_file}" | grep -v '^$' | awk -F: '{print $1}' | sort | uniq -c | sort -rn
            echo
            echo "Top hits:"
            grep -v '^#' "${out_file}" | grep -v '^$' | head -n 30
            [[ "${total}" -gt 30 ]] && echo "... ($((total - 30)) more)"
        } | notify "${notify_options[@]}" -id "${channel}" > /dev/null 2>&1
    fi
}

# _jwt_b64url_decode — decode a single base64url segment (no external lib:
# base64 -d needs standard-alphabet, padded input, so translate -_ back to
# +/ and pad to a multiple of 4 first). Printed to stdout; caller redirects.
_jwt_b64url_decode(){
    local seg="$1"
    local pad=$(( (4 - ${#seg} % 4) % 4 ))
    seg="${seg//-/+}"
    seg="${seg//_/\/}"
    printf '%s%s' "${seg}" "$(printf '=%.0s' $(seq 1 "${pad}") 2>/dev/null)" | base64 -d 2>/dev/null
}

# jwt_analyze — item 0.5.5. Takes one JWT (as found by scan_js_secrets'
# JWT|... pattern row) and tries to turn "we found a token" into "here's
# what's wrong with it":
#   1. Decode header+payload (pure bash+base64, no JWT library) to read alg.
#   2. alg=RS256/ES256: look for the same host's own JWKS (the public key
#      an attacker would reuse as an HS256 secret in an algorithm-confusion
#      attack) at a small set of common well-known paths. If found, hands
#      the JWKS URL + header/payload to jwt_forge_confusion.py (real
#      crypto-library territory, not proportionate in bash), which does the
#      JWK->PEM conversion and forges a working HS256-signed token with it
#      — the forged token lands in webapp_jwt_forged_tokens.txt, ready for
#      manual confirmation against whatever endpoint actually consumes this
#      JWT (jwt_analyze() only knows the JWT and the JWKS host, not the
#      consuming endpoint, so it stops at producing the artifact).
#   3. alg=HS256: crack against collector_jwt_wordlist (short, curated —
#      hundreds of known-weak defaults, not millions of candidates),
#      computing HMAC-SHA256 per candidate via openssl and stopping at the
#      first signature match.
#
# Args:
#   $1 - the JWT itself (header.payload.signature)
#   $2 - output file (default: ${report_dir}/webapp_jwt_findings.txt)
# Output: appends one TAB-separated line per analyzed token:
#   <token truncated>\t<alg>\t<vulnerável-a>\t<secret-se-crackeado>
jwt_analyze(){
    local token="$1"
    local out_file="${2:-${report_dir}/webapp_jwt_findings.txt}"
    local header_b64 payload_b64 signature_b64 header_json alg
    local truncated vulneravel="none" secret_found=""

    [[ -z "${token}" ]] && return 0
    IFS='.' read -r header_b64 payload_b64 signature_b64 <<< "${token}"
    [[ -z "${header_b64}" || -z "${payload_b64}" || -z "${signature_b64}" ]] && return 0

    header_json="$(_jwt_b64url_decode "${header_b64}")"
    [[ -z "${header_json}" ]] && return 0
    alg="$(echo "${header_json}" | jq -r '.alg // empty' 2>/dev/null)"
    [[ -z "${alg}" ]] && return 0

    truncated="${token:0:40}...${token: -10}"

    case "${alg}" in
        RS256|ES256)
            local jwks_path jwks_host jwks_url jwks_status found_jwks=""
            # header_b64's signing host isn't known from the token alone —
            # the caller (scan_js_secrets, scanning JS already scoped to
            # ${domain}) only ever hands us tokens found under this run's
            # own target, so probe against the recon's own domain.
            local -a jwks_probe_paths=("/.well-known/jwks.json" "/jwks.json" "/.well-known/openid-configuration/jwks" "/oauth/jwks")
            for jwks_path in "${jwks_probe_paths[@]}"; do
                jwks_url="https://${domain}${jwks_path}"
                jwks_status="$(curl "${curl_options_fast[@]}" -o /dev/null -w '%{http_code}' "${jwks_url}" 2>>"${log_execution_file}")"
                if [[ "${jwks_status}" == "200" ]]; then
                    found_jwks="${jwks_url}"
                    break
                elif [[ "${jwks_status}" =~ ^5[0-9]{2}$ ]]; then
                    log_source_error "jwt_analyze" "JWKS probe ${jwks_url} returned HTTP ${jwks_status}"
                fi
            done
            if [[ -n "${found_jwks}" ]]; then
                # Found the public key material an algorithm-confusion attack
                # would reuse as an HS256 secret. jwt_forge_confusion.py does
                # the actual JWK->PEM conversion + HS256 forge (real
                # crypto-library work, not proportionate in bash) — this only
                # sends it the pieces it needs and reads back the forged
                # token, nothing is sent to the target itself.
                local forged_token
                forged_token="$(python3 "${collector_jwt_forge_script}" \
                    --jwks-url "${found_jwks}" --header-b64 "${header_b64}" --payload-b64 "${payload_b64}" \
                    2>>"${log_execution_file}")"
                if [[ -n "${forged_token}" ]]; then
                    vulneravel="algorithm-confusion-confirmed (forged HS256 token, see webapp_jwt_forged_tokens.txt)"
                    printf '%s\t%s\n' "${truncated}" "${forged_token}" >> "${report_dir}/webapp_jwt_forged_tokens.txt"
                else
                    vulneravel="algorithm-confusion-candidate (JWKS exposed at ${found_jwks}, forge failed — see log)"
                fi
            fi
            ;;
        HS256)
            local wordlist="${collector_jwt_wordlist}"
            if [[ ! -s "${wordlist}" ]]; then
                log_source_error "jwt_analyze" "wordlist missing: ${wordlist}"
            else
                local candidate candidate_sig signing_input
                signing_input="${header_b64}.${payload_b64}"
                while IFS= read -r candidate; do
                    [[ -z "${candidate}" || "${candidate}" =~ ^[[:space:]]*# ]] && continue
                    candidate_sig="$(printf '%s' "${signing_input}" \
                        | openssl dgst -sha256 -hmac "${candidate}" -binary 2>/dev/null \
                        | base64 | tr '+/' '-_' | tr -d '=')"
                    if [[ "${candidate_sig}" == "${signature_b64}" ]]; then
                        vulneravel="weak-hs256-secret"
                        secret_found="${candidate}"
                        break
                    fi
                done < "${wordlist}"
            fi
            ;;
        *)
            # alg none/unknown — nothing this function knows how to attack.
            ;;
    esac

    printf '%s\t%s\t%s\t%s\n' "${truncated}" "${alg}" "${vulneravel}" "${secret_found}" >> "${out_file}"
}

# keyhack_validate — item 0.5.6. Given a secret already found by
# scan_js_secrets (label + value), checks collector_keyhack_templates for a
# curl template registered under that same label and, if one exists, runs
# it to see whether the key is still live. This makes a LIVE authenticated
# call against a third-party provider using a credential found during
# recon — strictly more intrusive than passive detection — so it's gated
# behind collector_keyhack_validate ("no" by default, conf.d/functions.conf),
# same opt-in caution principle as item 1.5's dalfox/sqlmap step.
#
# Args:
#   $1 - secret label (must match a label in secrets.txt AND in
#        collector_keyhack_templates to do anything)
#   $2 - the secret value itself
#   $3 - output file (default: ${report_dir}/webapp_keyhack_results.txt)
# Output: appends one TAB-separated line per validated key:
#   <label>\t<key truncated>\t<status>
keyhack_validate(){
    local label="$1"
    local key="$2"
    local out_file="${3:-${report_dir}/webapp_keyhack_results.txt}"
    local templates_file="${collector_keyhack_templates}"
    local tpl_label tpl_cmd cmd http_status key_truncated verdict

    [[ -z "${label}" || -z "${key}" ]] && return 0
    [[ "${collector_keyhack_validate}" == "yes" ]] || return 0
    [[ -s "${templates_file}" ]] || { log_source_error "keyhack_validate" "templates file missing: ${templates_file}"; return 1; }

    while IFS='|' read -r tpl_label tpl_cmd; do
        [[ -z "${tpl_label}" || "${tpl_label}" =~ ^[[:space:]]*# || -z "${tpl_cmd}" ]] && continue
        [[ "${tpl_label}" == "${label}" ]] || continue

        cmd="${tpl_cmd//\{key\}/${key}}"
        echo "${cmd}" >> "${log_execution_file}"
        http_status="$(eval "${cmd}" 2>>"${log_execution_file}")"
        key_truncated="${key:0:8}...${key: -4}"

        case "${http_status}" in
            200|201|204) verdict="active" ;;
            401|403) verdict="invalid-or-revoked" ;;
            429) verdict="rate-limited (inconclusive)" ;;
            "") log_source_error "keyhack_validate" "${label}: request failed, no HTTP status" ; verdict="request-failed" ;;
            *) verdict="unexpected HTTP ${http_status}" ;;
        esac

        printf '%s\t%s\t%s\n' "${label}" "${key_truncated}" "${verdict}" >> "${out_file}"
        return 0
    done < "${templates_file}"
}

# extract_internal_packages — item 1.7, step 1. A separate pass over the JS
# corpus crawler_js already downloaded (webapp_js_dir), run after crawler_js
# finishes, rather than a line injected into its own download loop — same
# input scan_js_secrets/scan_js_params already scan, so this reads files
# that already exist on disk instead of hooking into crawler_js's live
# fetch path.
#
# Greps for require()/import references to a private npm scope
# (@<company>/<package>) — the common convention for an internal/private
# package name — and writes each unique package name found to
# webapp_internal_packages.txt. This alone isn't a finding; it's just the
# candidate list dependency_confusion_scan() below checks against the
# public registry.
#
# Args:
#   $1 - scan_dir (default: ${webapp_js_dir})
#   $2 - out_file (default: ${report_dir}/webapp_internal_packages.txt)
extract_internal_packages(){
    local scan_dir="${1:-${webapp_js_dir}}"
    local out_file="${2:-${report_dir}/webapp_internal_packages.txt}"

    [[ -d "${scan_dir}" ]] || return 0

    : > "${out_file}"
    grep -rEhoi --include='*.js' --exclude='*.beautify.js' \
        '(require\(|from)[[:space:]]*['\''"]@[a-z0-9][a-z0-9._-]*/[a-z0-9][a-z0-9._-]*' \
        "${scan_dir}" 2>/dev/null \
        | grep -Eo '@[a-z0-9][a-z0-9._-]*/[a-z0-9][a-z0-9._-]*' \
        | sort -u >> "${out_file}"

    if [[ -s "${out_file}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Dependency confusion: $(wc -l < "${out_file}" | tr -d ' ') internal package name(s) found → ${out_file}"
    fi
}

# dependency_confusion_scan — item 1.7, step 2. For each internal package
# name extract_internal_packages() found, checks whether that exact name is
# UNCLAIMED on the public npm registry (HTTP 404) — if so, someone could
# publish a malicious package under that name publicly, and a misconfigured
# build might resolve to it instead of the intended private package.
#
# Args:
#   $1 - packages_file (default: ${report_dir}/webapp_internal_packages.txt)
#   $2 - out_file (default: ${report_dir}/dependency_confusion_candidates.txt)
dependency_confusion_scan(){
    local packages_file="${1:-${report_dir}/webapp_internal_packages.txt}"
    local out_file="${2:-${report_dir}/dependency_confusion_candidates.txt}"
    local package_name status total

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Checking internal package names against the public npm registry... "

    if [[ ! -s "${packages_file}" ]]; then
        # No internal package names found is a normal, common outcome
        # (most JS corpora reference zero private-scope packages) — not
        # a failure, so nothing gets logged here.
        return 0
    fi

    : > "${out_file}"
    total=0
    while IFS= read -r package_name; do
        [[ -z "${package_name}" ]] && continue
        echo "curl -s -o /dev/null -w '%{http_code}' \"https://registry.npmjs.org/${package_name}\"" >> "${log_execution_file}"
        status="$(curl -s --connect-timeout 10 --max-time 20 -o /dev/null -w '%{http_code}' "https://registry.npmjs.org/${package_name}" 2>>"${log_execution_file}")"
        if [[ -z "${status}" ]]; then
            log_source_error "dependency_confusion_scan" "no HTTP status for ${package_name} (connection failure)"
            continue
        fi
        if [[ "${status}" == "404" ]]; then
            echo "${package_name}" >> "${out_file}"
            total=$((total+1))
        fi
    done < "${packages_file}"

    if [[ "${total}" -gt 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Dependency confusion: ${total} unclaimed package name(s) → ${out_file}"
        {
            echo "Dependency confusion candidates for ${domain}: ${total}"
            echo "Report: ${out_file}"
            echo
            head -n 30 "${out_file}"
            [[ "${total}" -gt 30 ]] && echo "... ($((total - 30)) more)"
        } | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
    fi
}
