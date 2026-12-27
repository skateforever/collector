#!/bin/bash
#############################################################
#                                                           #
# SQLite ingestion of per-run history rows + per-finding     #
# detail rows.                                              #
#                                                           #
# The recon flow appends a row to ${target}_history.csv     #
# (inside this run's report/ dir) at the end of each run;   #
# db_usage takes that row and mirrors it into               #
# support/database/collector-results so every reader on top #
# of it (the web-report dashboard, collector-mcp.py) has a  #
# single, queryable source of truth across targets.         #
#                                                           #
# Exposes:                                                  #
#   * db_usage                                              #
#                                                           #
#############################################################

# sql_escape — double embedded single quotes so a value can be safely
# interpolated inside a single-quoted SQL literal. sqlite3's CLI has no
# real bind-parameter mode for ad-hoc heredoc scripts like the ones this
# file runs, so every value ingested into `findings` goes through this
# first (same approach already used for target_safe below, just named
# and reused instead of repeated inline).
sql_escape(){
    # Bash 3.2 keeps the backslashes of `${1//\'/\'\'}` literally; going
    # through variables is the portable spelling (host + container, bash 3.2+).
    local __s="$1" __q="'" __qq="''"
    printf '%s' "${__s//${__q}/${__qq}}"
}

# db_exec — every sqlite3 call in this file goes through this instead of
# calling the binary directly. Sets a busy timeout (sqlite3 CLI's
# ".timeout" meta-command, not the "PRAGMA busy_timeout=N;" SQL
# statement — verified that PRAGMA form echoes the set value as its own
# result row, corrupting a SELECT's captured output, while ".timeout"
# via -cmd is silent) so a write from this process waits for another
# writer's transaction to finish instead of failing immediately with
# "database is locked". Only matters once two collector processes can
# genuinely write to collector-results at the same instant — true as of
# the -dl item (docs/TODO.md: real per-domain Docker containers instead
# of one serial loop) — but harmless before that too: WAL mode
# (support/runtime/schema/collector-results.sql) already lets reads run
# alongside a writer, so a lone process seldom waits at all. Confirmed
# live: without this, a concurrent write failed instantly
# (SQLITE_BUSY); with it, the same write waited for the first
# transaction to commit, then succeeded.
db_exec(){
    sqlite3 -cmd ".timeout 5000" "$@"
}

# db_ensure — make sure ${collector_db} exists with the current schema.
# db_exec() applies the schema only from inside db_usage() (end of a
# recon run); the DNS monitoring modules (-dh/-fs) write straight into the
# same database and can run without any recon at all (first cron cycle),
# so they need the file/tables to exist before they write. Re-applying the
# schema is safe: every statement in it is CREATE ... IF NOT EXISTS. Prints
# nothing on success; returns non-zero (with the reason) on failure.
db_ensure(){
    local db="${collector_db}" schema="${collector_db_schema}"
    if ! command -v sqlite3 >/dev/null 2>&1; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_ensure: sqlite3 binary not found."
        return 1
    fi
    if [[ ! -s "${schema}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_ensure: schema file missing → ${schema}"
        return 1
    fi
    db_exec "${db}" < "${schema}" > /dev/null 2>> "${log_execution_file:-/dev/null}"
}

# _findings_insert — one row into the findings table (schema: see
# support/runtime/schema/collector-results.sql). first_seen_run_id is
# carried forward from the earliest existing row sharing the same
# (domain, template, url) identity, so a finding that already appeared
# in an older run keeps pointing at when it actually first showed up,
# not just the run_id of whichever ingestion call happens to touch it
# last. Falls back to the current run_id for a brand-new finding, or
# when template/url are empty (malformed line — no safe identity to
# match on, don't guess).
_findings_insert(){
    local db="$1" f_domain="$2" f_run_id="$3" f_source="$4" f_template="$5" f_severity="$6" f_url="$7" f_raw="$8"
    local domain_safe run_id_safe source_safe template_safe severity_safe url_safe raw_safe
    domain_safe="$(sql_escape "${f_domain}")"
    run_id_safe="$(sql_escape "${f_run_id}")"
    source_safe="$(sql_escape "${f_source}")"
    template_safe="$(sql_escape "${f_template}")"
    severity_safe="$(sql_escape "${f_severity}")"
    url_safe="$(sql_escape "${f_url}")"
    raw_safe="$(sql_escape "${f_raw}")"

    local first_seen="${f_run_id}"
    if [[ -n "${f_template}" && -n "${f_url}" ]]; then
        local existing
        existing="$(db_exec "${db}" "SELECT first_seen_run_id FROM findings WHERE domain='${domain_safe}' AND template='${template_safe}' AND url='${url_safe}' ORDER BY ingested_at ASC LIMIT 1;" 2>>"${log_execution_file}")"
        [[ -n "${existing}" ]] && first_seen="${existing}"
    fi
    local first_seen_safe
    first_seen_safe="$(sql_escape "${first_seen}")"

    db_exec "${db}" "INSERT INTO findings (domain, run_id, source, template, severity, url, raw, first_seen_run_id) VALUES ('${domain_safe}', '${run_id_safe}', '${source_safe}', '${template_safe}', '${severity_safe}', '${url_safe}', '${raw_safe}', '${first_seen_safe}');" 2>>"${log_execution_file}"
}

# _ingest_nuclei_line / _ingest_takeover_line / _ingest_saas_misconfig_line /
# _ingest_graphql_introspection_line — bash/awk re-derivations of
# support/web-report/app.py's parse_nuclei()/parse_takeover()/
# parse_saas_misconfig()/parse_graphql_introspection(). Deliberately NOT
# shared code with the Python side (app.py and this bash pipeline don't
# share a runtime) — re-implementing each source's simple line format
# here is cheaper to maintain than introducing a cross-language
# dependency just to avoid repeating a few lines of parsing logic, same
# simplicity tradeoff TODO.md's item 2.1 already calls out for the
# nuclei regex specifically. Keep each of these in sync with its
# app.py counterpart if that source's output format ever changes.

# Nuclei: "[template] [proto] [severity] url extras..."
_ingest_nuclei_line(){
    local db="$1" f_domain="$2" f_run_id="$3" f_source="$4" line="$5"
    local template proto severity rest url
    if [[ "${line}" =~ ^\[([^]]+)\][[:space:]]+\[([^]]+)\][[:space:]]+\[([^]]+)\][[:space:]]+(.+)$ ]]; then
        template="${BASH_REMATCH[1]}"
        severity="${BASH_REMATCH[3],,}"
        rest="${BASH_REMATCH[4]}"
        url="${rest%% *}"
    else
        template="—"
        severity="unknown"
        url="${line}"
    fi
    _findings_insert "${db}" "${f_domain}" "${f_run_id}" "${f_source}" "${template}" "${severity}" "${url}" "${line}"
}

