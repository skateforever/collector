"""
collector web-report — Flask + HTMX UI over collector-results.

Reads use a read-only SQLite connection; the dashboard's delete action
(select one or more targets) opens a separate read-write connection to
remove those domains from the database and deletes their outputs/<domain>
directories. Single-process gunicorn worker is enough for the expected
audience (operator + a couple of viewers).

Configuration is taken from environment variables populated by
start_web_report() in functions/web_report.sh, which itself sources
conf.d/*.conf. Keeping the contract that simple means there's no second
config file to maintain.

Two read sources are stitched together:
  1. collector-results (SQLite, via mode=ro URI) — counts and trends.
  2. report_dir/*.txt files written by the recon flow — drill-down
     content (the actual subdomains, URLs, findings, etc). The DB stores
     report_dir paths but not their contents; we open them lazily, with
     path-traversal guards rooted at COLLECTOR_OUTPUT_DIR.
"""

from __future__ import annotations

import os
import re
import shutil
import sqlite3
from datetime import datetime, timezone
from pathlib import Path

from flask import Flask, Response, abort, g, redirect, render_template, request, url_for

# Fallbacks are anchored to this file's own location, not the process's
# CWD — "collector-results" / "." used to resolve relative to wherever
# the caller happened to `cd` before running `python3 app.py` (e.g. the
# repo root instead of support/web-report/), silently creating/reading a
# stray DB at <repo>/collector-results instead of the real
# support/database/collector-results. start_web_report() always exports
# both env vars correctly; these defaults only matter when app.py is
# run by hand without them, and should still point at the real
# locations. APP_DIR is support/web-report/, so APP_DIR.parent is
# support/ itself — DB_PATH's fallback just needs "database" under
# that, a sibling of web-report/ and mcp/. OUTPUT_DIR's fallback needs
# one more .parent (APP_DIR.parent.parent) to land back at the repo
# root's outputs/ — same depth as collector-mcp.py's own REPO_ROOT, see
# that file's comment on why that equivalence matters.
APP_DIR = Path(__file__).resolve().parent
DB_PATH = Path(os.environ.get("COLLECTOR_DB") or (APP_DIR.parent / "database" / "collector-results")).resolve()
OUTPUT_DIR = Path(os.environ.get("COLLECTOR_OUTPUT_DIR") or (APP_DIR.parent.parent / "outputs")).resolve()

app = Flask(__name__)


# ---------------------------------------------------------------------------
# DB plumbing
# ---------------------------------------------------------------------------


def get_db() -> sqlite3.Connection:
    """One read-only connection per request, cached on flask.g."""
    if "db" not in g:
        if not DB_PATH.exists():
            abort(503, description=f"collector DB not found at {DB_PATH}")
        # uri=True + mode=ro keeps the writer (db_usage) safe even if the
        # web app misbehaves — SQLite refuses any write through this handle.
        g.db = sqlite3.connect(
            f"file:{DB_PATH}?mode=ro",
            uri=True,
            detect_types=sqlite3.PARSE_DECLTYPES,
        )
        g.db.row_factory = sqlite3.Row
    return g.db


@app.teardown_appcontext
def close_db(_exception):
    db = g.pop("db", None)
    if db is not None:
        db.close()


def query(sql: str, params: tuple = ()) -> list[sqlite3.Row]:
    return get_db().execute(sql, params).fetchall()


def query_one(sql: str, params: tuple = ()) -> sqlite3.Row | None:
    return get_db().execute(sql, params).fetchone()


DOMAIN_RE = re.compile(
    r"^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$"
)


def delete_domains(domains: list[str]) -> dict[str, list[str]]:
    """Delete domains from collector-results and remove their output dirs.

    Returns lists of canonical domains deleted/not found/invalid, output
    directories removed, and errors. The DB transaction commits before any
    filesystem deletion; if the DB write fails nothing on disk is touched.
    """
    result: dict[str, list[str]] = {
        "deleted": [],
        "removed_dirs": [],
        "not_found": [],
        "invalid": [],
        "errors": [],
    }
    valid: list[str] = []
    for raw in domains:
        domain = raw.strip()
        if not domain or len(domain) > 253 or not DOMAIN_RE.fullmatch(domain):
            result["invalid"].append(raw.strip() or "(empty)")
        else:
            valid.append(domain)
    if not valid:
        return result

    try:
        conn = sqlite3.connect(str(DB_PATH), timeout=5)
        conn.row_factory = sqlite3.Row
        try:
            conn.execute("PRAGMA foreign_keys = ON")
            with conn:
                for domain in valid:
                    row = conn.execute(
                        "SELECT domain FROM targets WHERE domain = ? COLLATE NOCASE",
                        (domain,),
                    ).fetchone()
                    if row is None:
                        result["not_found"].append(domain)
                        continue
                    canonical = row["domain"]
                    conn.execute(
                        "DELETE FROM findings WHERE domain = ? COLLATE NOCASE",
                        (canonical,),
                    )
                    conn.execute(
                        "DELETE FROM search_index WHERE domain = ?", (canonical,)
                    )
                    conn.execute(
                        "DELETE FROM assets WHERE domain = ? COLLATE NOCASE",
                        (canonical,),
                    )
                    conn.execute(
                        "DELETE FROM recon_runs WHERE domain = ? COLLATE NOCASE",
                        (canonical,),
                    )
                    cur = conn.execute(
                        "DELETE FROM targets WHERE domain = ? COLLATE NOCASE",
                        (canonical,),
                    )
                    if cur.rowcount:
                        result["deleted"].append(canonical)
        finally:
            conn.close()
    except sqlite3.Error as exc:
        result["deleted"] = []
        result["errors"].append(f"database: {exc}")
        return result

    out_root = OUTPUT_DIR.resolve()
    for domain in result["deleted"]:
        try:
            out_dir = (out_root / domain).resolve()
            out_dir.relative_to(out_root)
            if out_dir == out_root:
                raise ValueError("refusing to remove outputs root")
            if out_dir.exists():
                if out_dir.is_dir():
                    shutil.rmtree(out_dir)
                else:
                    out_dir.unlink()
                result["removed_dirs"].append(domain)
        except (OSError, ValueError) as exc:
            result["errors"].append(f"{domain}: {exc}")
    return result


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


SEVERITY_KEYS = ("critical", "high", "medium", "low", "info")


def fmt_dt(value: str | None) -> str:
    if not value:
        return "—"
    # recon_runs.run_date is date-only (YYYY-MM-DD, no time component —
    # see functions/diff.sh's own column comment). Templates run it
    # through this same filter as started_at/finished_at/ingested_at, but
    # it isn't an instant: parsing it as UTC midnight and converting to
    # local time (like the real timestamps below need) shifts it to the
    # PREVIOUS calendar day in any negative-UTC-offset timezone (e.g.
    # -03:00 turns every run_date into "<day-1> 21:00") — confirmed live.
    # It's already the right calendar date; it needs no tz conversion.
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
        return value
    # SQLite stores ISO 8601 strings; render them in the operator's local
    # timezone for readability.
    try:
        dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt.astimezone().strftime("%Y-%m-%d %H:%M")
    except ValueError:
        return value


app.jinja_env.filters["fmt_dt"] = fmt_dt


@app.context_processor
def inject_globals():
    """Make db_path available to every template (the footer in base.html
    used to read it only on the index route, so other pages rendered the
    placeholder text instead of the real path)."""
    return {"db_path": str(DB_PATH)}


# ---------------------------------------------------------------------------
# Filesystem access (drill-down into report_dir)
# ---------------------------------------------------------------------------


def safe_report_path(report_dir: str | None, *parts: str) -> Path:
    """Resolve `report_dir` joined with `parts` and guarantee the result
    stays under COLLECTOR_OUTPUT_DIR. Refuses anything containing '..'
    or a leading slash on the suffix parts. 404s on traversal attempts.

    The DB stores absolute paths to report_dir (set by collector at run
    time), so we trust the prefix only inasmuch as it lives under
    OUTPUT_DIR. A misconfigured deployment where output_dir != the dir
    used at scan time will fail safely with 404 instead of leaking
    arbitrary files.
    """
    if not report_dir:
        abort(404)
    base = Path(report_dir).resolve()
    try:
        base.relative_to(OUTPUT_DIR)
    except ValueError:
        # report_dir lives outside OUTPUT_DIR — refuse rather than serve.
        abort(404)
    for part in parts:
        if not part or part.startswith("/") or ".." in Path(part).parts:
            abort(404)
    final = (base.joinpath(*parts)).resolve()
    try:
        final.relative_to(OUTPUT_DIR)
    except ValueError:
        abort(404)
    return final


