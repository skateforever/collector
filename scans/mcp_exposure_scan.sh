#!/bin/bash
#############################################################
# Exposed MCP (Model Context Protocol) server check         #
#
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#
#   * mcp_exposure_scan
#
# Input : ${report_dir}/domains_alive.txt
# Output: ${report_dir}/mcp_exposure_findings.txt
#         Format (TAB-separated):
#           url    finding
#
# Why this is its own file, not a sibling function in
# scans/graphql_introspection.sh or a webapp_exposure_scan()/
# saas-fingerprints.txt row (items 2.5/2.6): that function is a plain
# GET + response-body-regex prober — confirming a live MCP server
# needs a POST with a JSON-RPC 2.0 body against /mcp, which doesn't
# fit the path|regex|service|severity shape at all (same reasoning
# scans/graphql_introspection.sh already documents for GraphQL
# introspection, item 1.1 — that scanner is this one's closest real
# precedent in the codebase for "POST a small JSON body, check the
# response for a protocol-specific marker"). Kept in a separate file
# from graphql_introspection.sh rather than as a second exposed
# function there: MCP's probe target/protocol is unrelated to GraphQL,
# and one of the two checks below isn't even a POST — grouping them
# under a GraphQL-named file would make the filename stop matching
# its contents.
#
# Two distinct checks, two distinct severities:
#   1. POST a JSON-RPC 2.0 "initialize" handshake to /mcp — a response
#      containing "jsonrpc" confirms a LIVE, functioning MCP endpoint
#      an attacker could enumerate tools/resources against (same
#      marker-based confirmation principle as graphql_introspection.sh
#      — a status code alone proves nothing).
#      -> high severity (see app.py's parse_mcp_exposure()).
#   2. GET /.well-known/mcp.json — MCP's static discovery-document
#      convention, not an RPC endpoint, so a plain GET + content-type
#      check is the right shape here, not the POST+marker check above.
#      A 200 with JSON content reveals the server's existence/config
#      without yet proving unauthenticated functional access.
#      -> medium severity: real reconnaissance value, weaker signal
#         than a confirmed live handshake.
#############################################################

mcp_exposure_scan(){
    local target="$1"
    local alive_file="$2"
    local host url response status content_type
    local -a curl_proxy_args=()
    [[ -n "${use_proxy}" && "${use_proxy}" == "yes" ]] && curl_proxy_args=(--proxy "${proxy_ip}")

    local initialize_request='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Probing for exposed MCP servers... "
    if [[ ! -s "${alive_file}" ]]; then
        log_source_error "mcp_exposure_scan" "input file missing or empty: ${alive_file}"
        return 1
    fi

    : > "${report_dir}/mcp_exposure_findings.txt"
    while IFS= read -r host; do
        [[ -z "${host}" ]] && continue

        # Check 1 — JSON-RPC initialize handshake against /mcp. curl's
        # own exit code (not just an empty body) is the real-failure
        # signal here: an empty body from a genuinely reachable host
        # that simply has no MCP server is expected and common, not an
        # error — same distinction graphql_introspection_scan() already
        # draws between "connection failed" and "nothing there".
        url="https://${host}/mcp"
        echo "curl ${curl_options_fast[*]} ${curl_proxy_args[*]} -s -X POST -H \"Content-Type: application/json\" -d '${initialize_request}' \"${url}\"" >> "${log_execution_file}"
        if response="$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" -s -X POST -H "Content-Type: application/json" \
            -d "${initialize_request}" "${url}" 2>>"${log_execution_file}")"; then
            echo "${response}" | grep -q '"jsonrpc"' && \
                echo -e "${url}\tjsonrpc-handshake-confirmed" >> "${report_dir}/mcp_exposure_findings.txt"
        else
            log_source_error "mcp_exposure_scan" "curl failed for ${url}"
        fi

        # Check 2 — static discovery document. A convention-defined
        # static path, not an RPC endpoint: a plain 200-with-JSON check
        # is the only meaningful confirmation shape here, forcing the
        # POST+marker check above onto a GET-only path would just
        # always fail.
        url="https://${host}/.well-known/mcp.json"
        echo "curl ${curl_options_fast[*]} ${curl_proxy_args[*]} -s -o /dev/null -w '%{http_code} %{content_type}' \"${url}\"" >> "${log_execution_file}"
        if response="$(curl "${curl_options_fast[@]}" "${curl_proxy_args[@]}" -s -o /dev/null -w '%{http_code} %{content_type}' "${url}" 2>>"${log_execution_file}")"; then
            read -r status content_type <<< "${response}"
            [[ "${status}" == "200" && "${content_type}" == *json* ]] && \
                echo -e "${url}\twell-known-doc-exposed" >> "${report_dir}/mcp_exposure_findings.txt"
        else
            log_source_error "mcp_exposure_scan" "curl failed for ${url}"
        fi
    done < "${alive_file}"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} MCP exposure scan done → ${report_dir}/mcp_exposure_findings.txt"
}