# domains_takeover.txt: TAB "vhost cname_chain provider confidence fpr"
_ingest_takeover_line(){
    local db="$1" f_domain="$2" f_run_id="$3" f_source="$4" line="$5"
    local vhost cname_chain provider confidence fpr template severity url
    IFS=$'\t' read -r vhost cname_chain provider confidence fpr <<< "${line}"
    if [[ -z "${fpr}" ]]; then
        template="takeover-unknown"
        severity="unknown"
        url="${line}"
    else
        template="takeover-${provider}"
        url="${vhost}"
        case "${confidence}" in
            STRONG) severity="high" ;;
            MEDIUM) severity="medium" ;;
            WEAK)   severity="info" ;;
            *)      severity="info" ;;
        esac
    fi
    _findings_insert "${db}" "${f_domain}" "${f_run_id}" "${f_source}" "${template}" "${severity}" "${url}" "${line}"
}

# webapp_saas_misconfig.txt: TAB "url service severity match-or-status"
_ingest_saas_misconfig_line(){
    local db="$1" f_domain="$2" f_run_id="$3" f_source="$4" line="$5"
    local url service severity match template
    IFS=$'\t' read -r url service severity match <<< "${line}"
    if [[ -z "${match}" ]]; then
        template="saas-misconfig-unknown"
        severity="unknown"
        url="${line}"
    else
        template="saas-misconfig-${service}"
        case "${severity}" in
            info|low|medium|high|critical) ;;
            *) severity="unknown" ;;
        esac
    fi
    _findings_insert "${db}" "${f_domain}" "${f_run_id}" "${f_source}" "${template}" "${severity}" "${url}" "${line}"
}

# webapp_graphql_introspection.txt: TAB "url finding" — every row is a
# finding (the scanner only writes a line when introspection is
# confirmed enabled), severity hardcoded high, same as the Python side.
_ingest_graphql_introspection_line(){
    local db="$1" f_domain="$2" f_run_id="$3" f_source="$4" line="$5"
    local url finding template severity
    IFS=$'\t' read -r url finding <<< "${line}"
    if [[ -z "${finding}" ]]; then
        template="graphql-introspection-unknown"
        severity="unknown"
        url="${line}"
    else
        template="graphql-introspection-enabled"
        severity="high"
    fi
    _findings_insert "${db}" "${f_domain}" "${f_run_id}" "${f_source}" "${template}" "${severity}" "${url}" "${line}"
}