# Whitelisted artifact kinds: maps URL slug -> (relative path under
# report_dir, human label, presentation hint). Only kinds in this map
# can be served, so adding a new file type to the dashboard is an
# explicit decision rather than a generic file browser.
ARTIFACT_KINDS: dict[str, dict] = {
    # Subdomain universe
    "subdomains_alive":            {"file": "domains_alive.txt",                "label": "Subdomains alive",          "hint": "host"},
    "subdomains_found":            {"file": "domains_found.txt",                "label": "All subdomains discovered", "hint": "host"},
    "subdomains_aliases":          {"file": "domains_aliases.txt",              "label": "Subdomain aliases (CNAME)", "hint": "host"},
    "subdomains_thirdpart":        {"file": "domains_thirdpart.txt",            "label": "Third-party delegations",   "hint": "host"},
    "subdomains_without_resolution": {"file": "domains_without_resolution.txt", "label": "Subdomains w/o resolution", "hint": "host"},
    "subdomains_excluded":         {"file": "domains_excluded.txt",             "label": "Excluded subdomains",       "hint": "host"},
    "subdomains_takeover":         {"file": "domains_takeover.txt",             "label": "Subdomain takeover candidates", "hint": "host"},
    "subdomains_infrastructure":   {"file": "domains_infrastructure.txt",       "label": "Infrastructure (A/AAAA/MX/NS)", "hint": "raw"},
    "subdomains_internal_ipv4":    {"file": "domains_internal_ipv4.txt",        "label": "Internal IPv4 (RFC1918)",   "hint": "raw"},
    "subdomains_external_ipv4":    {"file": "domains_external_ipv4.txt",        "label": "External IPv4",             "hint": "raw"},
    "subdomains_external_ipv6":    {"file": "domains_external_ipv6.txt",        "label": "External IPv6",             "hint": "raw"},
    "zone_transfer":               {"file": "zone_transfer.txt",                "label": "Zone transfer (AXFR)",      "hint": "raw"},
    # Infra / IPs
    "ips":                         {"file": "infra_ipv4.txt",                   "label": "IPs",                       "hint": "ip"},
    "infra_as":                    {"file": "infra_as.txt",                     "label": "AS / BGP info",             "hint": "raw"},
    "infra_blocks":                {"file": "infra_blocks.txt",                 "label": "Netblocks",                 "hint": "raw"},
    "cloud_providers":             {"file": "infra_cloud_providers.txt",        "label": "Cloud provider by ASN",     "hint": "raw"},
    "s3_buckets":                  {"file": "s3_buckets_found.txt",             "label": "S3 buckets found",          "hint": "raw"},
    # Web
    "webapp_consolidated":         {"file": "webapp_consolidated.txt",          "label": "Consolidated URLs",         "hint": "url"},
    "webapp_params":               {"file": "webapp_params.txt",                "label": "URLs with parameters",      "hint": "url"},
    "robots_urls":                 {"file": "robots_urls.txt",                  "label": "robots.txt URLs",           "hint": "url"},
    "vhosts_strong":               {"file": "etc_hosts_file.txt",               "label": "vhosts (/etc/hosts)",       "hint": "host"},
    # Recon
    "emails":                      {"file": "email_recon.txt",                  "label": "Emails",                    "hint": "host"},
    "js_secrets":                  {"file": "webapp_js_secrets.txt",            "label": "JS secrets (curated)",      "hint": "comment"},
    "js_secrets_imported":         {"file": "webapp_js_secrets_imported.txt",   "label": "JS secrets (imported)",     "hint": "comment"},
    "pii":                         {"file": "webapp_pii.txt",                   "label": "PII found in JS/pages",     "hint": "comment"},
    "js_params":                   {"file": "webapp_js_params.txt",             "label": "JS params (DOM sinks)",     "hint": "comment"},
    "risky_content":               {"file": "webapp_risky_content.txt",         "label": "Risky response content",   "hint": "comment"},
    "reflection":                  {"file": "webapp_reflection_candidates.txt", "label": "Reflected parameter candidates", "hint": "url"},
    "bypass_403":                  {"file": "webapp_403_bypass.txt",            "label": "403 bypass hits",           "hint": "url"},
    "dependency_confusion":        {"file": "dependency_confusion_candidates.txt", "label": "Dependency confusion candidates", "hint": "comment"},
    "open_redirect":               {"file": "webapp_open_redirect_confirmed.txt", "label": "Confirmed open redirects", "hint": "url"},
    "security_headers":            {"file": "webapp_security_headers.txt",      "label": "Missing security headers", "hint": "host"},
    "cors":                        {"file": "webapp_cors_findings.txt",          "label": "CORS misconfiguration",     "hint": "host"},
    "http_methods":                {"file": "webapp_dangerous_methods.txt",      "label": "Dangerous HTTP methods enabled", "hint": "host"},
    "waf_detected":                {"file": "webapp_waf_detected.txt",           "label": "WAF detected (excluded from active scan)", "hint": "host"},
    "cve_enrichment":              {"file": "nuclei_cve_enrichment.txt",         "label": "CVE details (NVD)",         "hint": "comment"},
    # Horizontal domain correlation (sources/hdc.sh)
    "correlation_found":           {"file": "domains_correlation_found.txt",     "label": "Correlated domains (accepted)", "hint": "host"},
    "correlation_review":          {"file": "domains_correlation_review.txt",    "label": "Correlated domains (review)",   "hint": "host"},
    "correlation_candidates":      {"file": "domains_correlation_candidates.txt", "label": "Correlated domains (weak)",  "hint": "host"},
    "correlation_evidence":        {"file": "domains_correlation_evidence.tsv",  "label": "Correlation evidence (TSV)",   "hint": "raw"},
    "correlation_summary":         {"file": "domains_correlation_summary.txt",   "label": "Correlation summary",          "hint": "comment"},
}


# ---------------------------------------------------------------------------
# DNS monitoring modules (-dh / -fs)
#
# Read-only views over monitor_runs, dns_history_hosts, dns_history_records
# and fdns_snapshots — written by functions/dns_history.sh and
# functions/fdns_snapshot.sh (see docs/dns-monitoring-modules-pt-br.md).
# monitor_* query helpers swallow "no such table": a DB created before those
# tables existed simply reads as empty until the next module run (db_ensure)
# migrates it.
# ---------------------------------------------------------------------------

MONITOR_RUN_RE = re.compile(r"^(history|fdns)_(\d{8})$")

# Module artifacts live under outputs/<domain>/<module_run_id>/report/ — a
# module run has no recon_runs row, so this is a second whitelist (same
# "explicit decision, not a file browser" rule as ARTIFACT_KINDS).
# "{date}" is the YYYYMMDD part of the run_id.
MONITOR_ARTIFACT_KINDS: dict[str, dict] = {
    "dns_history":         {"file": "dns_history_{date}.txt", "label": "DNS history snapshot (TSV)",          "hint": "raw",  "module": "history"},
    "dns_history_changes": {"file": "dns_history_changes.txt", "label": "DNS history changes (new/gone)",     "hint": "raw",  "module": "history"},
    "fdns_snapshot":       {"file": "fdns_snapshot.tsv",       "label": "FDNS snapshot (wildcard excluded)",   "hint": "raw",  "module": "fdns"},
    "fdns_snapshot_all":   {"file": "fdns_snapshot_all.tsv",   "label": "FDNS snapshot (all rows + flag)",     "hint": "raw",  "module": "fdns"},
    "fdns_snapshot_diff":  {"file": "fdns_snapshot_diff.txt",  "label": "FDNS snapshot diff (new/gone)",       "hint": "raw",  "module": "fdns"},
}


def monitor_query(sql: str, params: tuple = ()) -> list[sqlite3.Row]:
    try:
        return query(sql, params)
    except sqlite3.OperationalError:
        return []


def monitor_query_one(sql: str, params: tuple = ()) -> sqlite3.Row | None:
    try:
        return query_one(sql, params)
    except sqlite3.OperationalError:
        return None


def _like_escape(value: str) -> str:
    return value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _monitor_report_dir(domain: str, run_id: str) -> str:
    return str(OUTPUT_DIR / domain / run_id / "report")


def _read_lines(path: Path, *, skip_comments: bool = False) -> list[str]:
    """Read a text file as a list of stripped lines. Missing file → []."""
    if not path.is_file():
        return []
    out: list[str] = []
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.rstrip("\n").rstrip("\r")
            if not line:
                continue
            if skip_comments and line.lstrip().startswith("#"):
                continue
            out.append(line)
    return out


