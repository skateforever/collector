#!/bin/bash
#############################################################
# The domain recon execution file                           #
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * domains_recon                                         #
#                                                           #
############################################################# 

dns_parallel_worker(){
    local worker_id="$1"
    local chunk_file="$2"
    local domain="$3"
    local report_dir="$4"
    local IPv4_regex="$5"

    while IFS= read -r host; do
        [[ -z "${host}" ]] && continue

        if ! grep -qEi "(\.${domain}$|^${domain}$)" <<< "${host}"; then
            continue
        fi

        local ip
        ip="$(dig_safe A "${host}" | grep -Eo "${IPv4_regex}" | head -1)"

        if [[ -n "${ip}" ]]; then
            echo "${host}"$'\t'"${ip}" >> "${report_dir}/domains_external_ipv4_${worker_id}.tmp"
            echo "${host}" >> "${report_dir}/domains_alive_${worker_id}.tmp"
            echo "${ip}" >> "${report_dir}/infra_ipv4_${worker_id}.tmp"
        fi
    done < "${chunk_file}"
}

merge_parallel_dns_results(){
    local report_dir="$1"
    local file_prefix="$2"

    cat "${report_dir}/${file_prefix}"_*.tmp 2>/dev/null >> "${report_dir}/${file_prefix}.txt"
    rm -f "${report_dir}/${file_prefix}"_*.tmp 2>/dev/null
    sort -u -o "${report_dir}/${file_prefix}.txt" "${report_dir}/${file_prefix}.txt"
}

# _webapp_enum_merged_urls — merges every non-empty file passed in into one
# deduplicated file at ${tmp_dir}/webapp_enum_merged_urls.txt, echoing its
# path (nothing, and no file left behind, if every input was empty/missing).
#
# docs/TODO.md item 2: both webapp_enum_check blocks below (and
# url_recon.sh's own copy of the same shape) used to loop over
# webapp_consolidated.txt/robots_urls.txt/sitemap_urls.txt SEPARATELY,
# calling the same crawler/scan functions once per file. That wasn't just
# 3x slower (nuclei_scan() re-runs `nuclei -update`/`-update-templates`
# every call) — it silently LOST findings: webapp_reflection_scan(),
# webapp_open_redirect_confirm() and webapp_xss_confirm() (functions/
# webapp_crawler.sh) all truncate their own output file (`: > file`) at
# the top of every call, so only whichever file the loop processed LAST
# (sitemap_urls.txt) survived in the final artifact — the candidates/
# confirmations found while processing webapp_consolidated.txt and
# robots_urls.txt existed on disk during that iteration (webapp_xss_confirm/
# webapp_sqli_confirm, when -wxc is on, did see them) but were gone by the
# time the run finished. Merging first makes every one of those calls a
# single pass over the union of URLs, so the final artifact actually holds
# every finding instead of just the last file's.
_webapp_enum_merged_urls(){
    local merged="${tmp_dir}/webapp_enum_merged_urls.txt"
    local merged_tmp="${tmp_dir}/webapp_enum_merged_urls.tmp"
    local f
    : > "${merged_tmp}"
    for f in "$@"; do
        [[ -s "${f}" ]] && cat "${f}" >> "${merged_tmp}"
    done
    if [[ -s "${merged_tmp}" ]]; then
        sort -u -o "${merged}" "${merged_tmp}"
        rm -f "${merged_tmp}"
        echo "${merged}"
    else
        rm -f "${merged_tmp}"
    fi
}