# mcp_exposure_findings.txt: TAB "url finding", finding is
# jsonrpc-handshake-confirmed (live MCP endpoint, high) or
# well-known-doc-exposed (static discovery doc only, medium) — mirrors
# app.py's parse_mcp_exposure() template/severity mapping exactly, same
# bash-mirrors-Python duplication already accepted for every other
# finding source in this function (item 2.1's own stated tradeoff).
_ingest_mcp_exposure_line(){
    local db="$1" f_domain="$2" f_run_id="$3" f_source="$4" line="$5"
    local url finding template severity
    IFS=$'\t' read -r url finding <<< "${line}"
    if [[ -z "${finding}" ]]; then
        template="mcp-exposure-unknown"
        severity="unknown"
        url="${line}"
    elif [[ "${finding}" == "jsonrpc-handshake-confirmed" ]]; then
        template="mcp-jsonrpc-handshake-confirmed"
        severity="high"
    else
        template="mcp-well-known-doc-exposed"
        severity="medium"
    fi
    _findings_insert "${db}" "${f_domain}" "${f_run_id}" "${f_source}" "${template}" "${severity}" "${url}" "${line}"
}

# s3_buckets_found.txt: TAB "bucket status" — status is public-read or
# exists-private (a 404 is never written to this file, so every row is
# already a finding); public-read is the severity-bearing case.
_ingest_s3_bucket_scan_line(){
    local db="$1" f_domain="$2" f_run_id="$3" f_source="$4" line="$5"
    local bucket status template severity url
    IFS=$'\t' read -r bucket status <<< "${line}"
    if [[ -z "${status}" ]]; then
        template="s3-bucket-unknown"
        severity="unknown"
        url="${line}"
    else
        url="${bucket}.s3.amazonaws.com"
        if [[ "${status}" == "public-read" ]]; then
            template="s3-bucket-public-read"
            severity="high"
        else
            template="s3-bucket-exists-private"
            severity="info"
        fi
    fi
    _findings_insert "${db}" "${f_domain}" "${f_run_id}" "${f_source}" "${template}" "${severity}" "${url}" "${line}"
}

# ingest_findings — populate the findings table for the current run from
# every known finding-artifact file that exists on disk for it. Each
# source is idempotent per (domain, run_id, source): its old rows (if
# any, from a prior ingest of this same run_id) are deleted before the
# fresh set is inserted, so re-running collector for the same run_id
# never accumulates duplicate finding rows the way a bare INSERT loop
# would.
ingest_findings(){
    local db="$1" f_domain="$2" f_run_id="$3"
    local source line

    local -a nuclei_sources=("nuclei_scan.result" "nuclei_web_fuzzing.result")
    local nuclei_file
    for source in "${nuclei_sources[@]}"; do
        nuclei_file="${report_dir}/scan/nuclei/${source}"
        [[ -s "${nuclei_file}" ]] || continue
        db_exec "${db}" "DELETE FROM findings WHERE domain='$(sql_escape "${f_domain}")' AND run_id='$(sql_escape "${f_run_id}")' AND source='$(sql_escape "${source}")';" 2>>"${log_execution_file}"
        while IFS= read -r line; do
            [[ -z "${line}" ]] && continue
            _ingest_nuclei_line "${db}" "${f_domain}" "${f_run_id}" "${source}" "${line}"
        done < "${nuclei_file}"
    done

    source="domains_takeover.txt"
    if [[ -s "${report_dir}/${source}" ]]; then
        db_exec "${db}" "DELETE FROM findings WHERE domain='$(sql_escape "${f_domain}")' AND run_id='$(sql_escape "${f_run_id}")' AND source='$(sql_escape "${source}")';" 2>>"${log_execution_file}"
        while IFS= read -r line; do
            [[ -z "${line}" ]] && continue
            _ingest_takeover_line "${db}" "${f_domain}" "${f_run_id}" "${source}" "${line}"
        done < "${report_dir}/${source}"
    fi

    source="webapp_saas_misconfig.txt"
    if [[ -s "${report_dir}/${source}" ]]; then
        db_exec "${db}" "DELETE FROM findings WHERE domain='$(sql_escape "${f_domain}")' AND run_id='$(sql_escape "${f_run_id}")' AND source='$(sql_escape "${source}")';" 2>>"${log_execution_file}"
        while IFS= read -r line; do
            [[ -z "${line}" ]] && continue
            _ingest_saas_misconfig_line "${db}" "${f_domain}" "${f_run_id}" "${source}" "${line}"
        done < "${report_dir}/${source}"
    fi

    source="webapp_graphql_introspection.txt"
    if [[ -s "${report_dir}/${source}" ]]; then
        db_exec "${db}" "DELETE FROM findings WHERE domain='$(sql_escape "${f_domain}")' AND run_id='$(sql_escape "${f_run_id}")' AND source='$(sql_escape "${source}")';" 2>>"${log_execution_file}"
        while IFS= read -r line; do
            [[ -z "${line}" ]] && continue
            _ingest_graphql_introspection_line "${db}" "${f_domain}" "${f_run_id}" "${source}" "${line}"
        done < "${report_dir}/${source}"
    fi

    source="mcp_exposure_findings.txt"
    if [[ -s "${report_dir}/${source}" ]]; then
        db_exec "${db}" "DELETE FROM findings WHERE domain='$(sql_escape "${f_domain}")' AND run_id='$(sql_escape "${f_run_id}")' AND source='$(sql_escape "${source}")';" 2>>"${log_execution_file}"
        while IFS= read -r line; do
            [[ -z "${line}" ]] && continue
            _ingest_mcp_exposure_line "${db}" "${f_domain}" "${f_run_id}" "${source}" "${line}"
        done < "${report_dir}/${source}"
    fi

    source="s3_buckets_found.txt"
    if [[ -s "${report_dir}/${source}" ]]; then
        db_exec "${db}" "DELETE FROM findings WHERE domain='$(sql_escape "${f_domain}")' AND run_id='$(sql_escape "${f_run_id}")' AND source='$(sql_escape "${source}")';" 2>>"${log_execution_file}"
        while IFS= read -r line; do
            [[ -z "${line}" ]] && continue
            _ingest_s3_bucket_scan_line "${db}" "${f_domain}" "${f_run_id}" "${source}" "${line}"
        done < "${report_dir}/${source}"
    fi
}

