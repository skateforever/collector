#!/bin/bash
#############################################################
# check_parameter_conflicts: incompatible and dependent     #
# flag combinations must fail before anything runs.         #
#############################################################

test_dnshistory_rejected_with_url(){
    local out rc
    load_env check_execution.sh usage.sh
    url_check=yes
    dnshistory_check=yes
    out="$(check_parameter_conflicts 2>&1)"
    rc=$?
    assert_rc 1 "${rc}" "-dh with -u must be rejected"
    assert_contains "${out}" "You can only use -dh|--dns-history and -fs|--fdns-snapshot with -d|--domain!" "dnshistory/url message"
}

test_fdnssnapshot_rejected_with_domain_list(){
    local out rc
    load_env check_execution.sh usage.sh
    domainlist_check=yes
    fdnssnapshot_check=yes
    out="$(check_parameter_conflicts 2>&1)"
    rc=$?
    assert_rc 1 "${rc}" "-fs with -dl must be rejected"
    assert_contains "${out}" "You can only use -dh|--dns-history and -fs|--fdns-snapshot with -d|--domain!" "fdnssnapshot/domain-list message"
}

test_dns_monitor_flags_accepted_with_domain(){
    local out rc
    load_env check_execution.sh usage.sh
    domain_check=yes
    dnshistory_check=yes
    out="$(check_parameter_conflicts 2>&1)"
    rc=$?
    assert_rc 0 "${rc}" "-dh with -d must pass"
    domain_check=yes
    dnshistory_check=
    fdnssnapshot_check=yes
    out="$(check_parameter_conflicts 2>&1)"
    rc=$?
    assert_rc 0 "${rc}" "-fs with -d must pass"
}

test_dns_monitor_flags_accepted_with_recon(){
    local rc
    load_env check_execution.sh usage.sh
    domain_check=yes
    recon_check=yes
    dnshistory_check=yes
    fdnssnapshot_check=yes
    check_parameter_conflicts >/dev/null 2>&1
    rc=$?
    assert_rc 0 "${rc}" "-r with -dh/-fs must pass"
}

test_subdomain_brute_rejected_with_url(){
    local out rc
    load_env check_execution.sh usage.sh
    url_check=yes
    subdomainbrute_check=yes
    out="$(check_parameter_conflicts 2>&1)"
    rc=$?
    assert_rc 1 "${rc}" "-s with -u must be rejected"
    assert_contains "${out}" "You can only use this -s|--subdomain-brute option with -d|--domain!" "subdomain-brute/url message"
}

test_limit_urls_rejected_with_url(){
    local out rc
    load_env check_execution.sh usage.sh
    url_check=yes
    limiturls_check=yes
    out="$(check_parameter_conflicts 2>&1)"
    rc=$?
    assert_rc 1 "${rc}" "-l with -u must be rejected"
    assert_contains "${out}" "You can only use this -l|--limit-urls option with -d|--domain!" "limit-urls/url message"
}

test_vhost_check_requires_webapp_discovery(){
    local out rc
    load_env check_execution.sh usage.sh
    vhost_check_check=yes
    out="$(check_parameter_conflicts 2>&1)"
    rc=$?
    assert_rc 1 "${rc}" "-vc without -wd must be rejected"
    assert_contains "${out}" "The -vc|--vhost-check option requires -wd|--webapp-discovery to work." "vhost-check dependency message"
}

test_vhost_probe_requires_webapp_discovery(){
    local out rc
    load_env check_execution.sh usage.sh
    vhost_probe_check=yes
    out="$(check_parameter_conflicts 2>&1)"
    rc=$?
    assert_rc 1 "${rc}" "-vp without -wd must be rejected"
    assert_contains "${out}" "The -vp|--vhost-probe option requires -wd|--webapp-discovery to work." "vhost-probe dependency message"
}

test_watch_requires_report_up(){
    local out rc
    load_env check_execution.sh usage.sh
    watch_check=yes
    out="$(check_parameter_conflicts 2>&1)"
    rc=$?
    assert_rc 1 "${rc}" "-w without -ru must be rejected"
    assert_contains "${out}" "The -w|--watch option requires -ru|--report-up" "watch dependency message"
}

test_exclusion_flags_are_mutually_exclusive(){
    local out rc
    load_env check_execution.sh usage.sh
    excludedomain_check=yes
    excludedomainlist_check=yes
    out="$(check_parameter_conflicts 2>&1)"
    rc=$?
    assert_rc 1 "${rc}" "-ed with -el must be rejected"
    assert_contains "${out}" "You are trying to use same domain exclusion options, just pick one." "exclusion conflict message"
}
