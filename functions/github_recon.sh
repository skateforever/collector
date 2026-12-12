#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * github_repos_scan_and_wordlist                        #
#   * github_secrets_scan                                   #
#   * github_wordlist_build                                 #
#                                                           #
#############################################################
#
# Lives in functions/, not sources/, specifically because it's called
# AFTER subdomains_recon() returns (functions/domains_recon.sh), not
# during it. github-src() (sources/github.sh, the actual code-search
# that fills ${tmp_dir}/github_output.json these functions read) stays a
# one-shot parallel worker like every other source — it's sourced inside
# subdomains_recon()'s `( source ... ) &` loop (functions/domains_sources.sh),
# a subshell per source. Functions defined inside that subshell don't
# survive it, which is exactly the bug this split fixes: before this file
# existed, these 3 functions lived in sources/github.sh itself and were
# lost the moment their subshell exited, so the caller's later
# `github_secrets_scan` call failed with "command not found" — confirmed
# live via a real collector-docker run. functions/*.sh files are all
# sourced once, up front, into the main shell (see collector's own
# bootstrap loop) — the right place for anything meant to be called
# after the parallel source batch completes.

# github_repos_scan_and_wordlist / github_secrets_scan / github_wordlist_build
# — item 1.8. github-src() only code-searches for mentions of the domain;
# it never looks AT a repo's own content. These reuse that same search
# output (${tmp_dir}/github_output.json) to go one step further: clone
# each distinct repo the search already surfaced and mine it.
#
# github_output.json is one JSON object per line (one per search page,
# appended as-is by github-src()'s loop) — not a single JSON document,
# so `jq -s` (slurp) is required to read it as an array of objects
# before pulling .items[].repository.full_name out.
#
# scan_js_secrets() (scans/js_scans.sh) is reused as-is against the
# cloned repo's working tree instead of a downloaded-JS directory — zero
# new secret-detection logic, per the item's own text. File-type coverage
# comes from collector_secrets_scan_extensions (conf.d/functions.conf),
# not hardcoded here.
github_repos_scan_and_wordlist(){
    [[ -z "${github_token}" ]] && return 0
    local search_output="${tmp_dir}/github_output.json"
    [[ -s "${search_output}" ]] || return 0

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Cloning GitHub repos from code-search hits for secrets + wordlist extraction... "

    local -a repos
    mapfile -t repos < <(jq -s -r '[.[] | .items[]?.repository.full_name] | unique[]' "${search_output}" 2>/dev/null)

    if [[ "${#repos[@]}" -eq 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} GitHub repo scan: no repos found in code-search results, skipping."
        return 0
    fi

    # Same spirit as github-src()'s own page cap (seq 1 10): bound how
    # much we clone per run. Cloning + scanning dozens of full repos
    # (even at --depth 1) is real time/bandwidth, and code search can
    # return results from a lot of distinct repos for a common domain
    # name. github_max_repos_clone lives in conf.d/functions.conf.
    if [[ "${#repos[@]}" -gt "${github_max_repos_clone:-15}" ]]; then
        repos=("${repos[@]:0:${github_max_repos_clone:-15}}")
    fi

    local secrets_out="${report_dir}/github_secrets_findings.txt"
    local wordlist_out="${report_dir}/github_derived_wordlist.txt"
    : > "${secrets_out}"
    : > "${wordlist_out}"

    local repo clone_dir repo_secrets_tmp
    for repo in "${repos[@]}"; do
        [[ -z "${repo}" || "${repo}" == "null" ]] && continue
        clone_dir="$(mktemp -d -t "collector_ghclone.XXXXXX")"
        # Cleanup runs even if this iteration errors out partway through —
        # files.sh already uses an EXIT trap for a comparable "always
        # clean up a shared resource" case (the /etc/hosts restore), same
        # idea applied here per-clone instead of once-per-run.
        trap 'rm -rf "${clone_dir}"' RETURN

        echo "git clone --depth 1 https://[REDACTED]@github.com/${repo}.git ${clone_dir}" >> "${log_execution_file}"
        if ! git clone --depth 1 --quiet "https://${github_token}@github.com/${repo}.git" "${clone_dir}" >> "${log_execution_file}" 2>&1; then
            log_source_error "github_repos_scan_and_wordlist" "git clone failed for ${repo}"
            rm -rf "${clone_dir}"
            trap - RETURN
            continue
        fi

        # --- secrets: reuse scan_js_secrets() against the clone instead
        # of the browser-downloaded JS corpus it normally scans. ---
        repo_secrets_tmp="$(mktemp -t collector_ghsecrets.XXXXXX)"
        scan_js_secrets "${clone_dir}" "${repo_secrets_tmp}"
        if [[ -s "${repo_secrets_tmp}" ]]; then
            grep -v '^#' "${repo_secrets_tmp}" | grep -v '^$' | sed "s|^|${repo}:|" >> "${secrets_out}"
        fi
        rm -f "${repo_secrets_tmp}"

        # --- wordlist: cheap identifier extraction, not a real tokenizer.
        # Function/variable names and route-like strings only — enough to
        # feed -ww the same way any operator wordlist already does. ---
        grep -rhoE '\b(function|const|let|var|def|class)[[:space:]]+[A-Za-z_][A-Za-z0-9_]*' \
            --include='*.js' --include='*.py' --include='*.ts' "${clone_dir}" 2>/dev/null \
            | awk '{print $NF}' >> "${wordlist_out}"
        grep -rhoE "[\"']/[A-Za-z0-9_/-]+[\"']" \
            --include='*.js' --include='*.py' --include='*.ts' "${clone_dir}" 2>/dev/null \
            | tr -d "\"'" >> "${wordlist_out}"

        rm -rf "${clone_dir}"
        trap - RETURN
        sleep 1
    done

    sort -u -o "${wordlist_out}" "${wordlist_out}"
    [[ -s "${secrets_out}" ]] || rm -f "${secrets_out}"

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} GitHub repo scan done → ${secrets_out} / ${wordlist_out}"
}

github_secrets_scan(){
    github_repos_scan_and_wordlist
}

github_wordlist_build(){
    # github_repos_scan_and_wordlist() already does both in one
    # clone-per-repo pass (cloning every repo twice — once for secrets,
    # once for the wordlist — would double the network/disk cost for no
    # benefit, since both steps read the exact same checkout). This
    # function exists as item 1.8's own named entry point; calling it
    # alone still gets the combined pass, same as github_secrets_scan()
    # above, rather than silently no-op-ing or duplicating work.
    github_repos_scan_and_wordlist
}
