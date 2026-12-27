#!/bin/bash
#############################################################
# Configuration + results schema/DB helpers. Everything is  #
# sourced from conf.d and run against a temp DB built from  #
# the real schema — never outputs/ or support/database.     #
#############################################################

test_defaults_and_paths(){
    load_env
    assert_eq "${collector_path}" "${REPO_ROOT}" "collector_path"
    assert_eq "${output_dir}" "/opt/collector/outputs" "output_dir default"
    assert_eq "${collector_db}" "${REPO_ROOT}/support/database/collector-results" "collector_db default"
    assert_file "${collector_db_schema}"
    assert_eq "$(printf '%s' "${date_recon}" | grep -cE '^[0-9]{8}$')" "1" "date_recon must be YYYYMMDD"
}

test_ports_do_not_collide(){
    load_env
    if [[ "${web_report_container_port}" == "${collector_mcp_container_port}" ]]; then
        t_fail "dashboard and MCP container ports collide (${web_report_container_port})"
    fi
}

test_watch_interval_positive(){
    load_env
    [[ "${watch_interval_hours}" -gt 0 ]] || t_fail "watch_interval_hours=[${watch_interval_hours}]"
}

test_collector_platform_value(){
    load_env
    case "${collector_platform}" in
        auto|linux/amd64|linux/arm64) ;;
        *) t_fail "collector_platform has unexpected value '${collector_platform}'" ;;
    esac
}

test_curl_options_are_bounded(){
    load_env
    local joined
    joined="${curl_options[*]}"
    assert_contains "${joined}" "--connect-timeout" "curl_options must set a connect timeout"
    assert_contains "${joined}" "--max-time" "curl_options must set a max time"
}

test_ipv4_regex_accepts_and_rejects(){
    load_env
    if [[ "192.0.2.10" =~ ^${IPv4_regex}$ ]]; then :; else t_fail "IPv4_regex rejected 192.0.2.10"; fi
    if [[ "999.0.0.1" =~ ^${IPv4_regex}$ ]]; then t_fail "IPv4_regex accepted 999.0.0.1"; fi
    return 0
}

test_wordlists_are_arrays(){
    load_env
    case "$(declare -p dns_wordlists 2>/dev/null)" in
        "declare -a"*) ;;
        *) t_fail "dns_wordlists is not an array" ;;
    esac
    case "$(declare -p webapp_wordlists 2>/dev/null)" in
        "declare -a"*) ;;
        *) t_fail "webapp_wordlists is not an array" ;;
    esac
}

test_schema_applies_and_is_idempotent(){
    have_fts5 || return 0
    local err
    t_db_env db_usage.sh
    err="$(sqlite3 "${collector_db}" < "${collector_db_schema}" 2>&1)" || t_fail "first schema apply failed: ${err}"
    err="$(sqlite3 "${collector_db}" < "${collector_db_schema}" 2>&1)" || t_fail "second schema apply failed: ${err}"
}

test_schema_objects_present(){
    have_fts5 || return 0
    local obj
    t_db_env db_usage.sh
    sqlite3 "${collector_db}" < "${collector_db_schema}" >/dev/null 2>&1
    for obj in targets recon_runs findings assets monitor_runs dns_history_hosts dns_history_records fdns_snapshots correlated_domains search_index latest_run; do
        assert_eq "$(sqlite3 "${collector_db}" "SELECT COUNT(*) FROM sqlite_master WHERE name='${obj}';")" "1" "missing schema object ${obj}"
    done
    assert_eq "$(sqlite3 "${collector_db}" "SELECT type FROM sqlite_master WHERE name='latest_run';")" "view" "latest_run must be a view"
}

test_schema_cascade_deletes_monitor_rows(){
    have_fts5 || return 0
    local out
    t_db_env db_usage.sh
    sqlite3 "${collector_db}" < "${collector_db_schema}" >/dev/null 2>&1
    out="$(sqlite3 "${collector_db}" "PRAGMA foreign_keys=ON;
INSERT INTO targets (domain) VALUES ('a.example.com'), ('b.example.com');
INSERT INTO monitor_runs (domain,run_id,module) VALUES ('a.example.com','history_20260101','dns-history'),('b.example.com','history_20260101','dns-history');
INSERT INTO dns_history_hosts (domain,fqdn,first_seen_run_id,last_seen_run_id,first_seen_at,last_seen_at) VALUES ('a.example.com','x.a.example.com','r','r','t','t'),('b.example.com','x.b.example.com','r','r','t','t');
INSERT INTO dns_history_records (domain,fqdn,rrtype,value,first_seen_run_id,last_seen_run_id,first_seen_at,last_seen_at) VALUES ('a.example.com','x.a.example.com','A','192.0.2.1','r','r','t','t');
INSERT INTO fdns_snapshots (domain,snapshot_run_id,fqdn,rrtype,value) VALUES ('a.example.com','fdns_20260101','x.a.example.com','A','192.0.2.1');
INSERT INTO correlated_domains (domain,fqdn,score,level,first_seen_run_id,last_seen_run_id,first_seen_at,last_seen_at) VALUES ('a.example.com','b.example.com',90,'accepted','r','r','t','t');
DELETE FROM targets WHERE domain='a.example.com';
SELECT (SELECT COUNT(*) FROM monitor_runs WHERE domain='a.example.com')
   || '/' || (SELECT COUNT(*) FROM dns_history_hosts WHERE domain='a.example.com')
   || '/' || (SELECT COUNT(*) FROM dns_history_records WHERE domain='a.example.com')
   || '/' || (SELECT COUNT(*) FROM fdns_snapshots WHERE domain='a.example.com')
   || '/' || (SELECT COUNT(*) FROM correlated_domains WHERE domain='a.example.com')
   || '/' || (SELECT COUNT(*) FROM dns_history_hosts WHERE domain='b.example.com');")"
    assert_eq "${out}" "0/0/0/0/0/1" "FK cascade from targets"
}