# Nuclei output looks like:
#   [template-id] [proto] [severity] http://host/path [extras]
# severity is the third bracket-delimited token; everything after the
# closing `] ` of severity is the URL plus optional extras.
_NUCLEI_RE = re.compile(
    r"^\[(?P<template>[^\]]+)\]\s+\[(?P<proto>[^\]]+)\]\s+\[(?P<severity>[^\]]+)\]\s+(?P<rest>.+)$"
)


def parse_nuclei(path: Path) -> list[dict]:
    """Parse a nuclei result file into a list of finding dicts. Lines
    that don't match the template are kept as `severity='unknown'` so
    the operator can still see them surfacing — better than silently
    dropping rows that nuclei format-changes might break."""
    out: list[dict] = []
    if not path.is_file():
        return out
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.rstrip("\n").rstrip("\r")
            if not line:
                continue
            m = _NUCLEI_RE.match(line)
            if not m:
                out.append({"template": "—", "proto": "—", "severity": "unknown", "url": line, "raw": line})
                continue
            rest = m.group("rest").strip()
            # The URL is the first whitespace-delimited token of `rest`;
            # what follows is template-specific extras (matched-at,
            # extracted-from, etc).
            url, _, extras = rest.partition(" ")
            out.append({
                "template": m.group("template"),
                "proto": m.group("proto"),
                "severity": m.group("severity").lower(),
                "url": url,
                "extras": extras.strip(),
                "raw": line,
            })
    return out


# domains_takeover.txt (scans/takeover.sh) is TAB-separated:
#   vhost  cname_chain  provider  confidence  fpr
# confidence is STRONG/MEDIUM/WEAK — mapped to the same severity vocabulary
# parse_nuclei() uses so both sources merge into one findings list with no
# per-source branch in the template.
_TAKEOVER_SEVERITY = {"STRONG": "high", "MEDIUM": "medium", "WEAK": "info"}


def parse_takeover(path: Path) -> list[dict]:
    """Parse a domains_takeover.txt file into the same finding-dict shape
    parse_nuclei() produces (template/proto/severity/url/extras/raw), so it
    can be merged into the same findings list with zero template changes."""
    out: list[dict] = []
    if not path.is_file():
        return out
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.rstrip("\n").rstrip("\r")
            if not line:
                continue
            parts = line.split("\t")
            if len(parts) != 5:
                out.append({"template": "takeover-unknown", "proto": "dns", "severity": "unknown", "url": line, "extras": "", "raw": line})
                continue
            vhost, cname_chain, provider, confidence, fpr = parts
            out.append({
                "template": f"takeover-{provider}",
                "proto": "dns",
                "severity": _TAKEOVER_SEVERITY.get(confidence, "info"),
                "url": vhost,
                "extras": cname_chain,
                "raw": line,
            })
    return out


# webapp_saas_misconfig.txt (webapp_exposure_scan(), items 2.5/2.6) is
# TAB-separated: url  service  severity  match-or-status. severity is
# already info/medium/high (saas-fingerprints.txt's own 4th column), no
# mapping table needed here unlike _TAKEOVER_SEVERITY's STRONG/MEDIUM/WEAK.
def parse_saas_misconfig(path: Path) -> list[dict]:
    """Parse webapp_saas_misconfig.txt into the same finding-dict shape
    parse_nuclei()/parse_takeover() produce, so it merges into the same
    findings list with zero template changes."""
    out: list[dict] = []
    if not path.is_file():
        return out
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.rstrip("\n").rstrip("\r")
            if not line:
                continue
            parts = line.split("\t")
            if len(parts) != 4:
                out.append({"template": "saas-misconfig-unknown", "proto": "http", "severity": "unknown", "url": line, "extras": "", "raw": line})
                continue
            url, service, severity, match = parts
            out.append({
                "template": f"saas-misconfig-{service}",
                "proto": "http",
                "severity": severity if severity in ("info", "low", "medium", "high", "critical") else "unknown",
                "url": url,
                "extras": match,
                "raw": line,
            })
    return out


# webapp_graphql_introspection.txt (graphql_introspection_scan(), item 1.1)
# is TAB-separated: url  finding. Every row that exists is a finding — the
# scanner only ever writes a line when introspection is confirmed enabled,
# so there's no extra field to classify; severity is hardcoded high
# (introspection exposed facilitates further attack against the schema).
def parse_graphql_introspection(path: Path) -> list[dict]:
    """Parse webapp_graphql_introspection.txt into the same finding-dict
    shape parse_nuclei()/parse_takeover()/parse_saas_misconfig() produce,
    so it merges into the same findings list with zero template changes."""
    out: list[dict] = []
    if not path.is_file():
        return out
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.rstrip("\n").rstrip("\r")
            if not line:
                continue
            parts = line.split("\t")
            if len(parts) != 2:
                out.append({"template": "graphql-introspection-unknown", "proto": "http", "severity": "unknown", "url": line, "extras": "", "raw": line})
                continue
            url, finding = parts
            out.append({
                "template": "graphql-introspection-enabled",
                "proto": "http",
                "severity": "high",
                "url": url,
                "extras": finding,
                "raw": line,
            })
    return out


# s3_buckets_found.txt (s3_bucket_scan(), item 2.4) is TAB-separated:
# bucket  status, where status is public-read or exists-private — a 404
# (bucket doesn't exist) is never written to this file in the first
# place, so every row here is already a real finding. public-read (the
# bucket's contents are publicly listable) is the severity-bearing case;
# exists-private just confirms the name is taken, informational only.
def parse_s3_bucket_scan(path: Path) -> list[dict]:
    """Parse s3_buckets_found.txt into the same finding-dict shape
    parse_nuclei()/parse_takeover()/parse_saas_misconfig()/
    parse_graphql_introspection() produce, so it merges into the same
    findings list with zero template changes."""
    out: list[dict] = []
    if not path.is_file():
        return out
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.rstrip("\n").rstrip("\r")
            if not line:
                continue
            parts = line.split("\t")
            if len(parts) != 2:
                out.append({"template": "s3-bucket-unknown", "proto": "http", "severity": "unknown", "url": line, "extras": "", "raw": line})
                continue
            bucket, status = parts
            out.append({
                "template": "s3-bucket-public-read" if status == "public-read" else "s3-bucket-exists-private",
                "proto": "http",
                "severity": "high" if status == "public-read" else "info",
                "url": f"{bucket}.s3.amazonaws.com",
                "extras": status,
                "raw": line,
            })
    return out


# mcp_exposure_findings.txt (mcp_exposure_scan(), item 1.1's deferred
# MCP-exposure extension) is TAB-separated: url  finding, where finding
# is one of two distinct checks with two distinct severities —
# jsonrpc-handshake-confirmed (a live, functioning MCP endpoint an
# attacker could actually enumerate tools/resources against — same
# weight as graphql-introspection-enabled) vs. well-known-doc-exposed
# (the static discovery document alone being public, which reveals the
# server's existence/config but doesn't yet prove unauthenticated
# functional access — real recon value, weaker signal).
def parse_mcp_exposure(path: Path) -> list[dict]:
    """Parse mcp_exposure_findings.txt into the same finding-dict shape
    parse_nuclei()/parse_takeover()/parse_saas_misconfig()/
    parse_graphql_introspection()/parse_s3_bucket_scan() produce, so it
    merges into the same findings list with zero template changes."""
    out: list[dict] = []
    if not path.is_file():
        return out
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.rstrip("\n").rstrip("\r")
            if not line:
                continue
            parts = line.split("\t")
            if len(parts) != 2:
                out.append({"template": "mcp-exposure-unknown", "proto": "http", "severity": "unknown", "url": line, "extras": "", "raw": line})
                continue
            url, finding = parts
            handshake = finding == "jsonrpc-handshake-confirmed"
            out.append({
                "template": "mcp-jsonrpc-handshake-confirmed" if handshake else "mcp-well-known-doc-exposed",
                "proto": "http",
                "severity": "high" if handshake else "medium",
                "url": url,
                "extras": finding,
                "raw": line,
            })
    return out


