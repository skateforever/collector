#!/bin/bash
# collector test runner — pure bash, bash 3.2 / Linux compatible.
# Usage: bash tests/run_tests.sh [tests/test_file.sh ...]

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${TESTS_DIR}/.." && pwd)"
export REPO_ROOT

# shellcheck source=tests/lib.sh
source "${TESTS_DIR}/lib.sh"

run_test(){
    local name="$1" out rc
    out="$("${name}" 2>&1)"
    rc=$?
    if [[ "${rc}" -eq 0 ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        echo "ok   - ${name}"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        FAILED_TESTS+=("${name}")
        echo "FAIL - ${name}"
        [[ -n "${out}" ]] && printf '%s\n' "${out}" | sed 's/^/       /'
    fi
}

run_test_file(){
    local file="$1" fn
    echo "# $(basename "${file}")"
    if ! source "${file}"; then
        TESTS_FAILED=$((TESTS_FAILED + 1))
        FAILED_TESTS+=("$(basename "${file}")")
        echo "FAIL - could not source ${file}"
        return 0
    fi
    for fn in $(grep -Eo '^test_[A-Za-z0-9_]+\(\)' "${file}" | sed 's/()$//'); do
        run_test "${fn}"
    done
}

if [[ $# -gt 0 ]]; then
    for test_file in "$@"; do
        run_test_file "${test_file}"
    done
else
    for test_file in "${TESTS_DIR}"/test_*.sh; do
        [[ -f "${test_file}" ]] || continue
        run_test_file "${test_file}"
    done
fi

echo ""
echo "passed: ${TESTS_PASSED}  failed: ${TESTS_FAILED}"
if [[ "${TESTS_FAILED}" -gt 0 ]]; then
    printf 'failed tests: %s\n' "${FAILED_TESTS[*]}"
    exit 1
fi
exit 0