test_sql_escape_doubles_quotes(){
    load_env db_usage.sh
    assert_eq "$(sql_escape "o'brien.example.com")" "o''brien.example.com" "sql_escape"
}

test_db_ensure_creates_db_from_schema(){
    have_fts5 || return 0
    local rc
    t_db_env db_usage.sh
    db_ensure
    rc=$?
    assert_rc 0 "${rc}" "db_ensure must succeed"
    assert_file "${collector_db}"
    assert_eq "$(sqlite3 "${collector_db}" "SELECT COUNT(*) FROM sqlite_master WHERE name='monitor_runs';")" "1" "schema loaded by db_ensure"
}

test_db_delete_domains_removes_rows_and_outputs(){
    have_fts5 || return 0
    local out rc
    t_db_env db_usage.sh
    db_ensure >/dev/null 2>&1
    sqlite3 "${collector_db}" "
INSERT INTO targets (domain) VALUES ('del.example.com'), ('keep.example.com');
INSERT INTO recon_runs (domain,run_id,run_date) VALUES ('del.example.com','recon_20260101','2026-01-01');
INSERT INTO monitor_runs (domain,run_id,module) VALUES ('del.example.com','history_20260101','dns-history');
INSERT INTO dns_history_hosts (domain,fqdn,first_seen_run_id,last_seen_run_id,first_seen_at,last_seen_at) VALUES ('del.example.com','x.del.example.com','r','r','t','t'),('keep.example.com','x.keep.example.com','r','r','t','t');
INSERT INTO dns_history_records (domain,fqdn,rrtype,value,first_seen_run_id,last_seen_run_id,first_seen_at,last_seen_at) VALUES ('del.example.com','x.del.example.com','A','192.0.2.1','r','r','t','t');
INSERT INTO fdns_snapshots (domain,snapshot_run_id,fqdn,rrtype,value) VALUES ('del.example.com','fdns_20260101','x.del.example.com','A','192.0.2.1');
INSERT INTO correlated_domains (domain,fqdn,score,level,first_seen_run_id,last_seen_run_id,first_seen_at,last_seen_at) VALUES ('del.example.com','sibling.example',90,'accepted','r','r','t','t');
INSERT INTO assets (domain,asset_type,value,first_seen_run_id,last_seen_run_id) VALUES ('del.example.com','subdomain','x.del.example.com','r','r');
INSERT INTO findings (domain,run_id,source) VALUES ('del.example.com','recon_20260101','nuclei_scan.result');"
    mkdir -p "${output_dir}/del.example.com/recon_20260101/report"
    echo hi > "${output_dir}/del.example.com/recon_20260101/report/domains_found.txt"
    out="$(db_delete_domains del.example.com 2>&1)"
    rc=$?
    assert_rc 0 "${rc}" "db_delete_domains must succeed: ${out}"
    assert_contains "${out}" "Removed from database: del.example.com" "delete confirmation"
    assert_eq "$(sqlite3 "${collector_db}" "SELECT (SELECT COUNT(*) FROM recon_runs WHERE domain='del.example.com') || '/' || (SELECT COUNT(*) FROM monitor_runs WHERE domain='del.example.com') || '/' || (SELECT COUNT(*) FROM dns_history_hosts WHERE domain='del.example.com') || '/' || (SELECT COUNT(*) FROM dns_history_records WHERE domain='del.example.com') || '/' || (SELECT COUNT(*) FROM fdns_snapshots WHERE domain='del.example.com') || '/' || (SELECT COUNT(*) FROM correlated_domains WHERE domain='del.example.com') || '/' || (SELECT COUNT(*) FROM assets WHERE domain='del.example.com') || '/' || (SELECT COUNT(*) FROM findings WHERE domain='del.example.com');")" "0/0/0/0/0/0/0/0" "all domain rows removed"
    assert_no_file "${output_dir}/del.example.com"
    assert_eq "$(sqlite3 "${collector_db}" "SELECT COUNT(*) FROM dns_history_hosts WHERE domain='keep.example.com';")" "1" "other domains untouched"
}

test_db_delete_domains_unknown_domain_fails(){
    have_fts5 || return 0
    local out rc
    t_db_env db_usage.sh
    db_ensure >/dev/null 2>&1
    out="$(db_delete_domains absent.example.com 2>&1)"
    rc=$?
    assert_rc 1 "${rc}" "unknown domain must return 1"
    assert_contains "${out}" "Domain not found in database" "not-found message"
}

test_db_delete_domains_invalid_name_fails(){
    have_fts5 || return 0
    local rc
    t_db_env db_usage.sh
    db_ensure >/dev/null 2>&1
    db_delete_domains "bad/../name" >/dev/null 2>&1
    rc=$?
    assert_rc 1 "${rc}" "invalid domain name must be rejected"
}
