#!/bin/bash
#############################################################
# CLI surface: collector-docker help/validation with a fake #
# docker on PATH, the option registry and the usage text.   #
# No Docker daemon, no network, nothing written to the repo.#
#############################################################

# with_stub_docker — fake docker that logs every call and fails anything
# other than `docker info` / `docker image inspect`, so a validation path
# that reaches a container operation fails loudly.
with_stub_docker(){
    t_tmpdir
    mkdir -p "${T_TMP}/bin"
    cat > "${T_TMP}/bin/docker" <<EOF
#!/usr/bin/env bash
echo "docker \$*" >> "\${DOCKER_STUB_LOG}"
case "\$1 \$2" in
    "info --format") exit 0 ;;
    "image inspect") exit 0 ;;
    *) exit 99 ;;
esac
EOF
    chmod +x "${T_TMP}/bin/docker"
    export DOCKER_STUB_LOG="${T_TMP}/docker.log"
    : > "${DOCKER_STUB_LOG}"
    export PATH="${T_TMP}/bin:${PATH}"
}

run_docker(){
    "${BASH_BIN}" "${REPO_ROOT}/collector-docker" "$@" 2>&1
}

assert_no_container_op(){
    local calls
    calls="$(cat "${DOCKER_STUB_LOG}" 2>/dev/null)"
    case "${calls}" in
        *"docker run"*|*"docker stop"*|*"docker rm"*|*"docker exec"*)
            t_fail "container operation reached docker" ;;
    esac
}

test_help_prints_flags_and_image_option(){
    local out rc
    with_stub_docker
    out="$(run_docker -h)"
    rc=$?
    assert_rc 0 "${rc}" "-h must exit 0"
    assert_contains "${out}" "Basic usage:" "usage header"
    assert_contains "${out}" "-dh |--dns-history" "dns-history option line"
    assert_contains "${out}" "-fs |--fdns-snapshot" "fdns-snapshot option line"
    assert_contains "${out}" "-i  |--image" "image option (collector-docker only)"
    assert_no_container_op
}

test_no_args_prints_usage(){
    local out rc
    with_stub_docker
    out="$(run_docker)"
    rc=$?
    assert_rc 0 "${rc}" "no-arg invocation must exit 0"
    assert_contains "${out}" "Options:" "usage options header"
    assert_no_container_op
}

test_unknown_option_fails(){
    local out rc
    with_stub_docker
    out="$(run_docker --nope)"
    rc=$?
    assert_rc 1 "${rc}" "unknown option must exit 1"
    assert_contains "${out}" "invalid option '--nope'" "collector-style error line"
    assert_no_container_op
}

test_missing_value_fails(){
    local out rc
    with_stub_docker
    out="$(run_docker -d)"
    rc=$?
    assert_rc 1 "${rc}" "option without value must exit 1"
    assert_contains "${out}" "requires an argument" "missing argument message"
    assert_no_container_op
}

test_option_as_value_fails(){
    local out rc
    with_stub_docker
    out="$(run_docker -d -r)"
    rc=$?
    assert_rc 1 "${rc}" "option used as value must exit 1"
    assert_contains "${out}" "requires a valid argument" "invalid value message"
    assert_no_container_op
}

test_shutdown_invalid_scope_fails(){
    local out rc
    with_stub_docker
    out="$(run_docker --shutdown bogus)"
    rc=$?
    assert_rc 1 "${rc}" "invalid --shutdown scope must exit 1"
    assert_contains "${out}" "invalid --shutdown scope 'bogus'" "scope error message"
    assert_no_container_op
}

test_shutdown_must_be_alone(){
    local out rc
    with_stub_docker
    out="$(run_docker -d example.com --shutdown)"
    rc=$?
    assert_rc 1 "${rc}" "--shutdown with other flags must exit 1"
    assert_contains "${out}" "must be used alone" "shutdown-alone message"
    assert_no_container_op
}

test_image_unknown_subcommand_fails(){
    local out rc
    with_stub_docker
    out="$(run_docker --image bogus)"
    rc=$?
    assert_rc 1 "${rc}" "unknown --image subcommand must exit 1"
    assert_contains "${out}" "Subcommands:" "docker image help printed"
    assert_contains "${out}" "build-only" "subcommand list printed"
    assert_no_container_op
}

test_option_registry_is_paired_and_unique(){
    local i n opt_short opt_long opt opt2 count
    load_env menu.sh
    n=${#collector_options[@]}
    assert_eq "$((n % 2))" "0" "collector_options must hold short/long pairs"
    for ((i = 0; i < n; i += 2)); do
        opt_short="${collector_options[$i]}"
        opt_long="${collector_options[$((i + 1))]}"
        case "${opt_short}" in
            --*) t_fail "short option expected at index ${i}, got '${opt_short}'" ;;
            -?*) ;;
            *) t_fail "short option expected at index ${i}, got '${opt_short}'" ;;
        esac
        case "${opt_long}" in
            --?*) ;;
            *) t_fail "long option expected at index $((i + 1)), got '${opt_long}'" ;;
        esac
    done
    for opt in "${collector_options[@]}"; do
        count=0
        for opt2 in "${collector_options[@]}"; do
            if [[ "${opt}" == "${opt2}" ]]; then
                count=$((count + 1))
            fi
        done
        assert_eq "${count}" "1" "duplicate option in collector_options: ${opt}"
    done
}

test_dns_monitor_flags_registered_without_value(){
    load_env menu.sh
    collector_option_in -dh "${collector_options[@]}" || t_fail "-dh missing from collector_options"
    collector_option_in --dns-history "${collector_options[@]}" || t_fail "--dns-history missing from collector_options"
    collector_option_in -fs "${collector_options[@]}" || t_fail "-fs missing from collector_options"
    collector_option_in --fdns-snapshot "${collector_options[@]}" || t_fail "--fdns-snapshot missing from collector_options"
    if collector_option_takes_value -dh; then t_fail "-dh must not take a value"; fi
    if collector_option_takes_value -fs; then t_fail "-fs must not take a value"; fi
}

test_domain_value_flags_take_value(){
    load_env menu.sh
    local opt
    for opt in -d --domain -dd --delete-domains -dl --domain-list -ed --exclude-domains -el --exclude-domain-list -l --limit-urls -p --proxy -s --subdomain-brute -u --url -vpw --vhost-probe-wordlist -ww --webapp-wordlists; do
        collector_option_takes_value "${opt}" || t_fail "${opt} must take a value"
    done
}

test_usage_documents_every_registered_option(){
    local out opt
    load_env menu.sh usage.sh
    out="$(collector_usage_body 2>&1)"
    assert_rc 0 "$?" "collector_usage_body must succeed"
    for opt in "${collector_options[@]}"; do
        case "${opt}" in
            -rd|--report-down|-md|--mcp-down) continue ;;
        esac
        assert_contains "${out}" "${opt}" "usage must document ${opt}"
    done
}

test_usage_documents_dns_monitor(){
    local out
    load_env menu.sh usage.sh
    out="$(collector_usage_body 2>&1)"
    assert_contains "${out}" "dns_history_hosts" "history tables documented"
    assert_contains "${out}" "fdns_snapshots" "fdns_snapshots table documented"
    assert_contains "${out}" "runs standalone" "standalone/cron usage documented"
}