domains_recon(){
    (# Show the directory structure
    cleanup_on_exit(){
        # $$ inside a subshell is still the TOP-LEVEL collector process's
        # pid — bash never gives a subshell a new one, that's $BASHPID —
        # so `pkill -P $$` here was targeting every direct child of
        # collector itself, not of this subshell. That includes this
        # subshell's own pipe sibling: domains_recon()'s body is
        # `(...) | tee -a "${log_execution_file}"`, and since domains_recon
        # is called directly (no extra subshell wrapping it in collector),
        # both the subshell AND that tee are direct children of collector
        # — so this was killing the very tee process piping this
        # subshell's own output to the log, right as this trap fires on
        # exit. That's the concrete, reproduced source of the bare
        # "Terminated" showing up mid-run: tee dying via SIGTERM, in the
        # exact spot every report of it pointed to.
        #
        # $BASHPID is this subshell's own, real pid — pkill -P against it
        # only reaches processes this subshell itself actually spawned
        # (vhost_probe/spider background workers), which is what this was
        # always meant to clean up.
        exec 2>/dev/null

        rm -f "${tmp_dir}"/vhost_pair_*.tmp 2>/dev/null
        rm -f "${tmp_dir}"/vhost_probe_worker_*.tmp 2>/dev/null
        rm -f "${tmp_dir}"/vhost_probe_chunk_* 2>/dev/null
        rm -f "${tmp_dir}"/spider_chunk_* 2>/dev/null
        rm -rf "${tmp_dir}"/resolve_* 2>/dev/null
        rm -f "${tmp_dir}"/alive_sorted.tmp 2>/dev/null

        local _eod_child
        local -a _eod_signaled=()
        for _eod_child in $(pgrep -P "${BASHPID}" 2>/dev/null); do
            kill -TERM "${_eod_child}" 2>/dev/null
            _eod_signaled+=("${_eod_child}")
        done
        wait 2>/dev/null

        # Same reasoning as cleanup_global's own settle loop: a signaled
        # worker doing its own graceful shutdown can still be alive when
        # the `wait` above returns, and its eventual death then gets
        # reaped by bash's own bookkeeping at some later point outside any
        # redirect here — confirm each one is actually dead before this
        # trap (and the subshell it belongs to) finishes.
        local _eod_settle=0 _eod_still_alive
        while [[ "${_eod_settle}" -lt 5 ]]; do
            _eod_still_alive=0
            for _eod_child in "${_eod_signaled[@]}"; do
                kill -0 "${_eod_child}" 2>/dev/null && _eod_still_alive=1
            done
            [[ "${_eod_still_alive}" -eq 0 ]] && break
            sleep 1
            wait 2>/dev/null
            ((_eod_settle += 1))
        done

        sed -i '/# collector-vhosts-start/,/# collector-vhosts-end/d' /etc/hosts 2>/dev/null
        cleanup_etc_hosts 2>/dev/null
    }
    trap cleanup_on_exit EXIT

    echo "The directory structure you will have to work with, is..."
    echo " "
    echo "${output_dir}/${domain}"
    echo -e "└── $(basename "${recon_dir}")"
    echo -e "    ├── log (${yellow}log dir for collector script execution${reset})"
    echo -e "    ├── report (${yellow}adjust function output files${reset})"
    echo -e "    │   ├── scan (${yellow}scan dir output files${reset})"
    echo -e "    │   │   ├── nmap (${yellow}nmap executionr output files${reset})"
    echo -e "    │   │   ├── nuclei (${yellow}nuclei execution output files${reset})"
    echo -e "    │   │   └── shodan (${yellow}shodan execution output files${reset})"
    echo -e "    │   └── webapp (${yellow}webapp data dir for output files${reset})"
    echo -e "    │       ├── aquatone (${yellow}aquatone output files${reset})"
    echo -e "    │       ├── enum (${yellow}gobuster and dirsearch output${reset})"
    echo -e "    │       ├── javascript (${yellow}downloaded JS files to seek params and api keys${reset})"
    echo -e "    │       ├── params (${yellow}katana and waybackurl output${reset})"
    echo -e "    │       └── tech (${yellow}response headers for detection technologie using curl or httpx output${reset})"
    echo -e "    └── tmp (${yellow}subdomains recon tmp files${reset})"
    echo " "
    echo -e "${red}Attention:${reset} The output from all tools used here will be placed in background and treated later."
    echo -e "\t   If you need look the output in execution time, you need to \"tail\" the files."
    echo " "
    # Execute all functions
    message "${domain}" start

    # Only DNS monitoring modules (-dh / -fs): standalone (cron) mode —
    # no --recon and no webapp_* phase. Order as planned: snapshot first
    # (its universe feeds the history), then the history records today's
    # outcome. Both write to their own outputs/<domain>/{fdns,history}_*
    # dirs and to the monitor tables in collector-results.
    if [[ ( "${dnshistory_check}" == "yes" || "${fdnssnapshot_check}" == "yes" ) && \
          "${recon_check}" != "yes" && "${webapp_discovery_check}" != "yes" && \
          "${webapp_crawler_check}" != "yes" && "${webapp_scan_check}" != "yes" && \
          "${webapp_enum_check}" != "yes" ]]; then
        local _monitor_rc=0
        if [[ "${fdnssnapshot_check}" == "yes" ]]; then
            fdns_snapshot_run || _monitor_rc=1
        fi
        if [[ "${dnshistory_check}" == "yes" ]]; then
            dns_history_run || _monitor_rc=1
        fi
        if [[ "${_monitor_rc}" -ne 0 ]]; then
            message "${domain}" failed
            exit 1
        fi
        run_summary_dns_monitor
        start_web_report
        start_mcp_server
        message "${domain}" finished
        exit 0
    fi

    # Only web app discovery
    if [[ "${webapp_discovery_check}" == "yes" ]] && [[ -s "${report_dir}/domains_alive.txt" ]] && \
        [[ "${recon_check}" != "yes" ]]; then
          webapp_alive "${domain}" "${report_dir}/domains_alive.txt"
          webapp_risky_content_scan "${domain}" "${report_dir}/domains_alive.txt"
          webapp_exposure_scan "${domain}" "${report_dir}/domains_alive.txt" "${collector_saas_fingerprints}"
          graphql_introspection_scan "${domain}" "${report_dir}/domains_alive.txt"
          mcp_exposure_scan "${domain}" "${report_dir}/domains_alive.txt"
          webapp_security_headers_scan "${domain}" "${report_dir}/domains_alive.txt"
          webapp_cors_scan "${domain}" "${report_dir}/domains_alive.txt"
          webapp_http_methods_scan "${domain}" "${report_dir}/domains_alive.txt"
          build_consolidated_urls
          webapp_tech "${domain}" "${report_dir}/webapp_consolidated.txt"
          emails_recon
          diff_artifacts
          # build_llm_prompt MUST run before record_history: the latter
          # decides status=finished only when llm-prompt.txt exists on disk.
          build_llm_prompt
          build_llm_json
          record_history
          db_usage
          run_summary "${domain}"
          # start_web_report before message(): the dashboard's own
          # "is up" line should read before the run's "finished!"
          # verdict, not after — see the matching note at this
          # function's tail (around diff_artifacts/build_llm_prompt/...)
          # for why this ordering doesn't reintroduce the delay a
          # prior fix addressed (start_web_report returns synchronously
          # once gunicorn is confirmed alive; the dashboard's own
          # "accept connections, then block" phase only begins later,
          # in collector's _collector_hold_for_dashboard, after this
          # whole exit 0 has already returned control there).
          start_web_report
          # start_mcp_server AFTER start_web_report: when both -ru and -mu
          # accompany a recon, the dashboard's own "is up" line is meant
          # to read first (see this function's --mcp-up sibling note
          # above, for web-report) — same reasoning extends to the MCP
          # server's own announcement.
          start_mcp_server
          message "${domain}" finished
          exit 0
    fi

    # Only web app crawler
    if [[ "${webapp_crawler_check}" == "yes" ]] && [[ -s "${report_dir}/webapp_consolidated.txt" ]] && \
        [[ "${recon_check}" == "no" || -z "${recon_check}" ]]; then
          crawler_js "${domain}" "${report_dir}/webapp_consolidated.txt"
          crawler_params "${domain}" "${report_dir}/webapp_consolidated.txt"
          extract_internal_packages
          dependency_confusion_scan
          webapp_reflection_scan "${report_dir}/webapp_consolidated.txt"
          webapp_open_redirect_confirm "${report_dir}/webapp_consolidated.txt"
          if [[ "${webapp_xss_confirm_check}" == "yes" ]]; then
              webapp_xss_confirm
              webapp_sqli_confirm
          fi
          source "${collector_path}/sources/spider.sh"
          spider_src "${report_dir}/webapp_consolidated.txt"
          if [[ -s "${tmp_dir}/spider_output.tmp" ]]; then
              grep -Ei "(\.${domain}$|^${domain}$)" "${tmp_dir}/spider_output.tmp" \
                  | sort -u >> "${report_dir}/domains_found.txt"
              sort -u -o "${report_dir}/domains_found.txt" "${report_dir}/domains_found.txt"
          fi
          diff_artifacts
          build_llm_prompt
          build_llm_json
          record_history
          db_usage
          run_summary "${domain}"
          # See the ordering note in the "Only web app discovery" branch
          # above — same reasoning.
          start_web_report
          start_mcp_server
          message "${domain}" finished
          exit 0
    fi

    # Only web app scan
    if [[ "${webapp_scan_check}" == "yes" ]] && [[ -s "${report_dir}/webapp_consolidated.txt" ]] && \
        [[ "${recon_check}" == "no" || -z "${recon_check}" ]]; then
          echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Initializing the web application scan..."
	  echo -e "\t\t    ${red}Warning:${reset} It can take a long time to execute the scan functions!"
          nuclei_scan "${domain}" "${report_dir}/webapp_consolidated.txt"
          nuclei_scan_by_stack "${domain}" "${report_dir}/webapp_consolidated.txt"
          nuclei_cve_enrich
          #acunetix_scan "${domain}" "${report_dir}/webapp_consolidated.txt"
          diff_artifacts
          build_llm_prompt
          build_llm_json
          record_history
          db_usage
          run_summary "${domain}"
          # See the ordering note in the "Only web app discovery" branch
          # above — same reasoning.
          start_web_report
          start_mcp_server
          message "${domain}" finished
          exit 0
    fi

    # Only web app enum — mirrors the webapp_enum_check block nested
    # inside "Only recon discovery" below (around build_consolidated_urls/
    # webapp_tech), but as its own standalone resume entry point: the
    # other three "Only web app X" blocks above (discovery/crawler/scan)
    # already work without -r|--recon as long as their own input file
    # exists; -we had no such path and silently did nothing when passed
    # alone, since webapp_enum_check was only ever checked inside the
    # recon_check=="yes" branch.
    if [[ "${webapp_enum_check}" == "yes" ]] && [[ -s "${report_dir}/webapp_consolidated.txt" ]] && \
        [[ "${recon_check}" == "no" || -z "${recon_check}" ]]; then
          webapp_enum "${domain}" "${report_dir}/webapp_consolidated.txt"
          robots_txt
          [[ -s "${report_dir}/robots_urls.txt" ]] && webapp_enum "${domain}" "${report_dir}/robots_urls.txt"
          # sitemap_xml runs AFTER robots_txt so it can pick up any
          # "Sitemap: <url>" hints captured in the robots bodies — same
          # ordering as the recon+enum combined path below.
          sitemap_xml "${report_dir}/webapp_consolidated.txt"
          [[ -s "${report_dir}/sitemap_urls.txt" ]] && webapp_enum "${domain}" "${report_dir}/sitemap_urls.txt"

          local merged_urls
          merged_urls="$(_webapp_enum_merged_urls "${report_dir}/webapp_consolidated.txt" "${report_dir}/robots_urls.txt" "${report_dir}/sitemap_urls.txt")"
          if [[ -n "${merged_urls}" ]]; then
              aquatone_screenshot "${domain}" "${merged_urls}"
              if [[ "${webapp_crawler_check}" == "yes" ]]; then
                  crawler_js "${domain}" "${merged_urls}"
                  crawler_params "${domain}" "${merged_urls}"
                  webapp_reflection_scan "${merged_urls}"
                  webapp_open_redirect_confirm "${merged_urls}"
                  if [[ "${webapp_xss_confirm_check}" == "yes" ]]; then
                      webapp_xss_confirm
                      webapp_sqli_confirm
                  fi
              fi
              if [[ "${webapp_scan_check}" == "yes" ]]; then
                  echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Initializing the web application scan..."
                  echo -e "\t\t    ${red}Warning:${reset} It can take a long time to execute the scan functions!"
                  nuclei_scan "${domain}" "${merged_urls}"
                  nuclei_scan_by_stack "${domain}" "${merged_urls}"
                  nuclei_cve_enrich
              fi
          fi
          if [[ "${webapp_crawler_check}" == "yes" ]]; then
              extract_internal_packages
              dependency_confusion_scan
          fi
          git_rebuild
          diff_artifacts
          build_llm_prompt
          build_llm_json
          record_history
          db_usage
          run_summary "${domain}"
          # See the ordering note in the "Only web app discovery" branch
          # above — same reasoning.
          start_web_report
          start_mcp_server
          message "${domain}" finished
          exit 0
    fi

    # Only recon discovery (domain and subdomains)
    if [[ "${recon_check}" == "yes" ]]; then
        subdomains_recon
        # github_secrets_scan()/github_wordlist_build() (item 1.8) consume
        # ${tmp_dir}/github_output.json, which github-src() (sourced inside
        # subdomains_recon() above) just populated — must run right after,
        # before joining_subdomains() moves on to the next stage. Both
        # names call the same combined clone-scan-wordlist pass internally
        # (one clone per repo, not two), so only one needs to run here.
        github_secrets_scan
        joining_subdomains
        # -dh/-fs combined with --recon: run the monitoring modules here,
        # before seeding and before organizing_subdomains, so the names they
        # see today (history + CT/NSEC/wordlist universe) become recon
        # candidates and go through resolution/infra/takeover/vhost/webapp
        # in this same run. Snapshot first, history second — same order as
        # the standalone branch.
        [[ "${fdnssnapshot_check}" == "yes" ]] && fdns_snapshot_run
        [[ "${dnshistory_check}" == "yes" ]] && dns_history_run
        # hosts recorded by the -dh/-fs monitoring modules (including the
        # ones just run above) become recon candidates too
        dns_history_seed_recon
        diff_domains
        if [[ -s "${report_dir}/domains_diff.txt" ]]; then
            organizing_subdomains "${report_dir}/domains_diff.txt"
        else
            organizing_subdomains "${report_dir}/domains_found.txt"
        fi
        infra_data
        # Zero new scan, zero network call — infra_as.txt is already fully
        # written by infra_data() above by this point (asn_sweep/ptr_sweep
        # below only touch domains_found.txt/infra_ipv4.txt, never
        # infra_as.txt), so there's no reason to defer this past here.
        infra_cloud_provider_label

        # Subdomain takeover check — runs unconditionally for every --recon,
        # same as infra_data/nmap_scan/shodan_scan above (no dedicated flag,
        # same reasoning: it's cheap, read-only against domains_without_resolution.txt,
        # and relevant to any perimeter mapping regardless of whether
        # --webapp-discovery/--vhost-check also ran this time). Must run
        # here, before vhost_check below: vhost_check prunes confirmed
        # vhosts OUT of domains_without_resolution.txt, which would hide
        # them from takeover_scan if it ran after.
        takeover_scan "${domain}"

        # ASN/PTR sweep — moved here (instead of the early domains_sources.sh
        # loop) so it sweeps the ASN/netblock behind every infra IP infra_data
        # just aggregated into infra_ipv4.txt, not only the root domain's own
        # IP. joining_subdomains() already ran earlier and won't see these
        # output files, so new hits get merged into domains_found.txt and
        # re-resolved here directly — same pattern spider_src uses below.
        if [[ -s "${report_dir}/infra_ipv4.txt" ]]; then
            source "${collector_path}/sources/asn-sweep.sh"
            asn_sweep "${report_dir}/infra_ipv4.txt"
            source "${collector_path}/sources/ptr-sweep.sh"
            ptr_sweep "${report_dir}/infra_ipv4.txt"
            cat "${tmp_dir}/asn_sweep_output.tmp" "${tmp_dir}/ptr_sweep_output.tmp" 2>/dev/null \
                | grep -Ei "(\.${domain}$|^${domain}$)" | sort -u > "${tmp_dir}/asn_ptr_sweep_new.tmp"
            if [[ -s "${tmp_dir}/asn_ptr_sweep_new.tmp" ]]; then
                cat "${tmp_dir}/asn_ptr_sweep_new.tmp" >> "${report_dir}/domains_found.txt"
                sort -u -o "${report_dir}/domains_found.txt" "${report_dir}/domains_found.txt"
                local num_workers=20 pids=() chunk_id
                # -d: numeric suffixes (00, 01, ...) — split's default is
                # alphabetic (aa, ab, ...), which never matches the ${i}
                # lookup below and silently drops every chunk (worker reads
                # from a file that was never created).
                split -d -n l/${num_workers} "${tmp_dir}/asn_ptr_sweep_new.tmp" "${tmp_dir}/asn_ptr_sweep_chunk_"
                for ((i=0; i<num_workers; i++)); do
                    printf -v chunk_id '%02d' "${i}"
                    dns_parallel_worker "$i" "${tmp_dir}/asn_ptr_sweep_chunk_${chunk_id}" \
                        "${domain}" "${report_dir}" "${IPv4_regex}" &
                    pids+=($!)
                done
                for pid in "${pids[@]}"; do
                    wait "$pid" 2>/dev/null
                done
                merge_parallel_dns_results "${report_dir}" "domains_external_ipv4"
                merge_parallel_dns_results "${report_dir}" "domains_alive"
                merge_parallel_dns_results "${report_dir}" "infra_ipv4"
            fi
            rm -f "${tmp_dir}/asn_ptr_sweep_new.tmp" "${tmp_dir}"/asn_ptr_sweep_chunk_* 2>/dev/null
        fi

        nmap_scan
        shodan_scan
        s3_bucket_scan "${domain}"
        if [[ "${webapp_discovery_check}" == "yes" ]]; then
            webapp_alive "${domain}" "${report_dir}/domains_alive.txt"
            # All three scan the same domains_alive.txt webapp_alive just
            # used — 0.5.3 greps response bodies for generic risk signals,
            # 2.5/2.6 probe SaaS/AEM misconfiguration fingerprints, 1.1
            # probes for GraphQL introspection. None depend on
            # webapp_consolidated.txt (built later, after vhost_check/
            # vhost_probe), so they run right here, same gate as webapp_alive.
            webapp_risky_content_scan "${domain}" "${report_dir}/domains_alive.txt"
            webapp_exposure_scan "${domain}" "${report_dir}/domains_alive.txt" "${collector_saas_fingerprints}"
            graphql_introspection_scan "${domain}" "${report_dir}/domains_alive.txt"
            mcp_exposure_scan "${domain}" "${report_dir}/domains_alive.txt"
            webapp_security_headers_scan "${domain}" "${report_dir}/domains_alive.txt"
            webapp_cors_scan "${domain}" "${report_dir}/domains_alive.txt"
            webapp_http_methods_scan "${domain}" "${report_dir}/domains_alive.txt"
            if [[ "${vhost_check_check}" == "yes" ]]; then
                source "${collector_path}/sources/vhost-check.sh"
                [[ -s "${report_dir}/domains_without_resolution.txt" ]] && [[ -s "${report_dir}/infra_ipv4.txt" ]] && \
                    vhost_check "${report_dir}/domains_without_resolution.txt" "${report_dir}/infra_ipv4.txt"
                # Merge vhost_check STRONG findings into domains_found.txt / domains_alive.txt.
                # The IP is already known (from infra_ipv4.txt), so pull it from etc_hosts_file.txt
                # (format: "ip\tvhost") rather than doing a fresh DNS lookup.
                if [[ -s "${tmp_dir}/vhost_subdomains_strong.tmp" ]]; then
                    awk '{print $1}' "${tmp_dir}/vhost_subdomains_strong.tmp" \
                        | grep -Ei "(\.${domain}$|^${domain}$)" | sort -u >> "${report_dir}/domains_found.txt"
                    sort -u -o "${report_dir}/domains_found.txt" "${report_dir}/domains_found.txt"

                    # Read ONLY strong vhosts (correct source) and lookup IP in etc_hosts_file.txt
                    while IFS= read -r vc_host; do
                        # Validate that it belongs to target domain (defense in depth)
                        if ! grep -qEi "(\.${domain}$|^${domain}$)" <<< "${vc_host}"; then
                            continue
                        fi

                        # Lookup IP in etc_hosts_file.txt
                        local vc_ip
                        vc_ip="$(grep -F "${vc_host}" "${report_dir}/etc_hosts_file.txt" | awk '{print $1}' | head -1)"

                        if [[ -n "${vc_ip}" ]]; then
                            echo "${vc_host}"$'\t'"${vc_ip}" >> "${report_dir}/domains_external_ipv4.txt"
                            echo "${vc_host}" >> "${report_dir}/domains_alive.txt"
                        fi
                    done < "${tmp_dir}/vhost_subdomains_strong.tmp"

                    sort -u -o "${report_dir}/domains_external_ipv4.txt" "${report_dir}/domains_external_ipv4.txt"
                    sort -u -o "${report_dir}/domains_alive.txt" "${report_dir}/domains_alive.txt"
                fi
            fi  # end vhost_check_check

            if [[ "${vhost_probe_check}" == "yes" ]]; then
                source "${collector_path}/sources/vhost-probe.sh"
                [[ -s "${report_dir}/infra_ipv4.txt" ]] && \
                    vhost_probe "${report_dir}/infra_ipv4.txt"
                # Merge vhost_probe findings into domains_found.txt and resolve new entries.
                # vhost_probe_output.tmp lines are "ip\tport\tscheme\thost\tsize\thash"
                # (since vhost_probe_persist_hits() already used every field to feed
                # etc_hosts_file.txt/vhost_urls.txt/vhost_probe_hits.txt directly) —
                # pull just the hostname (field 4) before matching/merging here.
                # dns_parallel_worker below only registers domains_alive.txt/
                # infra_ipv4.txt/domains_external_ipv4.txt for these hosts — it must
                # NOT also fabricate webapp_port_detect × host URLs into vhost_urls.txt
                # (a prior bug did exactly that, unconditionally, with zero port
                # reachability check, flooding webapp_consolidated.txt with false
                # positives). vhost_probe() already tested every port itself and
                # vhost_probe_persist_hits() already wrote the verified hits to
                # vhost_urls.txt; nothing more should be added here.
                if [[ -s "${tmp_dir}/vhost_probe_output.tmp" ]]; then
                    awk -F'\t' '{print $4}' "${tmp_dir}/vhost_probe_output.tmp" \
                        | grep -Ei "(\.${domain}$|^${domain}$)" \
                        | sort -u >> "${report_dir}/domains_found.txt"
                    sort -u -o "${report_dir}/domains_found.txt" "${report_dir}/domains_found.txt"
                    # Resolve new vhost_probe entries in parallel (10x speedup)
                    awk -F'\t' '{print $4}' "${tmp_dir}/vhost_probe_output.tmp" \
                        | grep -Ei "(\.${domain}$|^${domain}$)" \
                        | sort -u > "${tmp_dir}/vhost_probe_new.tmp"
                    if [[ -s "${tmp_dir}/vhost_probe_new.tmp" ]]; then
                        local num_workers=20 pids=() chunk_id

                        # -d: numeric suffixes (00, 01, ...) — split's default
                        # is alphabetic (aa, ab, ...), which never matches the
                        # ${i} lookup below and silently drops every chunk
                        # (worker reads from a file that was never created).
                        split -d -n l/${num_workers} "${tmp_dir}/vhost_probe_new.tmp" "${tmp_dir}/vhost_probe_chunk_"

                        for ((i=0; i<num_workers; i++)); do
                            printf -v chunk_id '%02d' "${i}"
                            dns_parallel_worker "$i" "${tmp_dir}/vhost_probe_chunk_${chunk_id}" \
                                "${domain}" "${report_dir}" "${IPv4_regex}" &
                            pids+=($!)
                        done

                        for pid in "${pids[@]}"; do
                            wait "$pid" 2>/dev/null
                        done

                        merge_parallel_dns_results "${report_dir}" "domains_external_ipv4"
                        merge_parallel_dns_results "${report_dir}" "domains_alive"
                        merge_parallel_dns_results "${report_dir}" "infra_ipv4"
                    fi
                fi
            fi  # end vhost_probe_check
            # Build the consolidated URL list once — after vhost_check and/or
            # vhost_probe (whichever ran, independently gated above) have
            # finished writing to vhost_urls.txt. The call that was previously
            # inside vhost_check() was removed so that probe hits are included
            # here in a single pass (F-05 fix).
            build_consolidated_urls
            webapp_tech "${domain}" "${report_dir}/webapp_consolidated.txt"
        fi
        emails_recon
        if [[ "${webapp_crawler_check}" == "yes" && "${webapp_enum_check}" != "yes" ]]; then
            if [[ "${webapp_discovery_check}" != "yes" ]]; then
                echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Warning: webapp_crawler_check requires webapp_discovery_check to build the URL list. Skipping crawler."
            else
                crawler_js "${domain}" "${report_dir}/webapp_consolidated.txt"
                crawler_params "${domain}" "${report_dir}/webapp_consolidated.txt"
                extract_internal_packages
                dependency_confusion_scan
                webapp_reflection_scan "${report_dir}/webapp_consolidated.txt"
                webapp_open_redirect_confirm "${report_dir}/webapp_consolidated.txt"
                if [[ "${webapp_xss_confirm_check}" == "yes" ]]; then
                    webapp_xss_confirm
                    webapp_sqli_confirm
                fi
                source "${collector_path}/sources/spider.sh"
                spider_src "${report_dir}/webapp_consolidated.txt"
                # Merge spider findings into domains_found.txt and resolve new entries
                if [[ -s "${tmp_dir}/spider_output.tmp" ]]; then
                    grep -Ei "(\.${domain}$|^${domain}$)" "${tmp_dir}/spider_output.tmp" \
                        | sort -u >> "${report_dir}/domains_found.txt"
                    sort -u -o "${report_dir}/domains_found.txt" "${report_dir}/domains_found.txt"
                    grep -Ei "(\.${domain}$|^${domain}$)" "${tmp_dir}/spider_output.tmp" \
                        | sort -u > "${tmp_dir}/spider_new.tmp"
                    if [[ -s "${tmp_dir}/spider_new.tmp" ]]; then
                        local num_workers=20 pids=() chunk_id

                        # -d: numeric suffixes (00, 01, ...) — split's default
                        # is alphabetic (aa, ab, ...), which never matches the
                        # ${i} lookup below and silently drops every chunk
                        # (worker reads from a file that was never created).
                        split -d -n l/${num_workers} "${tmp_dir}/spider_new.tmp" "${tmp_dir}/spider_chunk_"

                        for ((i=0; i<num_workers; i++)); do
                            printf -v chunk_id '%02d' "${i}"
                            dns_parallel_worker "$i" "${tmp_dir}/spider_chunk_${chunk_id}" \
                                "${domain}" "${report_dir}" "${IPv4_regex}" &
                            pids+=($!)
                        done

                        for pid in "${pids[@]}"; do
                            wait "$pid" 2>/dev/null
                        done

                        merge_parallel_dns_results "${report_dir}" "domains_external_ipv4"
                        merge_parallel_dns_results "${report_dir}" "domains_alive"
                        merge_parallel_dns_results "${report_dir}" "infra_ipv4"
                    fi
                fi
            fi
        fi
        if [[ "${webapp_scan_check}" == "yes" && "${webapp_enum_check}" != "yes" ]]; then
	    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Initializing the web application scan..."
	    echo -e "\t\t    ${red}Warning:${reset} It can take a long time to execute the scan functions!"
            nuclei_scan "${domain}" "${report_dir}/webapp_consolidated.txt"
            nuclei_scan_by_stack "${domain}" "${report_dir}/webapp_consolidated.txt"
            nuclei_cve_enrich
            #acunetix_scan "${domain}" "${report_dir}/webapp_consolidated.txt"
        fi
        # start_web_report before message() — see the ordering note in
        # the "Only web app discovery" branch above, same reasoning.
        [[ "${recon_check}" == "yes" && "${webapp_enum_check}" != "yes" ]] && \
            { diff_artifacts; build_llm_prompt; build_llm_json; record_history; db_usage; run_summary "${domain}"; start_web_report; start_mcp_server; message "${domain}" finished; exit 0; }
    fi

    if [[ "${webapp_enum_check}" == "yes" ]]; then
        webapp_enum "${domain}" "${report_dir}/webapp_consolidated.txt"
        robots_txt
        [[ -s "${report_dir}/robots_urls.txt" ]] && webapp_enum "${domain}" "${report_dir}/robots_urls.txt"
        # sitemap_xml runs AFTER robots_txt so it can pick up any
        # "Sitemap: <url>" hints captured in the robots bodies. The output
        # file ${report_dir}/sitemap_urls.txt is then treated exactly like
        # robots_urls.txt by the downstream loop.
        sitemap_xml "${report_dir}/webapp_consolidated.txt"
        [[ -s "${report_dir}/sitemap_urls.txt" ]] && webapp_enum "${domain}" "${report_dir}/sitemap_urls.txt"

        local merged_urls
        merged_urls="$(_webapp_enum_merged_urls "${report_dir}/webapp_consolidated.txt" "${report_dir}/robots_urls.txt" "${report_dir}/sitemap_urls.txt")"
        if [[ -n "${merged_urls}" ]]; then
            aquatone_screenshot "${domain}" "${merged_urls}"
            if [[ "${webapp_crawler_check}" == "yes" ]]; then
                crawler_js "${domain}" "${merged_urls}"
                crawler_params "${domain}" "${merged_urls}"
                webapp_reflection_scan "${merged_urls}"
                webapp_open_redirect_confirm "${merged_urls}"
                if [[ "${webapp_xss_confirm_check}" == "yes" ]]; then
                    webapp_xss_confirm
                    webapp_sqli_confirm
                fi
            fi
            if [[ "${webapp_scan_check}" == "yes" ]]; then
		    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Initializing the web application scan..."
		    echo -e "\t\t    ${red}Warning:${reset} It can take a long time to execute the scan functions!"
                nuclei_scan "${domain}" "${merged_urls}"
                nuclei_scan_by_stack "${domain}" "${merged_urls}"
                nuclei_cve_enrich
                #acunetix_scan "${domain}" "${merged_urls}"
            fi
        fi
        # Single pass over the whole accumulated webapp_js_dir once the loop
        # above is done crawling every URL-list file — crawler_js downloads
        # cumulatively across iterations, so running extract/scan per
        # iteration (like webapp_reflection_scan above, which is scoped to
        # one URL file) would just re-scan the same growing JS corpus.
        if [[ "${webapp_crawler_check}" == "yes" ]]; then
            extract_internal_packages
            dependency_confusion_scan
        fi
        git_rebuild
    fi
    # -dh/-fs without --recon that fell through to here (e.g. -we with no
    # webapp_consolidated.txt): the combined hook above only runs inside the
    # --recon branch.
    if [[ "${recon_check}" != "yes" ]]; then
        [[ "${fdnssnapshot_check}" == "yes" ]] && fdns_snapshot_run
        [[ "${dnshistory_check}" == "yes" ]] && dns_history_run
    fi
    diff_artifacts
    build_llm_prompt
    build_llm_json
    record_history
    db_usage
    run_summary "${domain}"
    # start_web_report before message() — see the ordering note in the
    # "Only web app discovery" branch above, same reasoning.
    start_web_report
    start_mcp_server
    message "${domain}" finished) 2>> "${log_execution_file}" | tee -a "${log_execution_file}"
    # The subshell above is a forked child — its own `exit 0`/`exit 1`
    # calls (early-return branches throughout this function) only ever
    # ended IT, not domains_recon() itself, so the caller in `collector`
    # was always getting whatever `tee`'s own exit status was (~always 0)
    # instead of what actually happened. PIPESTATUS[0] is the subshell's
    # real exit code, captured right after the pipe completes, in the
    # same function — the one place it's still reliably available.
    return "${PIPESTATUS[0]}"
}
