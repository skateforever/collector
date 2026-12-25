#!/bin/bash
#############################################################
# collector test helpers                                    #
#                                                           #
# Pure bash, bash 3.2 / Linux compatible. Sourced by        #
# tests/run_tests.sh and by the tests/test_*.sh files.      #
#                                                           #
#   * t_fail / assert_eq / assert_contains ... / t_tmpdir   #
#   * load_env (source collector's env + chosen functions)  #
#   * t_db_env (tmp DB wired to the real schema)            #
#                                                           #
#############################################################

TESTS_PASSED=0
TESTS_FAILED=0
FAILED_TESTS=()

BASH_BIN="/bin/bash"
REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# t_fail <message> — ends the current test (runs inside a command
# substitution subshell, so exit 1 does not kill the runner).
t_fail(){
    printf '  %s\n' "$*" >&2
    exit 1
}

assert_eq(){
    local expected="$1" actual="$2" msg="${3:-values differ}"
    [[ "${expected}" == "${actual}" ]] || t_fail "${msg} (expected: '${expected}', got: '${actual}')"
}

assert_contains(){
    local haystack="$1" needle="$2" msg="${3:-missing text}"
    case "${haystack}" in
        *"${needle}"*) ;;
        *) t_fail "${msg} (missing: '${needle}')" ;;
    esac
}

assert_not_contains(){
    local haystack="$1" needle="$2" msg="${3:-unexpected text}"
    case "${haystack}" in
        *"${needle}"*) t_fail "${msg} (unexpected: '${needle}')" ;;
    esac
}

assert_rc(){
    local expected="$1" actual="$2" msg="${3:-wrong exit code}"
    [[ "${expected}" -eq "${actual}" ]] || t_fail "${msg} (expected rc ${expected}, got ${actual})"
}

assert_file(){
    [[ -f "$1" ]] || t_fail "missing file: $1"
}

assert_no_file(){
    [[ -e "$1" ]] && t_fail "unexpected path: $1"
    return 0
}

# t_tmpdir — creates a per-test temp dir in T_TMP (never a fixed path) and
# removes it when the test's subshell exits.
t_tmpdir(){
    T_TMP="$(mktemp -d "${TMPDIR:-/tmp}/collector_test.XXXXXX")" || t_fail "mktemp failed"
    trap 'rm -rf "${T_TMP}"' EXIT
}

have_sqlite3(){
    command -v sqlite3 >/dev/null 2>&1
}

# have_fts5 — the results schema creates an fts5 virtual table (search_index).
# The container image's sqlite3 has fts5; macOS's system sqlite3 does not, so
# schema-dependent tests gate on this instead of on sqlite3 alone.
have_fts5(){
    have_sqlite3 || return 1
    sqlite3 :memory: "CREATE VIRTUAL TABLE t USING fts5(x);" >/dev/null 2>&1
}

# load_env [function_file ...] — source collector's runtime environment the
# same way the collector entrypoint does: utils.sh + reset_vars, then
# conf.d/operation.conf and conf.d/functions.conf, then the requested
# functions/*.sh files (names only, e.g. `load_env menu.sh diff.sh`).
load_env(){
    collector_path="${REPO_ROOT}"
    # shellcheck source=/dev/null
    source "${REPO_ROOT}/functions/utils.sh"
    reset_vars
    # shellcheck source=/dev/null
    source "${REPO_ROOT}/conf.d/operation.conf"
    # shellcheck source=/dev/null
    source "${REPO_ROOT}/conf.d/functions.conf"
    local _f
    for _f in "$@"; do
        # shellcheck source=/dev/null
        source "${REPO_ROOT}/functions/${_f}"
    done
}

# t_db_env [function_file ...] — t_tmpdir + load_env pointed at a scratch
# results DB built from the real schema (never the live support/database).
t_db_env(){
    t_tmpdir
    load_env menu.sh "$@"
    collector_db="${T_TMP}/collector-results"
    collector_db_schema="${REPO_ROOT}/support/runtime/schema/collector-results.sql"
    output_dir="${T_TMP}/outputs"
    tmp_dir="${T_TMP}/tmp"
    report_dir="${output_dir}/example.com/recon_20260101/report"
    log_execution_file="${T_TMP}/collector.log"
    mkdir -p "${output_dir}" "${tmp_dir}" "${report_dir}"
    : > "${log_execution_file}"
}
