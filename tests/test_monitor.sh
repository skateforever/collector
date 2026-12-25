#!/bin/bash
#############################################################
# DNS monitoring modules (-dh dns-history / -fs fdns-        #
# snapshot) — helpers that do not need network access:      #
# run dirs, recon seeding and the run summary.              #
#############################################################

test_run_dir_helpers_build_history_and_fdns_dirs(){
    t_db_env db_usage.sh dns_history.sh fdns_snapshot.sh
    domain="example.com"
    date_recon="20260101"
    assert_eq "$(dns_history_run_dir)" "${output_dir}/example.com/history_20260101" "history run dir"
    assert_eq "$(fdns_snapshot_run_dir)" "${output_dir}/example.com/fdns_20260101" "fdns run dir"
}

test_seed_merges_scoped_deduped_hosts(){
    have_fts5 || return 0
    t_db_env db_usage.sh dns_history.sh fdns_snapshot.sh
    local out rc expected
    domain="example.com"
    db_ensure >/dev/null 2>&1
    sqlite3 "${collector_db}" "
INSERT INTO targets (domain) VALUES ('example.com'), ('other.com');
INSERT INTO dns_history_hosts (domain,fqdn,first_seen_run_id,last_seen_run_id,first_seen_at,last_seen_at,source) VALUES
  ('example.com','api.example.com','history_20260101','history_20260101','t','t','observed'),
  ('example.com','dead.example.com','history_20251231','history_20251231','t','t','observed'),
  ('other.com','api.other.com','history_20260101','history_20260101','t','t','observed');
INSERT INTO fdns_snapshots (domain,snapshot_run_id,fqdn,rrtype,value,wildcard) VALUES
  ('example.com','fdns_20260101','snap.example.com','A','192.0.2.1',0),
  ('example.com','fdns_20260101','wc.example.com','A','192.0.2.2',1);"
    printf 'existing.example.com\napi.example.com\nnoise.other.com\n' > "${report_dir}/domains_found.txt"
    out="$(dns_history_seed_recon 2>&1)"
    rc=$?
    assert_rc 0 "${rc}" "seed must succeed"
    assert_contains "${out}" "3 host(s) from the monitor history merged into domains_found.txt" "merge summary"
    expected="$(printf '%s\n' api.example.com dead.example.com existing.example.com noise.other.com snap.example.com)"
    assert_eq "$(cat "${report_dir}/domains_found.txt")" "${expected}" "merged domains_found.txt"
}

test_seed_skips_wildcard_and_other_domain(){
    have_fts5 || return 0
    t_db_env db_usage.sh dns_history.sh fdns_snapshot.sh
    local content
    domain="example.com"
    db_ensure >/dev/null 2>&1
    sqlite3 "${collector_db}" "
INSERT INTO targets (domain) VALUES ('example.com'), ('other.com');
INSERT INTO dns_history_hosts (domain,fqdn,first_seen_run_id,last_seen_run_id,first_seen_at,last_seen_at,source) VALUES
  ('other.com','api.other.com','history_20260101','history_20260101','t','t','observed');
INSERT INTO fdns_snapshots (domain,snapshot_run_id,fqdn,rrtype,value,wildcard) VALUES
  ('example.com','fdns_20260101','wc.example.com','A','192.0.2.2',1);"
    printf 'existing.example.com\n' > "${report_dir}/domains_found.txt"
    dns_history_seed_recon >/dev/null 2>&1
    content="$(cat "${report_dir}/domains_found.txt")"
    assert_not_contains "${content}" "wc.example.com" "wildcard row must not be seeded"
    assert_not_contains "${content}" "api.other.com" "other domain must not be seeded"
    assert_contains "${content}" "existing.example.com" "existing entries kept"
}

test_seed_noop_when_db_missing(){
    have_fts5 || return 0
    t_db_env db_usage.sh dns_history.sh fdns_snapshot.sh
    local out rc
    domain="example.com"
    collector_db="${T_TMP}/missing.db"
    printf 'only.example.com\n' > "${report_dir}/domains_found.txt"
    out="$(dns_history_seed_recon 2>&1)"
    rc=$?
    assert_rc 0 "${rc}" "seed must be a no-op without a DB"
    assert_eq "$(cat "${report_dir}/domains_found.txt")" "only.example.com" "domains_found.txt untouched"
    assert_no_file "${collector_db}"
}

test_seed_noop_when_tables_missing(){
    have_fts5 || return 0
    t_db_env db_usage.sh dns_history.sh fdns_snapshot.sh
    local rc
    domain="example.com"
    sqlite3 "${collector_db}" "CREATE TABLE legacy (x INTEGER);" >/dev/null
    printf 'legacy.example.com\n' > "${report_dir}/domains_found.txt"
    dns_history_seed_recon >/dev/null 2>&1
    rc=$?
    assert_rc 0 "${rc}" "seed must be a no-op on a legacy DB"
    assert_eq "$(cat "${report_dir}/domains_found.txt")" "legacy.example.com" "domains_found.txt untouched"
}

test_summary_prints_monitor_row(){
    have_fts5 || return 0
    t_db_env db_usage.sh dns_history.sh fdns_snapshot.sh
    local out rc
    domain="example.com"
    date_recon="20260101"
    db_ensure >/dev/null 2>&1
    sqlite3 "${collector_db}" "INSERT OR REPLACE INTO monitor_runs (domain,run_id,module,run_date,status,counters) VALUES ('example.com','history_20260101','dns-history','20260101','finished','{\"hosts\":2,\"records\":5}');"
    out="$(run_summary_dns_monitor 2>&1)"
    rc=$?
    assert_rc 0 "${rc}" "summary must succeed"
    assert_contains "${out}" "Monitor Summary:" "summary header"
    assert_contains "${out}" "dns-history: history_20260101" "module row"
    assert_contains "${out}" "finished" "run status"
}

test_combined_modules_run_before_seed_and_organizing(){
    local f="${REPO_ROOT}/functions/domains_recon.sh"
    local join_line fs_line dh_line seed_line org_line
    join_line="$(grep -nE '^[[:space:]]*joining_subdomains[[:space:]]*$' "${f}" | head -1 | cut -d: -f1)"
    [[ -n "${join_line}" ]] || t_fail "joining_subdomains call not found"
    fs_line="$(awk -v j="${join_line}" 'NR>j && /fdns_snapshot_run$/ {print NR; exit}' "${f}")"
    dh_line="$(awk -v j="${join_line}" 'NR>j && /dns_history_run$/ {print NR; exit}' "${f}")"
    seed_line="$(awk -v j="${join_line}" 'NR>j && /^[[:space:]]*dns_history_seed_recon[[:space:]]*$/ {print NR; exit}' "${f}")"
    org_line="$(awk -v j="${join_line}" 'NR>j && /^[[:space:]]*organizing_subdomains / {print NR; exit}' "${f}")"
    [[ -n "${fs_line}" && -n "${dh_line}" && -n "${seed_line}" && -n "${org_line}" ]] || t_fail "could not locate combined hook lines (fs=${fs_line} dh=${dh_line} seed=${seed_line} org=${org_line})"
    [[ "${fs_line}" -lt "${dh_line}" ]] || t_fail "snapshot must run before history (fs=${fs_line} dh=${dh_line})"
    [[ "${dh_line}" -lt "${seed_line}" ]] || t_fail "modules must run before dns_history_seed_recon (dh=${dh_line} seed=${seed_line})"
    [[ "${seed_line}" -lt "${org_line}" ]] || t_fail "seed must run before organizing_subdomains (seed=${seed_line} org=${org_line})"
    return 0
}
