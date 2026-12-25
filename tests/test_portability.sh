#!/bin/bash
#############################################################
# Host-side portability gate: collector-docker + menu.sh    #
# run on macOS bash 3.2, so the host-sourced files must not #
# use bash 4+ constructs and conf.d colours must use \\033   #
# (echo -e on bash 3.2 does not expand \\e).                 #
#############################################################

test_no_bash4_constructs_in_host_files(){
    local file hits
    for file in collector-docker functions/menu.sh functions/usage.sh functions/utils.sh functions/check_execution.sh; do
        hits="$(grep -nE 'declare -A|typeset -A|local -A|declare -n|local -n|mapfile|readarray|\$\{[A-Za-z_][A-Za-z0-9_]*(\^\^|,,)\}' "${REPO_ROOT}/${file}" 2>/dev/null | grep -vE '^[0-9]+:[[:space:]]*#')"
        [[ -n "${hits}" ]] && t_fail "bash 4+ construct in ${file}: ${hits}"
    done
    return 0
}

test_conf_colours_use_octal_escapes(){
    local name
    load_env
    for name in red yellow green reset; do
        value="${!name}"
        assert_contains "${value}" '\033[' "${name} must use \\033["
    done
}