# _asset_upsert — one row into the assets table (schema: see
# support/runtime/schema/collector-results.sql). ON CONFLICT only sets
# last_seen_run_id — first_seen_run_id is deliberately omitted from the
# SET clause, so SQLite leaves it at whatever value the row already has
# (an omitted column in an UPSERT's DO UPDATE SET keeps its existing
# value, it isn't nulled out). That's what makes first_seen_run_id a
# true "first discovered" stamp instead of being re-stamped on every
# run the asset is still seen in, the same first-seen-vs-last-touched
# split item 2.1 already established for findings.first_seen_run_id,
# just expressed as a single UPSERT here instead of a SELECT-then-INSERT
# (assets has a real UNIQUE(domain, asset_type, value) constraint to
# upsert against; findings has no such natural key, hence the different
# approach there).
_asset_upsert(){
    local db="$1" f_domain="$2" f_run_id="$3" f_asset_type="$4" f_value="$5"
    local domain_safe run_id_safe asset_type_safe value_safe
    domain_safe="$(sql_escape "${f_domain}")"
    run_id_safe="$(sql_escape "${f_run_id}")"
    asset_type_safe="$(sql_escape "${f_asset_type}")"
    value_safe="$(sql_escape "${f_value}")"

    db_exec "${db}" "INSERT INTO assets (domain, asset_type, value, first_seen_run_id, last_seen_run_id) VALUES ('${domain_safe}', '${asset_type_safe}', '${value_safe}', '${run_id_safe}', '${run_id_safe}') ON CONFLICT(domain, asset_type, value) DO UPDATE SET last_seen_run_id = excluded.last_seen_run_id;" 2>>"${log_execution_file}"
}

# ingest_assets — populate the assets table for the current run from the
# 3 artifact files that already enumerate "things found" per run:
# domains_alive.txt (subdomain), infra_ipv4.txt (ip), webapp_consolidated.txt
# (webapp). Unlike ingest_findings(), there is no DELETE-before-INSERT
# here: an asset not present in this run's input files simply doesn't get
# its last_seen_run_id advanced, it is NOT removed — that's the whole
# point of deriving active/stale at query time rather than storing a
# status column (see the schema file's own comment on this table).
ingest_assets(){
    local db="$1" f_domain="$2" f_run_id="$3"
    local value

    if [[ -s "${report_dir}/domains_alive.txt" ]]; then
        while IFS= read -r value; do
            [[ -z "${value}" ]] && continue
            _asset_upsert "${db}" "${f_domain}" "${f_run_id}" "subdomain" "${value}"
        done < "${report_dir}/domains_alive.txt"
    fi

    if [[ -s "${report_dir}/infra_ipv4.txt" ]]; then
        while IFS= read -r value; do
            [[ -z "${value}" ]] && continue
            _asset_upsert "${db}" "${f_domain}" "${f_run_id}" "ip" "${value}"
        done < "${report_dir}/infra_ipv4.txt"
    fi

    if [[ -s "${report_dir}/webapp_consolidated.txt" ]]; then
        while IFS= read -r value; do
            [[ -z "${value}" ]] && continue
            _asset_upsert "${db}" "${f_domain}" "${f_run_id}" "webapp" "${value}"
        done < "${report_dir}/webapp_consolidated.txt"
    fi
}

