#!/bin/bash
#############################################################
# Pure helper functions: utils.sh helpers plus diff.sh's    #
# baseline lookup, generic diff and ignore rules.           #
# Filesystem only — no network, no notify binary needed.    #
#############################################################

test_escape_domain_re_escapes_dots(){
    load_env diff.sh
    assert_eq "$(escape_domain_re "api.sub.example.com")" 'api\.sub\.example\.com' "escape_domain_re"
}

test_count_lines_counts_missing_empty_and_real(){
    load_env diff.sh
    t_tmpdir
    assert_eq "$(count_lines "${T_TMP}/nope.txt")" "0" "missing file counts 0"
    : > "${T_TMP}/empty.txt"
    assert_eq "$(count_lines "${T_TMP}/empty.txt")" "0" "empty file counts 0"
    printf 'a\nb\nc\n' > "${T_TMP}/three.txt"
    assert_eq "$(count_lines "${T_TMP}/three.txt" | tr -d ' ')" "3" "three lines"
}

test_validate_ipv4_file_drops_invalid_entries(){
    load_env
    t_tmpdir
    local out rc
    printf 'good.example.com 192.0.2.10\nbad.example.com not-an-ip\n' > "${T_TMP}/ips.txt"
    out="$(validate_ipv4_file "${T_TMP}/ips.txt" 2>&1)"
    rc=$?
    assert_rc 0 "${rc}" "validate_ipv4_file must succeed"
    assert_contains "$(printf '%s' "${out}" | tr -d ' ')" "1/2invalidentries." "invalid count reported"
    assert_eq "$(cat "${T_TMP}/ips.txt")" "good.example.com 192.0.2.10" "invalid entry removed"
}

test_diff_apply_ignore_drops_blocklisted_names(){
    t_db_env db_usage.sh diff.sh
    local out
    domain="example.com"
    mkdir -p "${output_dir}/example.com"
    printf '# comment\n\nskip.example.com\n' > "${output_dir}/example.com/domains_ignore.txt"
    out="$(printf 'keep.example.com\nskip.example.com\n' | diff_apply_ignore)"
    assert_eq "keep.example.com" "${out}" "blocklisted name removed"
}

test_diff_locate_baseline_skips_todays_run(){
    t_db_env db_usage.sh diff.sh
    domain="example.com"
    date_recon="20260103"
    mkdir -p "${output_dir}/example.com/recon_20260101/report" "${output_dir}/example.com/recon_20260102/report"
    printf 'old.example.com\n' > "${output_dir}/example.com/recon_20260101/report/domains_found.txt"
    printf 'api.example.com\ngone.example.com\n' > "${output_dir}/example.com/recon_20260102/report/domains_found.txt"
    printf 'api.example.com\nnew.example.com\n' > "${report_dir}/domains_found.txt"
    assert_eq "$(diff_locate_baseline domains_found.txt)" "${output_dir}/example.com/recon_20260102/report/domains_found.txt" "baseline must be the previous run, not today's"
}

test_diff_file_writes_added_and_removed(){
    local out rc content
    t_db_env db_usage.sh diff.sh
    domain="example.com"
    date_recon="20260103"
    mkdir -p "${output_dir}/example.com/recon_20260102/report"
    printf 'api.example.com\ngone.example.com\n' > "${output_dir}/example.com/recon_20260102/report/domains_found.txt"
    printf 'api.example.com\nnew.example.com\n' > "${report_dir}/domains_found.txt"
    out="$(diff_file subdomains "${report_dir}/domains_found.txt" "${report_dir}/domains_diff.txt" 10 2>&1)"
    rc=$?
    assert_rc 0 "${rc}" "diff_file must succeed"
    assert_file "${report_dir}/domains_diff.txt"
    content="$(cat "${report_dir}/domains_diff.txt")"
    assert_contains "${content}" "Added since recon_20260102" "added section"
    assert_contains "${content}" "new.example.com" "added entry"
    assert_contains "${content}" "Removed since recon_20260102" "removed section"
    assert_contains "${content}" "gone.example.com" "removed entry"
    assert_not_contains "${content}" "api.example.com" "unchanged entry must not appear"
}

test_get_user_agent_returns_ua(){
    load_env
    local ua
    command -v shuf >/dev/null 2>&1 || return 0
    ua="$(get_user_agent)"
    [[ -n "${ua}" ]] || t_fail "get_user_agent must not be empty"
}

test_log_source_error_writes_log_line(){
    load_env
    t_tmpdir
    log_execution_file="${T_TMP}/collector.log"
    : > "${log_execution_file}"
    log_source_error censys "HTTP 401"
    assert_contains "$(cat "${log_execution_file}")" "[source-error] censys: HTTP 401" "source error line"
}

test_banner_prints_brand(){
    load_env usage.sh
    local out rc
    out="$(banner 2>&1)"
    rc=$?
    assert_rc 0 "${rc}" "banner must succeed"
    assert_contains "${out}" "by skate4ever" "banner signature"
}