def paginate(items: list, page: int, per_page: int) -> tuple[list, int, int]:
    """Return (page_slice, total, pages). 1-indexed pages."""
    total = len(items)
    pages = max((total + per_page - 1) // per_page, 1) if total else 1
    page = max(min(page, pages), 1)
    start = (page - 1) * per_page
    return items[start:start + per_page], total, pages


def filter_substring(items: list[str], q: str) -> list[str]:
    if not q:
        return items
    needle = q.lower()
    return [it for it in items if needle in it.lower()]


def _get_run_or_404(domain: str, run_id: str):
    row = query_one(
        """
        SELECT * FROM recon_runs
        WHERE domain = ? COLLATE NOCASE AND run_id = ?
        """,
        (domain, run_id),
    )
    if row is None:
        abort(404)
    return row


# ---------------------------------------------------------------------------
# Routes
# ---------------------------------------------------------------------------


@app.route("/")
def index():
    """Dashboard: KPIs + per-target latest run."""
    targets_total = query_one("SELECT COUNT(*) AS c FROM targets")["c"]
    runs_total = query_one("SELECT COUNT(*) AS c FROM recon_runs")["c"]

    # Aggregates from latest_run (one row per target = current state).
    totals = query_one(
        """
        SELECT
            COALESCE(SUM(subdomains), 0)        AS subdomains,
            COALESCE(SUM(subdomains_alive), 0)  AS subdomains_alive,
            COALESCE(SUM(ips), 0)               AS ips,
            COALESCE(SUM(webapp_consolidated), 0)       AS webapp_consolidated,
            COALESCE(SUM(emails), 0)            AS emails,
            COALESCE(SUM(js_secrets), 0)        AS js_secrets,
            COALESCE(SUM(js_params), 0)         AS js_params,
            COALESCE(SUM(findings_critical), 0) AS findings_critical,
            COALESCE(SUM(findings_high), 0)     AS findings_high,
            COALESCE(SUM(findings_medium), 0)   AS findings_medium,
            COALESCE(SUM(findings_low), 0)      AS findings_low,
            COALESCE(SUM(findings_info), 0)     AS findings_info
        FROM latest_run
        """
    )

    rows = query(
        """
        SELECT * FROM latest_run
        ORDER BY (findings_critical * 100 + findings_high * 10 + js_secrets) DESC,
                 run_date DESC
        """
    )

    # Cross-target trend: same chart dict shape target_detail() already
    # builds for a single domain's runs, but summed across every domain
    # per run_date instead of listing one domain's own runs.
    trend_rows = query(
        """
        SELECT run_date,
               SUM(subdomains)          AS subdomains,
               SUM(webapp_consolidated) AS webapp_consolidated,
               SUM(findings_critical)   AS findings_critical,
               SUM(findings_high)       AS findings_high,
               SUM(js_secrets)          AS js_secrets
        FROM recon_runs
        WHERE run_date IS NOT NULL
        GROUP BY run_date
        ORDER BY run_date
        """
    )
    chart = {
        "labels": [r["run_date"] for r in trend_rows],
        "subdomains": [r["subdomains"] or 0 for r in trend_rows],
        "webapp_consolidated": [r["webapp_consolidated"] or 0 for r in trend_rows],
        "findings_high": [r["findings_high"] or 0 for r in trend_rows],
        "findings_critical": [r["findings_critical"] or 0 for r in trend_rows],
        "js_secrets": [r["js_secrets"] or 0 for r in trend_rows],
    }

    feedback = {
        key: request.args.get(key, "")
        for key in (
            "deleted", "deleted_count",
            "removed_dirs", "removed_dirs_count",
            "not_found", "not_found_count",
            "invalid", "invalid_count",
            "errors", "error",
        )
    }
    return render_template(
        "index.html",
        targets_total=targets_total,
        runs_total=runs_total,
        totals=totals,
        rows=rows,
        chart=chart,
        feedback=feedback,
    )


def _short_list(items: list[str], limit: int = 8) -> str:
    """Keep redirect URLs below the server's request-line limit."""
    shown = ", ".join(items[:limit])
    extra = len(items) - limit
    return f"{shown} … (+{extra} more)" if extra > 0 else shown


@app.route("/targets/delete", methods=["POST"])
def delete_targets_route():
    domains = request.form.getlist("domain")
    if not domains:
        return redirect(url_for("index", error="No domains selected."))
    result = delete_domains(domains)
    params = {}
    for key in ("deleted", "removed_dirs", "not_found", "invalid"):
        if result[key]:
            params[key] = _short_list(result[key])
            params[f"{key}_count"] = str(len(result[key]))
    if result["errors"]:
        params["errors"] = " | ".join(result["errors"])[:900]
    return redirect(url_for("index", **params))


@app.route("/targets/<domain>")
def target_detail(domain: str):
    """Per-target page: timeline + most recent run breakdown."""
    target = query_one(
        "SELECT * FROM targets WHERE domain = ? COLLATE NOCASE", (domain,)
    )
    if target is None:
        abort(404)

    runs = query(
        """
        SELECT * FROM recon_runs
        WHERE domain = ? COLLATE NOCASE
        ORDER BY run_date DESC, run_id DESC
        """,
        (domain,),
    )
    if not runs:
        abort(404)

    latest = runs[0]

    # Trend series for the chart (oldest → newest).
    trend = list(reversed(runs))
    chart = {
        "labels": [r["run_date"] or r["run_id"] for r in trend],
        "subdomains": [r["subdomains"] or 0 for r in trend],
        "ips": [r["ips"] or 0 for r in trend],
        "webapp_consolidated": [r["webapp_consolidated"] or 0 for r in trend],
        "findings_high": [r["findings_high"] or 0 for r in trend],
        "findings_critical": [r["findings_critical"] or 0 for r in trend],
        "js_secrets": [r["js_secrets"] or 0 for r in trend],
    }

    return render_template(
        "target.html",
        target=target,
        latest=latest,
        runs=runs,
        chart=chart,
    )


@app.route("/targets/<domain>/monitor")
def monitor(domain: str):
    """Per-target DNS monitoring page: module runs, host/record history
    (-dh) and FDNS snapshots (-fs). Everything comes from the monitor_*
    tables; the module report files are reachable through monitor_artifact()
    below (whitelisted, like ARTIFACT_KINDS)."""
    target = query_one("SELECT * FROM targets WHERE domain = ? COLLATE NOCASE", (domain,))
    if target is None:
        abort(404)
    domain = target["domain"]

    module_runs = monitor_query(
        "SELECT * FROM monitor_runs WHERE domain = ? COLLATE NOCASE ORDER BY run_date DESC, run_id DESC",
        (domain,),
    )
    latest_history = monitor_query_one(
        """SELECT * FROM monitor_runs
           WHERE domain = ? COLLATE NOCASE AND module = 'dns-history' AND status = 'finished'
           ORDER BY run_id DESC LIMIT 1""",
        (domain,),
    )
    latest_fdns = monitor_query_one(
        """SELECT * FROM monitor_runs
           WHERE domain = ? COLLATE NOCASE AND module = 'fdns-snapshot' AND status = 'finished'
           ORDER BY run_id DESC LIMIT 1""",
        (domain,),
    )

    status = request.args.get("status", "all").strip()
    q = request.args.get("q", "").strip()
    host_sel = request.args.get("host", "").strip()
    page = max(int(request.args.get("page", "1") or 1), 1)
    per_page = 100

    history_counts = {"total": 0, "active": 0, "gone": 0}
    host_rows: list[sqlite3.Row] = []
    hosts_total = 0
    hosts_pages = 1
    records: list[sqlite3.Row] = []
    if latest_history is not None:
        latest_rid = latest_history["run_id"]
        row = monitor_query_one(
            """SELECT COUNT(*) AS total,
                      COALESCE(SUM(CASE WHEN last_seen_run_id = ? THEN 1 ELSE 0 END), 0) AS active,
                      COALESCE(SUM(CASE WHEN last_seen_run_id <> ? THEN 1 ELSE 0 END), 0) AS gone
               FROM dns_history_hosts WHERE domain = ? COLLATE NOCASE""",
            (latest_rid, latest_rid, domain),
        )
        if row is not None:
            history_counts = {"total": row["total"], "active": row["active"], "gone": row["gone"]}

        where = ["domain = ? COLLATE NOCASE"]
        params: list = [domain]
        if status == "active":
            where.append("last_seen_run_id = ?")
            params.append(latest_rid)
        elif status == "gone":
            where.append("last_seen_run_id <> ?")
            params.append(latest_rid)
        if q:
            where.append("fqdn LIKE ? ESCAPE '\\'")
            params.append(f"%{_like_escape(q)}%")
        where_sql = " AND ".join(where)
        cnt = monitor_query_one(f"SELECT COUNT(*) AS c FROM dns_history_hosts WHERE {where_sql}", tuple(params))
        hosts_total = cnt["c"] if cnt is not None else 0
        hosts_pages = max((hosts_total + per_page - 1) // per_page, 1)
        host_rows = monitor_query(
            f"""SELECT fqdn, first_seen_run_id, last_seen_run_id, first_seen_at, last_seen_at, source
                FROM dns_history_hosts WHERE {where_sql}
                ORDER BY fqdn LIMIT ? OFFSET ?""",
            tuple(params) + (per_page, (page - 1) * per_page),
        )
        if host_sel:
            records = monitor_query(
                """SELECT rrtype, value, first_seen_run_id, last_seen_run_id
                   FROM dns_history_records
                   WHERE domain = ? COLLATE NOCASE AND fqdn = ? COLLATE NOCASE
                   ORDER BY rrtype, value""",
                (domain, host_sel),
            )

    snapshot_runs = [r for r in module_runs if r["module"] == "fdns-snapshot"]
    snapshot_sel = request.args.get("snapshot", "").strip()
    snapshot_q = request.args.get("sq", "").strip()
    include_wildcard = request.args.get("wildcard", "") == "1"
    snapshot_rows: list[sqlite3.Row] = []
    snapshot_total = 0
    snapshot_pages = 1
    snapshot_counts = {"total": 0, "wildcard": 0}
    if snapshot_sel and MONITOR_RUN_RE.match(snapshot_sel) and snapshot_sel.startswith("fdns_"):
        snap_per_page = 200
        snap_page = max(int(request.args.get("spage", "1") or 1), 1)
        where = ["domain = ? COLLATE NOCASE", "snapshot_run_id = ?"]
        params = [domain, snapshot_sel]
        if snapshot_q:
            where.append("fqdn LIKE ? ESCAPE '\\'")
            params.append(f"%{_like_escape(snapshot_q)}%")
        where_sql = " AND ".join(where)
        cnt = monitor_query_one(
            f"""SELECT COUNT(*) AS c,
                       COALESCE(SUM(CASE WHEN wildcard = 1 THEN 1 ELSE 0 END), 0) AS w
                FROM fdns_snapshots WHERE {where_sql}""",
            tuple(params),
        )
        if cnt is not None:
            snapshot_counts = {"total": cnt["c"], "wildcard": cnt["w"]}
        if not include_wildcard:
            where_sql += " AND wildcard = 0"
        cnt2 = monitor_query_one(f"SELECT COUNT(*) AS c FROM fdns_snapshots WHERE {where_sql}", tuple(params))
        snapshot_total = cnt2["c"] if cnt2 is not None else 0
        snapshot_pages = max((snapshot_total + snap_per_page - 1) // snap_per_page, 1)
        snapshot_rows = monitor_query(
            f"""SELECT fqdn, rrtype, value, wildcard FROM fdns_snapshots
                WHERE {where_sql} ORDER BY fqdn, rrtype, value LIMIT ? OFFSET ?""",
            tuple(params) + (snap_per_page, (snap_page - 1) * snap_per_page),
        )
        request_snap_page = snap_page
    else:
        request_snap_page = 1

    return render_template(
        "monitor.html",
        target=target,
        module_runs=module_runs,
        latest_history=latest_history,
        latest_fdns=latest_fdns,
        history_counts=history_counts,
        hosts=host_rows,
        hosts_total=hosts_total,
        hosts_pages=hosts_pages,
        page=page,
        per_page=per_page,
        status=status,
        q=q,
        host_sel=host_sel,
        records=records,
        snapshot_runs=snapshot_runs,
        snapshot_sel=snapshot_sel,
        snapshot_q=snapshot_q,
        include_wildcard=include_wildcard,
        snapshot_rows=snapshot_rows,
        snapshot_total=snapshot_total,
        snapshot_pages=snapshot_pages,
        snapshot_page=request_snap_page,
        snapshot_counts=snapshot_counts,
        monitor_kinds=MONITOR_ARTIFACT_KINDS,
    )


@app.route("/targets/<domain>/correlation")
def correlation(domain: str):
    """Per-target horizontal domain correlation (sources/hdc.sh): accepted
    domains from correlated_domains with score/signals/evidence, filterable
    and paginated. Reads only the DB; the raw artifacts remain reachable
    through artifact() (correlation_* kinds)."""
    target = query_one("SELECT * FROM targets WHERE domain = ? COLLATE NOCASE", (domain,))
    if target is None:
        abort(404)
    domain = target["domain"]

    q = request.args.get("q", "").strip()
    level = request.args.get("level", "accepted").strip()
    if level not in ("accepted", "review", "all"):
        level = "accepted"
    page = max(int(request.args.get("page", "1") or 1), 1)
    per_page = 100
    where = ["domain = ? COLLATE NOCASE"]
    params: list = [domain]
    if level != "all":
        where.append("level = ?")
        params.append(level)
    if q:
        where.append("(fqdn LIKE ? ESCAPE '\\' OR signals LIKE ? ESCAPE '\\' OR evidence LIKE ? ESCAPE '\\')")
        like = f"%{_like_escape(q)}%"
        params.extend([like, like, like])
    where_sql = " AND ".join(where)
    cnt = monitor_query_one(f"SELECT COUNT(*) AS c FROM correlated_domains WHERE {where_sql}", tuple(params))
    total = cnt["c"] if cnt is not None else 0
    lv = monitor_query_one(
        """SELECT COUNT(*) AS total,
                  COALESCE(SUM(CASE WHEN level = 'accepted' THEN 1 ELSE 0 END), 0) AS accepted,
                  COALESCE(SUM(CASE WHEN level = 'review' THEN 1 ELSE 0 END), 0) AS review
           FROM correlated_domains WHERE domain = ? COLLATE NOCASE""",
        (domain,),
    )
    counts = {"total": lv["total"] if lv else 0, "accepted": lv["accepted"] if lv else 0, "review": lv["review"] if lv else 0}
    latest_run = monitor_query_one(
        "SELECT run_id FROM recon_runs WHERE domain = ? COLLATE NOCASE ORDER BY run_id DESC LIMIT 1",
        (domain,),
    )
    latest_dom = monitor_query_one(
        "SELECT last_seen_run_id AS rid FROM correlated_domains WHERE domain = ? COLLATE NOCASE ORDER BY last_seen_run_id DESC LIMIT 1",
        (domain,),
    )
    pages = max((total + per_page - 1) // per_page, 1)
    rows = monitor_query(
        f"""SELECT fqdn, score, level, signals, evidence, first_seen_run_id, last_seen_run_id
            FROM correlated_domains WHERE {where_sql}
            ORDER BY score DESC, fqdn LIMIT ? OFFSET ?""",
        tuple(params) + (per_page, (page - 1) * per_page),
    )
    return render_template(
        "correlation.html",
        target=target,
        rows=rows,
        total=total,
        page=page,
        per_page=per_page,
        pages=pages,
        q=q,
        level=level,
        counts=counts,
        latest_run_id=latest_run["run_id"] if latest_run is not None else (latest_dom["rid"] if latest_dom is not None else None),
    )


@app.route("/targets/<domain>/monitor/<run_id>/<kind>")
def monitor_artifact(domain: str, run_id: str, kind: str):
    """Paginated view of one whitelisted module artifact (e.g. the -dh
    changes file, the -fs snapshot TSV). run_id is the module run id
    (history_YYYYMMDD / fdns_YYYYMMDD) — no recon_runs row involved."""
    spec = MONITOR_ARTIFACT_KINDS.get(kind)
    if spec is None:
        abort(404)
    m = MONITOR_RUN_RE.match(run_id)
    if not m or m.group(1) != spec["module"]:
        abort(404)
    target = query_one("SELECT * FROM targets WHERE domain = ? COLLATE NOCASE", (domain,))
    if target is None:
        abort(404)
    domain = target["domain"]
    date = m.group(2)
    run = {
        "domain": domain,
        "run_id": run_id,
        "run_date": f"{date[:4]}-{date[4:6]}-{date[6:]}",
        "mode": spec["module"],
        "report_dir": _monitor_report_dir(domain, run_id),
    }
    path = safe_report_path(run["report_dir"], spec["file"].format(date=date))
    items = _read_lines(path)

    q = request.args.get("q", "").strip()
    filtered = filter_substring(items, q) if q else items
    page = max(int(request.args.get("page", "1") or 1), 1)
    per_page = int(request.args.get("per_page", "100") or 100)
    per_page = max(min(per_page, 500), 25)
    page_items, total, pages = paginate(filtered, page, per_page)

    template = "_artifact_table.html" if request.headers.get("HX-Request") else "artifact.html"
    return render_template(
        template,
        domain=domain,
        run=run,
        kind=kind,
        spec=spec,
        items=page_items,
        total=total,
        unfiltered_total=len(items),
        page=page,
        pages=pages,
        per_page=per_page,
        q=q,
        file_exists=path.is_file(),
        file_path=str(path),
    )


@app.route("/runs")
def runs():
    """Searchable / filterable run table — designed for HTMX partials."""
    domain = request.args.get("domain", "").strip()
    mode = request.args.get("mode", "").strip()
    page = max(int(request.args.get("page", "1") or 1), 1)
    per_page = 25
    offset = (page - 1) * per_page

    where = []
    params: list = []
    if domain:
        where.append("domain LIKE ? COLLATE NOCASE")
        params.append(f"%{domain}%")
    if mode:
        where.append("mode = ?")
        params.append(mode)
    where_sql = ("WHERE " + " AND ".join(where)) if where else ""

    rows = query(
        f"""
        SELECT * FROM recon_runs
        {where_sql}
        ORDER BY run_date DESC, run_id DESC
        LIMIT ? OFFSET ?
        """,
        tuple(params) + (per_page, offset),
    )
    total = query_one(
        f"SELECT COUNT(*) AS c FROM recon_runs {where_sql}", tuple(params)
    )["c"]

    modes = [r["mode"] for r in query("SELECT DISTINCT mode FROM recon_runs WHERE mode IS NOT NULL ORDER BY mode")]

    template = "_runs_table.html" if request.headers.get("HX-Request") else "runs.html"
    return render_template(
        template,
        rows=rows,
        total=total,
        page=page,
        per_page=per_page,
        domain=domain,
        mode=mode,
        modes=modes,
    )


# ---------------------------------------------------------------------------
# Drill-down routes — read content out of report_dir/*.txt for a given run
# ---------------------------------------------------------------------------


@app.route("/targets/<domain>/<run_id>/<kind>")
def artifact(domain: str, run_id: str, kind: str):
    """Paginated, filterable view of a single artifact file (e.g. the
    list of alive subdomains for a specific run). The set of supported
    `kind` slugs is the keys of ARTIFACT_KINDS — anything else is 404."""
    spec = ARTIFACT_KINDS.get(kind)
    if spec is None:
        abort(404)

    run = _get_run_or_404(domain, run_id)
    path = safe_report_path(run["report_dir"], spec["file"])

    skip_comments = spec.get("hint") == "comment"
    items = _read_lines(path, skip_comments=skip_comments)

    q = request.args.get("q", "").strip()
    filtered = filter_substring(items, q) if q else items

    page = max(int(request.args.get("page", "1") or 1), 1)
    per_page = int(request.args.get("per_page", "100") or 100)
    per_page = max(min(per_page, 500), 25)
    page_items, total, pages = paginate(filtered, page, per_page)

    template = "_artifact_table.html" if request.headers.get("HX-Request") else "artifact.html"
    return render_template(
        template,
        domain=run["domain"],
        run=run,
        kind=kind,
        spec=spec,
        items=page_items,
        total=total,
        unfiltered_total=len(items),
        page=page,
        pages=pages,
        per_page=per_page,
        q=q,
        file_exists=path.is_file(),
        file_path=str(path),
    )


@app.route("/targets/<domain>/<run_id>/findings")
def findings(domain: str, run_id: str):
    """Nuclei findings (nuclei_scan.result + nuclei_web_fuzzing.result) plus
    subdomain-takeover candidates (domains_takeover.txt), SaaS
    misconfiguration hits (webapp_saas_misconfig.txt), GraphQL
    introspection exposure (webapp_graphql_introspection.txt), public S3
    buckets (s3_buckets_found.txt) and exposed MCP servers
    (mcp_exposure_findings.txt), parsed and merged into one list.
    Supports filtering by severity (multi-select) and free-text search
    across template/url."""
    run = _get_run_or_404(domain, run_id)
    base = safe_report_path(run["report_dir"])

    findings_all: list[dict] = []
    for fname in ("nuclei_scan.result", "nuclei_web_fuzzing.result"):
        # safe_report_path validates each path individually
        fpath = safe_report_path(run["report_dir"], "scan", "nuclei", fname)
        for f in parse_nuclei(fpath):
            f["source"] = fname
            findings_all.append(f)

    takeover_path = safe_report_path(run["report_dir"], "domains_takeover.txt")
    for f in parse_takeover(takeover_path):
        f["source"] = "domains_takeover.txt"
        findings_all.append(f)

    saas_misconfig_path = safe_report_path(run["report_dir"], "webapp_saas_misconfig.txt")
    for f in parse_saas_misconfig(saas_misconfig_path):
        f["source"] = "webapp_saas_misconfig.txt"
        findings_all.append(f)

    graphql_introspection_path = safe_report_path(run["report_dir"], "webapp_graphql_introspection.txt")
    for f in parse_graphql_introspection(graphql_introspection_path):
        f["source"] = "webapp_graphql_introspection.txt"
        findings_all.append(f)

    s3_bucket_path = safe_report_path(run["report_dir"], "s3_buckets_found.txt")
    for f in parse_s3_bucket_scan(s3_bucket_path):
        f["source"] = "s3_buckets_found.txt"
        findings_all.append(f)

    mcp_exposure_path = safe_report_path(run["report_dir"], "mcp_exposure_findings.txt")
    for f in parse_mcp_exposure(mcp_exposure_path):
        f["source"] = "mcp_exposure_findings.txt"
        findings_all.append(f)

    # Severity filter — accept ?severity=critical&severity=high...
    sev_filter = set(s.lower() for s in request.args.getlist("severity") if s)
    if sev_filter:
        findings_all = [f for f in findings_all if f["severity"] in sev_filter]

    q = request.args.get("q", "").strip()
    if q:
        needle = q.lower()
        findings_all = [
            f for f in findings_all
            if needle in f["template"].lower() or needle in f["url"].lower()
        ]

    # Sort: severity buckets first (crit > high > med > low > info > unknown),
    # then by template name to keep related findings adjacent.
    sev_order = {"critical": 0, "high": 1, "medium": 2, "low": 3, "info": 4, "unknown": 5}
    findings_all.sort(key=lambda f: (sev_order.get(f["severity"], 9), f["template"]))

    page = max(int(request.args.get("page", "1") or 1), 1)
    per_page = 100
    page_items, total, pages = paginate(findings_all, page, per_page)

    # Per-severity tallies for the chip row at the top of the page.
    counts = {k: 0 for k in SEVERITY_KEYS}
    counts["unknown"] = 0
    for f in findings_all:
        counts[f["severity"]] = counts.get(f["severity"], 0) + 1

    template = "_findings_table.html" if request.headers.get("HX-Request") else "findings.html"
    return render_template(
        template,
        domain=run["domain"],
        run=run,
        findings=page_items,
        counts=counts,
        sev_filter=sev_filter,
        q=q,
        page=page,
        pages=pages,
        total=total,
        base_dir=str(base),
    )


@app.route("/findings")
def findings_global():
    """Cross-target findings — same severity/text filtering as the
    per-run findings() route above, but reads the `findings` table
    (item 2.1) instead of re-parsing every run's raw artifact files, so
    it can span every domain/run without re-opening report_dir N times.
    Adds a `source` filter too, since the table already carries that
    column (nuclei_scan.result / domains_takeover.txt / ...)."""
    sev_filter = {s.lower() for s in request.args.getlist("severity") if s}
    domain_filter = request.args.get("domain", "").strip()
    source_filter = request.args.get("source", "").strip()
    q = request.args.get("q", "").strip()

    # Base filter (domain/source/q) shared by both the chip-row counts and
    # the main listing — severity is layered on top of this ONLY for the
    # main listing, so the chips always reflect "what domain/source/q
    # leaves behind" regardless of which severities are currently toggled.
    base_where = []
    base_params: list = []
    if domain_filter:
        base_where.append("domain LIKE ? COLLATE NOCASE")
        base_params.append(f"%{domain_filter}%")
    if source_filter:
        base_where.append("source = ?")
        base_params.append(source_filter)
    if q:
        base_where.append("(template LIKE ? OR url LIKE ?)")
        needle = f"%{q}%"
        base_params.extend([needle, needle])

    counts = {k: 0 for k in SEVERITY_KEYS}
    counts["unknown"] = 0
    base_where_sql = ("WHERE " + " AND ".join(base_where)) if base_where else ""
    for row in query(
        f"SELECT severity, COUNT(*) AS c FROM findings {base_where_sql} GROUP BY severity",
        tuple(base_params),
    ):
        counts[row["severity"] or "unknown"] = row["c"]

    where = list(base_where)
    params = list(base_params)
    if sev_filter:
        where.append(f"severity IN ({','.join('?' * len(sev_filter))})")
        params.extend(sev_filter)
    where_sql = ("WHERE " + " AND ".join(where)) if where else ""

    total = query_one(f"SELECT COUNT(*) AS c FROM findings {where_sql}", tuple(params))["c"]
    page = max(int(request.args.get("page", "1") or 1), 1)
    per_page = 100
    pages = max((total + per_page - 1) // per_page, 1) if total else 1
    page = max(min(page, pages), 1)
    offset = (page - 1) * per_page

    rows = query(
        f"""
        SELECT * FROM findings {where_sql}
        ORDER BY ingested_at DESC
        LIMIT ? OFFSET ?
        """,
        tuple(params) + (per_page, offset),
    )

    sources = [r["source"] for r in query("SELECT DISTINCT source FROM findings ORDER BY source")]

    return render_template(
        "findings_global.html",
        findings=rows,
        counts=counts,
        sev_filter=sev_filter,
        domain=domain_filter,
        source=source_filter,
        sources=sources,
        q=q,
        page=page,
        pages=pages,
        total=total,
    )


@app.route("/assets")
def assets_global():
    """Cross-target asset inventory (item 4.2) — every subdomain/ip/webapp
    ever seen for any domain, from the `assets` table (item 4.1), with its
    cross-run first/last-seen lifecycle. Same request.args filter idiom as
    findings_global() above (domain/q base filters feed both the status
    chip counts and the main listing; status itself only narrows the main
    listing). status is derived at query time, never stored: an asset is
    'active' when its last_seen_run_id matches the domain's current
    latest_run, 'stale' otherwise (seen before, absent from the most
    recent run) — same CASE expression the schema file's own comment
    describes. exposure score (item 4.3) is a second query: finding count
    from the `findings` table (item 2.1) per asset, joined by substring
    match on url (findings.url is always a full URL or bare host string,
    assets.value is a bare host/ip for subdomain/ip assets and a full URL
    for webapp assets — a LIKE match on the asset value is what actually
    lines up across both shapes, an exact equality would miss the webapp
    case's own full-URL findings rows)."""
    asset_type_filter = request.args.get("asset_type", "").strip()
    domain_filter = request.args.get("domain", "").strip()
    status_filter = request.args.get("status", "").strip()
    q = request.args.get("q", "").strip()

    status_case = """
        CASE WHEN a.last_seen_run_id = (
                 SELECT run_id FROM latest_run WHERE domain = a.domain
             )
             THEN 'active' ELSE 'stale' END
    """

    base_where = []
    base_params: list = []
    if domain_filter:
        base_where.append("a.domain LIKE ? COLLATE NOCASE")
        base_params.append(f"%{domain_filter}%")
    if q:
        base_where.append("a.value LIKE ?")
        base_params.append(f"%{q}%")
    base_where_sql = ("WHERE " + " AND ".join(base_where)) if base_where else ""

    # Status-chip counts: base filters (domain/q) only, same "chips show
    # what the OTHER filters leave behind" rule findings_global() follows.
    status_counts = {"active": 0, "stale": 0}
    for row in query(
        f"""
        SELECT {status_case} AS status, COUNT(*) AS c
        FROM assets a {base_where_sql}
        GROUP BY status
        """,
        tuple(base_params),
    ):
        status_counts[row["status"]] = row["c"]

    asset_types = [r["asset_type"] for r in query("SELECT DISTINCT asset_type FROM assets ORDER BY asset_type")]

    where = list(base_where)
    params = list(base_params)
    if asset_type_filter:
        where.append("a.asset_type = ?")
        params.append(asset_type_filter)
    where_sql = ("WHERE " + " AND ".join(where)) if where else ""

    # status is a computed column, not a real one, so SQLite won't take a
    # plain WHERE on it against the base `assets` table (HAVING needs a
    # GROUP BY this query doesn't have) — wrap the status+exposure-score
    # SELECT in a subquery and filter THAT by status instead.
    status_params = list(params)
    outer_where = []
    if status_filter in ("active", "stale"):
        outer_where.append("status = ?")
        status_params.append(status_filter)
    outer_where_sql = ("WHERE " + " AND ".join(outer_where)) if outer_where else ""

    total = query_one(
        f"""
        SELECT COUNT(*) AS c FROM (
            SELECT {status_case} AS status FROM assets a {where_sql}
        ) {outer_where_sql}
        """,
        tuple(status_params),
    )["c"]
    page = max(int(request.args.get("page", "1") or 1), 1)
    per_page = 100
    pages = max((total + per_page - 1) // per_page, 1) if total else 1
    page = max(min(page, pages), 1)
    offset = (page - 1) * per_page

    # Exposure score (item 4.3): a LEFT JOIN-style correlated subquery so
    # an asset with zero findings still shows up (score 0), not just the
    # ones that have any.
    rows = query(
        f"""
        SELECT * FROM (
            SELECT a.*, {status_case} AS status,
                   (SELECT COUNT(*) FROM findings f
                    WHERE f.domain = a.domain AND f.url LIKE '%' || a.value || '%') AS exposure_score
            FROM assets a
            {where_sql}
        ) {outer_where_sql}
        ORDER BY exposure_score DESC, last_seen_run_id DESC
        LIMIT ? OFFSET ?
        """,
        tuple(status_params) + (per_page, offset),
    )

    return render_template(
        "assets_global.html",
        assets=rows,
        status_counts=status_counts,
        asset_type=asset_type_filter,
        asset_types=asset_types,
        domain=domain_filter,
        status=status_filter,
        q=q,
        page=page,
        pages=pages,
        total=total,
    )


# Files we consciously expose under `/raw/`. Anything else 404s — this
# is not a generic file browser. The intent is to give the operator
# read-only access to artifacts that aren't worth their own parser.
RAW_FILES: dict[str, dict] = {
    "nmap":           {"path": ("scan", "nmap", "nmap_scan.txt"),     "label": "nmap scan"},
    "shodan":         {"path": ("scan", "shodan", "shodan_scan.txt"), "label": "Shodan scan"},
    "llm_prompt":        {"path": ("llm-prompt.txt",),                   "label": "LLM prompt"},
    "domains_diff":   {"path": ("domains_diff.txt",),                 "label": "Subdomains diff"},
    "infra_ipv4_diff":{"path": ("infra_ipv4_diff.txt",),              "label": "Infra IPv4 diff"},
    "webapp_consolidated_diff":{"path": ("webapp_consolidated_diff.txt",), "label": "Consolidated URLs diff"},
    "vhost_diff":     {"path": ("vhost_subdomains_diff.txt",),        "label": "vhosts diff"},
    "email_diff":     {"path": ("email_recon_diff.txt",),             "label": "Emails diff"},
    "nuclei_diff":    {"path": ("scan", "nuclei", "nuclei_scan_diff.txt"), "label": "Nuclei diff"},
}

# How many lines we'll render at most in one chunk. nmap output for a
# /16 scan can be tens of thousands of lines; clipping keeps the page
# responsive. The full file is always available on disk.
RAW_MAX_LINES = 5000


@app.route("/targets/<domain>/<run_id>/raw/<kind>")
def raw_file(domain: str, run_id: str, kind: str):
    """Plain-text view of a whitelisted file. Pure rendering — no
    parsing — wrapped in `<pre>` with monospace and basic line numbers."""
    spec = RAW_FILES.get(kind)
    if spec is None:
        abort(404)
    run = _get_run_or_404(domain, run_id)
    path = safe_report_path(run["report_dir"], *spec["path"])

    if not path.is_file():
        return render_template(
            "raw.html",
            domain=run["domain"], run=run, kind=kind, spec=spec,
            content="", missing=True, path=str(path), truncated=False, total_lines=0,
        )

    lines: list[str] = []
    truncated = False
    total_lines = 0
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for i, raw in enumerate(fh, start=1):
            total_lines = i
            if i <= RAW_MAX_LINES:
                lines.append(raw.rstrip("\n").rstrip("\r"))
            else:
                truncated = True
    content = "\n".join(lines)
    return render_template(
        "raw.html",
        domain=run["domain"], run=run, kind=kind, spec=spec,
        content=content, missing=False, path=str(path),
        truncated=truncated, total_lines=total_lines, max_lines=RAW_MAX_LINES,
    )


@app.route("/targets/<domain>/diff")
def diff_runs(domain: str):
    """Compare two runs of the same target. For artifacts the collector
    already diff'd to disk (subdomains, IPs, URLs, vhosts, emails) we
    show those files verbatim. For artifacts without a precomputed
    diff, we compute a Python set diff on-the-fly. Both runs must
    belong to `domain`."""
    from_id = request.args.get("from", "").strip()
    to_id = request.args.get("to", "").strip()
    if not from_id or not to_id:
        abort(404, description="diff requires from and to query params")
    if from_id == to_id:
        abort(404, description="from and to must be different runs")

    target = query_one(
        "SELECT * FROM targets WHERE domain = ? COLLATE NOCASE", (domain,)
    )
    if target is None:
        abort(404)

    a = _get_run_or_404(domain, from_id)
    b = _get_run_or_404(domain, to_id)

    # Order chronologically — diff means "what changed between older
    # (from) and newer (to)". If the operator picked them backwards,
    # swap so the numbers make sense.
    if (a["run_date"] or "") > (b["run_date"] or ""):
        a, b = b, a

    sections = []
    # The artifacts we can usefully diff: each entry is (slug, label, file).
    diffable = [
        ("subdomains_alive", "Alive subdomains", "domains_alive.txt"),
        ("subdomains_found", "All subdomains",   "domains_found.txt"),
        ("webapp_consolidated", "Consolidated URLs", "webapp_consolidated.txt"),
        ("ips",              "IPs",              "infra_ipv4.txt"),
        ("vhosts_strong",    "vhosts (/etc/hosts)", "etc_hosts_file.txt"),
        ("emails",           "Emails",           "email_recon.txt"),
    ]
    for slug, label, fname in diffable:
        a_path = safe_report_path(a["report_dir"], fname)
        b_path = safe_report_path(b["report_dir"], fname)
        a_set = set(_read_lines(a_path))
        b_set = set(_read_lines(b_path))
        added = sorted(b_set - a_set)
        removed = sorted(a_set - b_set)
        if not added and not removed:
            continue
        sections.append({
            "slug": slug, "label": label, "file": fname,
            "added": added[:200],   # cap per-section to keep page sane
            "removed": removed[:200],
            "added_count": len(added),
            "removed_count": len(removed),
            "common_count": len(a_set & b_set),
        })

    return render_template(
        "diff.html",
        target=target, a=a, b=b, sections=sections,
    )


# Same finding sources + merge logic as findings() above, factored out so
# export_run() (item 3.3) can reuse it without re-querying/re-parsing by
# hand. findings() itself still does its own severity/q filtering and
# pagination on top of this — export_run() wants the raw, unfiltered,
# unpaginated list for a single run.
def _collect_findings_for_run(run) -> list[dict]:
    findings_all: list[dict] = []
    for fname in ("nuclei_scan.result", "nuclei_web_fuzzing.result"):
        fpath = safe_report_path(run["report_dir"], "scan", "nuclei", fname)
        for f in parse_nuclei(fpath):
            f["source"] = fname
            findings_all.append(f)

    takeover_path = safe_report_path(run["report_dir"], "domains_takeover.txt")
    for f in parse_takeover(takeover_path):
        f["source"] = "domains_takeover.txt"
        findings_all.append(f)

    saas_misconfig_path = safe_report_path(run["report_dir"], "webapp_saas_misconfig.txt")
    for f in parse_saas_misconfig(saas_misconfig_path):
        f["source"] = "webapp_saas_misconfig.txt"
        findings_all.append(f)

    graphql_introspection_path = safe_report_path(run["report_dir"], "webapp_graphql_introspection.txt")
    for f in parse_graphql_introspection(graphql_introspection_path):
        f["source"] = "webapp_graphql_introspection.txt"
        findings_all.append(f)

    s3_bucket_path = safe_report_path(run["report_dir"], "s3_buckets_found.txt")
    for f in parse_s3_bucket_scan(s3_bucket_path):
        f["source"] = "s3_buckets_found.txt"
        findings_all.append(f)

    mcp_exposure_path = safe_report_path(run["report_dir"], "mcp_exposure_findings.txt")
    for f in parse_mcp_exposure(mcp_exposure_path):
        f["source"] = "mcp_exposure_findings.txt"
        findings_all.append(f)

    sev_order = {"critical": 0, "high": 1, "medium": 2, "low": 3, "info": 4, "unknown": 5}
    findings_all.sort(key=lambda f: (sev_order.get(f["severity"], 9), f["template"]))
    return findings_all


@app.route("/targets/<domain>/<run_id>/export")
def export_run(domain: str, run_id: str):
    """Standalone, self-contained HTML snapshot of one run — same data
    target_detail()/findings() already assemble, rendered into a single
    file with inlined CSS and no CDN/HTMX dependencies, so it still opens
    and reads correctly offline or years after this dashboard is gone.
    Downloaded as an attachment rather than rendered inline."""
    run = _get_run_or_404(domain, run_id)

    findings_all = _collect_findings_for_run(run)

    subdomains_path = safe_report_path(run["report_dir"], ARTIFACT_KINDS["subdomains_alive"]["file"])
    subdomains = _read_lines(subdomains_path)

    html = render_template(
        "export_standalone.html",
        domain=domain,
        run=run,
        findings=findings_all,
        subdomains=subdomains,
        generated_at=datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC"),
    )
    return Response(
        html,
        mimetype="text/html",
        headers={"Content-Disposition": f'attachment; filename="{domain}-{run_id}.html"'},
    )


# Minimum query length for /search (item 3.4): a 1-2 char query against
# every *.txt file of every known run's report_dir is the one pathological
# case worth a trivial guard — full grep-on-demand over the whole corpus
# for "e" or "a" would be slow and the results list useless anyway.
SEARCH_MIN_QUERY_LEN = 3


def _fts5_match_query(q: str) -> str:
    """Turns free-text user input into a safe FTS5 MATCH query. Each
    whitespace-separated word becomes a quoted phrase-prefix term
    (`"word"*`) — quoting makes any FTS5-reserved character in the word
    (`"`, `*`, `:`, `(`, parens, hyphens, ...) literal instead of query
    syntax (embedded `"` is doubled, the standard FTS5 string-literal
    escape), and the trailing `*` keeps the old grep's "found this
    substring, not necessarily a whole word" feel for the last token of
    the term. Multiple words are implicitly ANDed by FTS5, same as typing
    them space-separated with no operator."""
    return " ".join(f'"{word.replace(chr(34), chr(34) * 2)}"*' for word in q.split())


@app.route("/search")
def search():
    """Cross-target text search over search_index (schema: see
    support/runtime/schema/collector-results.sql), an FTS5 virtual table
    populated by ingest_search_index() (functions/db_usage.sh) from every
    *.txt file in each run's report_dir, replacing the grep-on-demand
    this route used to do live on every request. ingest_search_index()
    only keeps the latest run per domain indexed, so this already has the
    same "latest run only" scope the old grep loop (via the latest_run
    view) enforced by construction."""
    q = request.args.get("q", "").strip()
    if not q or len(q) < SEARCH_MIN_QUERY_LEN:
        return render_template("search.html", results=[], q=q, too_short=bool(q and len(q) < SEARCH_MIN_QUERY_LEN))

    rows = query(
        """
        SELECT domain, run_id, file, line_no, content
        FROM search_index
        WHERE search_index MATCH ?
        ORDER BY rank
        LIMIT 200
        """,
        (_fts5_match_query(q),),
    )
    results = [
        {
            "domain": r["domain"],
            "run_id": r["run_id"],
            "file": r["file"],
            "line_no": r["line_no"],
            "line": r["content"],
        }
        for r in rows
    ]

    return render_template("search.html", results=results, q=q, too_short=False)


@app.route("/health")
def health():
    """Cheap liveness probe: open the DB and count targets."""
    try:
        n = query_one("SELECT COUNT(*) AS c FROM targets")["c"]
        return {"ok": True, "targets": n, "db": str(DB_PATH)}
    except Exception as exc:  # pragma: no cover
        return {"ok": False, "error": str(exc)}, 503


@app.errorhandler(404)
def not_found(_):
    return render_template("error.html", code=404, message="Not found"), 404


@app.errorhandler(503)
def unavailable(err):
    return render_template("error.html", code=503, message=str(err.description)), 503


if __name__ == "__main__":
    # Dev-only entrypoint. Production is gunicorn launched by
    # start_web_report() in functions/utils.sh.
    app.run(
        host=os.environ.get("WEB_REPORT_CONTAINER_ADDRESS", "127.0.0.1"),
        port=int(os.environ.get("WEB_REPORT_CONTAINER_PORT", "8000")),
        debug=False,
    )