# ingest_search_index — populates the search_index FTS5 table (schema:
# see support/runtime/schema/collector-results.sql) from every *.txt file
# in this run's report_dir, the same file set /search
# (support/web-report/app.py) used to live-grep before this table
# existed. Unlike ingest_assets/ingest_findings (one sqlite3 subprocess
# per line — fine for a bounded list of assets/findings), the volume here
# is every line of every .txt artifact, so this reuses db_usage()'s own
# stage-table + `.import` pattern (see the recon_runs ingestion above)
# instead of a per-line INSERT. Content is CSV-quoted by hand (double any
# embedded `"`, wrap in `"..."`) because report lines routinely contain
# commas and, since the JWT/keyhack findings, literal tabs — a plain
# `.mode tabs` or unquoted CSV would misalign on either.
#
# DELETE-before-INSERT per domain: only the latest run stays indexed,
# matching /search's pre-existing "latest_run only" behavior — there's no
# value in keeping a stale run's lines searchable once a newer run exists.
ingest_search_index(){
    local db="$1" f_domain="$2" f_run_id="$3"
    local domain_safe stage txt_file

    [[ -d "${report_dir}" ]] || return 0
    domain_safe="$(sql_escape "${f_domain}")"
    stage="$(mktemp -t collector-search-stage.XXXXXX.csv)" || return 1

    for txt_file in "${report_dir}"/*.txt; do
        [[ -f "${txt_file}" ]] || continue
        awk -v d="${f_domain}" -v r="${f_run_id}" -v f="$(basename "${txt_file}")" '
            {
                content = $0
                gsub(/"/, "\"\"", content)
                printf "%s,%s,%s,%d,\"%s\"\n", d, r, f, NR, content
            }
        ' "${txt_file}" >> "${stage}"
    done

    if [[ ! -s "${stage}" ]]; then
        rm -f "${stage}"
        return 0
    fi

    db_exec "${db}" 2>> "${log_execution_file}" <<SQL
.bail on
BEGIN IMMEDIATE;
DELETE FROM search_index WHERE domain = '${domain_safe}';
CREATE TEMP TABLE search_index_stage (domain TEXT, run_id TEXT, file TEXT, line_no INTEGER, content TEXT);
.mode csv
.import '${stage}' search_index_stage
INSERT INTO search_index (domain, run_id, file, line_no, content)
SELECT domain, run_id, file, line_no, content FROM search_index_stage;
DROP TABLE search_index_stage;
COMMIT;
SQL

    rm -f "${stage}"
}


# db_delete_domains — deletes every row belonging to each passed domain
# (findings, search_index, assets, recon_runs, targets) and removes its
# complete outputs/<domain> directory. Domains must already be validated
# by the caller (validate_domain). Prints one status line per action.
db_delete_domains(){
    local db="${collector_db}" out_root="${output_dir:-/opt/collector/outputs}"
    local domain canonical d_safe out rc=0
    if ! command -v sqlite3 >/dev/null 2>&1; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} delete-domains: sqlite3 binary not found."
        return 1
    fi
    if [[ ! -s "${db}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} delete-domains: database not found at ${db}."
        return 1
    fi
    out_root="${out_root%/}"
    for domain in "$@"; do
        if ! validate_domain "${domain}"; then
            rc=1
            continue
        fi
        canonical="$(db_exec "${db}" "SELECT domain FROM targets WHERE domain='$(sql_escape "${domain}")' COLLATE NOCASE LIMIT 1;" 2>/dev/null || true)"
        local target_domain="${domain}"
        if [[ -n "${canonical}" ]] && validate_domain "${canonical}"; then
            target_domain="${canonical}"
        fi
        d_safe="$(sql_escape "${target_domain}")"
        local err
        if ! err="$(db_exec "${db}" 2>&1 <<SQL
.bail on
PRAGMA foreign_keys = ON;
BEGIN IMMEDIATE;
DELETE FROM findings WHERE domain = '${d_safe}';
DELETE FROM search_index WHERE domain = '${d_safe}';
DELETE FROM assets WHERE domain = '${d_safe}';
DELETE FROM recon_runs WHERE domain = '${d_safe}';
DELETE FROM monitor_runs WHERE domain = '${d_safe}';
DELETE FROM dns_history_hosts WHERE domain = '${d_safe}';
DELETE FROM dns_history_records WHERE domain = '${d_safe}';
DELETE FROM fdns_snapshots WHERE domain = '${d_safe}';
DELETE FROM correlated_domains WHERE domain = '${d_safe}';
DELETE FROM targets WHERE domain = '${d_safe}';
COMMIT;
SQL
)"; then
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} delete-domains: failed to delete '${domain}' from database: ${err}"
            rc=1
            continue
        fi
        if [[ -n "${canonical}" ]]; then
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Removed from database: ${canonical}"
        else
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Domain not found in database: ${domain}"
            rc=1
        fi
        out="${out_root}/${target_domain}"
        if [[ -n "${out_root}" && "${out}" == "${out_root}/"* && -e "${out}" ]]; then
            if rm -rf -- "${out}"; then
                echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Removed output directory: ${out}"
            else
                echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} delete-domains: failed to remove ${out}"
                rc=1
            fi
        fi
    done
    return ${rc}
}

# Ingest the current run's row from ${domain}_history.csv into a local
# SQLite database. The DB lives at support/database/collector-results (see
# collector_db in conf.d/operation.conf) so every target on this host
# writes to a single canonical store; ingestion is idempotent on
# (domain, run_id) — re-running collector for the same run_id replaces
# the row if any column changed, otherwise it's a no-op.
#
# Designed for low-resource VPSes: SQLite means no daemon, WAL keeps
# readers free while the per-run writer runs, and the schema lives in
# support/runtime/schema/collector-results.sql so the rule set is editable
# without touching bash.
#
# Called by the orchestrators right after build_llm_prompt.
db_usage(){
    local target="${domain:-${url_domain}}"
    local hist="${report_dir}/${target}_history.csv"
    local db="${collector_db}"
    local schema="${collector_db_schema}"
    local fresh=0

    if ! command -v sqlite3 >/dev/null 2>&1; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_usage: sqlite3 binary not found, skipping ingestion."
        return 0
    fi

    if [[ -z "${target}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_usage: no target in scope, skipping."
        return 0
    fi

    if [[ ! -s "${hist}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_usage: history CSV missing → ${hist}"
        return 0
    fi

    if [[ ! -s "${schema}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_usage: schema file missing → ${schema}"
        return 1
    fi

    # Bootstrap the DB the first time we see this host.
    if [[ ! -s "${db}" ]]; then
        fresh=1
        # >/dev/null: the schema's PRAGMA statements (journal_mode, etc.)
        # return their new value as a query result — sqlite3 prints that
        # to stdout when run non-interactively, which would otherwise leak
        # a bare "wal" line into the terminal.
        if ! db_exec "${db}" < "${schema}" > /dev/null 2>> "${log_execution_file}"; then
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_usage: failed to create ${db} from schema."
            return 1
        fi
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_usage: created ${db} (schema: ${schema})"
    else
        # Applying the schema again is only safe for NEW tables/indexes/
        # views (CREATE ... IF NOT EXISTS) — it does NOT add columns to a
        # recon_runs that already exists under an older shape. Migrate
        # that case explicitly below.
        db_exec "${db}" < "${schema}" > /dev/null 2>> "${log_execution_file}"
    fi

    # CREATE TABLE IF NOT EXISTS above only helps a brand-new database —
    # an existing recon_runs table keeps whatever columns it had when it
    # was first created. Add any column the schema has grown since then,
    # one at a time, so a fresh column doesn't just break every
    # subsequent ingest with "no such column". Extend this list whenever
    # the schema/CSV grows another trailing column.
    local new_col has_col
    for new_col in vhosts_weak vhost_probe_hits; do
        has_col="$(db_exec "${db}" "SELECT COUNT(*) FROM pragma_table_info('recon_runs') WHERE name='${new_col}';" 2>>"${log_execution_file}")"
        if [[ "${has_col}" == "0" ]]; then
            db_exec "${db}" "ALTER TABLE recon_runs ADD COLUMN ${new_col} INTEGER;" 2>>"${log_execution_file}"
        fi
    done

    # Same migration reasoning as above, for targets (item 3.5's
    # last_recon_args) — a brand-new DB already has this column via
    # CREATE TABLE IF NOT EXISTS; an existing targets table from before
    # this item needs it added explicitly.
    for new_col in last_recon_args; do
        has_col="$(db_exec "${db}" "SELECT COUNT(*) FROM pragma_table_info('targets') WHERE name='${new_col}';" 2>>"${log_execution_file}")"
        if [[ "${has_col}" == "0" ]]; then
            db_exec "${db}" "ALTER TABLE targets ADD COLUMN ${new_col} TEXT;" 2>>"${log_execution_file}"
        fi
    done

    # Pull this run's row out of the CSV. The latest row in the file is
    # always the run we just finished — record_history appends.
    local run_id
    run_id="$(basename "${recon_dir}")"

    # Use awk to extract the row matching this run_id (no trailing
    # newline issues, no header row). awk also handles the case where
    # the CSV header order changes — we feed columns positionally, so
    # the schema/CSV column order must match. Guard against that with a
    # header-shape check.
    local header expected
    header="$(head -n 1 "${hist}")"
    expected="domain,run_id,run_date,started_at,finished_at,mode,subdomains,subdomains_alive,subdomains_added,ips,ips_added,webapp_consolidated,webapp_consolidated_added,vhosts_strong,vhosts_added,emails,emails_added,js_secrets,js_params,findings_info,findings_low,findings_medium,findings_high,findings_critical,report_dir,llm_prompt_path,status,vhosts_weak,vhost_probe_hits"
    if [[ "${header}" != "${expected}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_usage: history CSV header drift, refusing to ingest."
        echo "  expected: ${expected}" >> "${log_execution_file}"
        echo "  got:      ${header}"   >> "${log_execution_file}"
        return 1
    fi

    local row
    row="$(awk -F',' -v r="${run_id}" 'NR>1 && $2==r {line=$0} END{print line}' "${hist}")"
    if [[ -z "${row}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_usage: no row for ${run_id} in ${hist}."
        return 1
    fi

    # Hand the single row to sqlite via a temp CSV stage table. Using
    # INSERT OR REPLACE on (domain, run_id) is the idempotency guarantee:
    # a re-run of the same run_id only writes when the row content
    # actually differs; SQLite's REPLACE rewrites the row in place. The
    # outer WHERE EXISTS makes the no-op cheap when nothing changed.
    local stage
    stage="$(mktemp -t collector-stage.XXXXXX.csv)" || return 1
    {
        echo "${expected}"
        echo "${row}"
    } > "${stage}"

    local target_safe="${target//\'/\'\'}"

    # last_recon_args (item 3.5): recon_replay_args is the GLOBAL array
    # menu.sh builds on every invocation (target-selection and
    # lifecycle/meta flags already excluded there — see its own comment
    # for why). Joined with newline (one arg per line) — NOT an ASCII
    # control byte like 0x1E/0x1F, which seemed like the obvious
    # "unlikely to collide with real data" choice at first but turned
    # out to be actively wrong: sqlite3's own CLI re-escapes bytes below
    # 0x20 (other than tab/newline) as a literal two-character "^X" caret
    # sequence on SELECT output (confirmed empirically — `SELECT
    # char(30)` prints back as the two bytes `^^`, not the original
    # single 0x1E byte), silently corrupting the value on the way back
    # OUT, even though the byte round-trips fine through INSERT/storage
    # itself. Newline isn't re-escaped by sqlite3's CLI (confirmed the
    # same way) and a CLI arg containing a literal embedded newline isn't
    # a realistic case here. Empty when menu() never ran with any
    # recon-shaping flags — stored as an empty string (sql_escape passes
    # an empty input through as-is), which the watch cycle's own query
    # (collector) already filters out via "!= ''" rather than attempting
    # a replay with zero args.
    local last_recon_args_joined last_recon_args_safe
    last_recon_args_joined="$(printf '%s\n' "${recon_replay_args[@]}")"
    last_recon_args_safe="$(sql_escape "${last_recon_args_joined}")"

    db_exec "${db}" 2>> "${log_execution_file}" <<SQL
.bail on
BEGIN IMMEDIATE;
INSERT OR IGNORE INTO targets(domain) VALUES ('${target_safe}');
-- Refresh last_recon_args on every run, not just the first time this
-- target is seen — INSERT OR IGNORE above only covers the brand-new-row
-- case, an UPDATE is the only way to keep it current across re-runs.
UPDATE targets SET last_recon_args = '${last_recon_args_safe}' WHERE domain = '${target_safe}';

-- Stage table mirrors the CSV payload columns ONLY (30 cols). Cloning
-- recon_runs verbatim used to pull in \`ingested_at\` too, leaving the
-- column NULL after .import — the subsequent \`SELECT s.*, datetime('now')\`
-- then produced one too many values for the destination table. Define
-- the schema explicitly so the import shape always matches the CSV.
CREATE TEMP TABLE recon_runs_stage (
    domain              TEXT,
    run_id              TEXT,
    run_date            TEXT,
    started_at          TEXT,
    finished_at         TEXT,
    mode                TEXT,
    subdomains          INTEGER,
    subdomains_alive    INTEGER,
    subdomains_added    INTEGER,
    ips                 INTEGER,
    ips_added           INTEGER,
    webapp_consolidated       INTEGER,
    webapp_consolidated_added INTEGER,
    vhosts_strong       INTEGER,
    vhosts_added        INTEGER,
    emails              INTEGER,
    emails_added        INTEGER,
    js_secrets          INTEGER,
    js_params           INTEGER,
    findings_info       INTEGER,
    findings_low        INTEGER,
    findings_medium     INTEGER,
    findings_high       INTEGER,
    findings_critical   INTEGER,
    report_dir          TEXT,
    llm_prompt_path     TEXT,
    status              TEXT,
    vhosts_weak         INTEGER,
    vhost_probe_hits    INTEGER
);
.mode csv
.import --skip 1 '${stage}' recon_runs_stage

-- Only write if the incoming row differs from what's already stored.
-- Compare every payload column; ignore ingested_at (server-side default).
-- Columns are listed explicitly on the destination side so a future
-- schema change to recon_runs can't silently misalign the SELECT.
INSERT OR REPLACE INTO recon_runs (
    domain, run_id, run_date, started_at, finished_at, mode,
    subdomains, subdomains_alive, subdomains_added,
    ips, ips_added,
    webapp_consolidated, webapp_consolidated_added,
    vhosts_strong, vhosts_added,
    emails, emails_added,
    js_secrets, js_params,
    findings_info, findings_low, findings_medium, findings_high, findings_critical,
    report_dir, llm_prompt_path, status,
    vhosts_weak, vhost_probe_hits,
    ingested_at
)
SELECT s.*, datetime('now') AS ingested_at
FROM recon_runs_stage s
LEFT JOIN recon_runs r
       ON r.domain = s.domain AND r.run_id = s.run_id
WHERE r.run_id IS NULL
   OR r.run_date          IS NOT s.run_date
   OR r.started_at        IS NOT s.started_at
   OR r.finished_at       IS NOT s.finished_at
   OR r.mode              IS NOT s.mode
   OR r.subdomains        IS NOT s.subdomains
   OR r.subdomains_alive  IS NOT s.subdomains_alive
   OR r.subdomains_added  IS NOT s.subdomains_added
   OR r.ips               IS NOT s.ips
   OR r.ips_added         IS NOT s.ips_added
   OR r.webapp_consolidated       IS NOT s.webapp_consolidated
   OR r.webapp_consolidated_added IS NOT s.webapp_consolidated_added
   OR r.vhosts_strong     IS NOT s.vhosts_strong
   OR r.vhosts_added      IS NOT s.vhosts_added
   OR r.emails            IS NOT s.emails
   OR r.emails_added      IS NOT s.emails_added
   OR r.js_secrets        IS NOT s.js_secrets
   OR r.js_params         IS NOT s.js_params
   OR r.findings_info     IS NOT s.findings_info
   OR r.findings_low      IS NOT s.findings_low
   OR r.findings_medium   IS NOT s.findings_medium
   OR r.findings_high     IS NOT s.findings_high
   OR r.findings_critical IS NOT s.findings_critical
   OR r.report_dir        IS NOT s.report_dir
   OR r.llm_prompt_path   IS NOT s.llm_prompt_path
   OR r.status            IS NOT s.status
   OR r.vhosts_weak       IS NOT s.vhosts_weak
   OR r.vhost_probe_hits  IS NOT s.vhost_probe_hits;

DROP TABLE recon_runs_stage;
COMMIT;
SQL
    local rc=$?
    rm -f "${stage}"

    if [[ "${rc}" -ne 0 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_usage: ingestion failed (see ${log_execution_file})."
        return 1
    fi

    # Per-finding detail rows (findings table) — separate pass from the
    # single-row recon_runs upsert above, since there are N findings per
    # run rather than one. ingest_findings() handles its own
    # idempotency per (domain, run_id, source).
    ingest_findings "${db}" "${target}" "${run_id}"

    # Same separate-pass reasoning as ingest_findings() above: N assets
    # per run, not a single-row upsert.
    ingest_assets "${db}" "${target}" "${run_id}"

    # Full-text index for /search — same report_dir, same "separate pass"
    # reasoning, just over every line of every .txt artifact instead of a
    # handful of specific files.
    ingest_search_index "${db}" "${target}" "${run_id}"

    if [[ "${fresh}" -eq 1 ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_usage: ${target} ${run_id} ingested into fresh DB → ${db}"
    else
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} db_usage: ${target} ${run_id} synced → ${db}"
    fi
}
