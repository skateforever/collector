#!/bin/bash
#############################################################
#                                                           #
# web-report dashboard lifecycle.                           #
#                                                           #
# The dashboard (Flask+HTMX under gunicorn) has read        #
# paths only (mode=ro) + the explicit domain delete         #
# and can be launched two ways:                              #
#                                                           #
#   * background — spawned at the tail of a recon run so    #
#                  the operator can browse results the      #
#                  moment the run finishes.                 #
#   * foreground — spawned by `collector --report-up` alone, #
#                  exec-replacing the collector process so  #
#                  Ctrl-C reaches gunicorn cleanly.         #
#                                                           #
# Both are the SAME service identity, though — one shared    #
# pidfile/logfile under support/web-report/run/. (The cross-  #
# run, cross-domain SQLite results DB used to be a sibling    #
# of that, support/web-report/db/, but now lives on its own   #
# at support/database/ — shared with collector-mcp.py, not    #
# owned by the dashboard.) web-report isn't a per-scan         #
# artifact; it's a tool-level long-lived process, so its own    #
# runtime state lives with the tool, not scattered into           #
# whichever outputs/${domain}/recon_${date}/ happened to spawn it. #
# One shared identity also means --shutdown can stop EITHER         #
# launch mode, not just a foreground one.                            #
#                                                           #
# One implementation (run_web_report) handles both; the     #
# public wrappers below are the historical entry points.    #
#                                                           #
# Exposes:                                                  #
#   * web_report_run_dir               (path helper)         #
#   * web_report_pidfile               (path helper)         #
#   * web_report_logfile               (path helper)         #
#   * run_web_report                   (mode-parameterized)  #
#   * start_web_report                 (background wrapper)  #
#   * start_web_report_foreground      (foreground wrapper)  #
#   * stop_web_report                  (SIGTERM→SIGKILL)     #
#                                                           #
# Depends on start_cloudflare_tunnel from                   #
# functions/cloudflare_tunnel.sh (optional add-on).         #
#                                                           #
#############################################################

# web_report_run_dir — support/web-report/run. Same tool-level
# lifecycle as the DB (now at support/database/, no longer a sibling
# directory), not scoped to any one scan — see file header. mkdir -p
# defensively; also tracked in git via a .gitkeep (same pattern as
# support/database) so a fresh checkout/image already has it.
web_report_run_dir(){
    local app_dir="${web_report_dir}"
    [[ "${app_dir}" != /* ]] && app_dir="${collector_path:-.}/${app_dir}"
    echo "${app_dir}/run"
}

# web_report_pidfile / web_report_logfile — path resolvers shared by every
# start/stop path (background AND foreground alike, per the file header).
# Kept as helpers so nothing drifts out of sync between them.
# web_report_pidfile_path/web_report_logfile_path have no conf.d
# default (there's no matching variable in operation.conf) — they're a
# full-path override escape hatch, left unset normally so the resolver
# below falls through to web_report_run_dir() + the *_name variables.
web_report_pidfile(){
    echo "${web_report_pidfile_path:-$(web_report_run_dir)/${web_report_pidfile_name}}"
}
web_report_logfile(){
    echo "${web_report_logfile_path:-$(web_report_run_dir)/${web_report_logfile_name}}"
}

# _web_report_pid_is_live — is this PID actually OUR dashboard process,
# not merely a live PID?
#
# support/web-report/run/ (where the pidfile lives) is bind-mounted from the host
# (WEB_REPORT_RUN_DIR), so the SAME pidfile is visible across DIFFERENT
# containers/PID-namespaces that mount it — but a PID number only means
# something within the namespace that assigned it. `kill -0 "$pid"` alone
# answers "does a process with this number exist in MY namespace", not
# "is it the gunicorn/python3 I started" — and PID 1 ALWAYS exists (it's
# each container's own init process), so a pidfile left over from a
# foreground `--report-up` run (where gunicorn exec'd into PID 1) reads
# back as "pid 1, alive" in the NEXT container too, where PID 1 is
# `collector` itself. Confirmed: this caused start_web_report to
# false-positive "already running (pid 1)" and skip starting the real
# dashboard, and later made its SIGTERM-based stop target collector's
# own PID 1 — i.e. itself — recursing through the SIGTERM trap.
# /proc/<pid>/cmdline disambiguates: only a real gunicorn or `python3
# app.py` process matches.
_web_report_pid_is_live(){
    local _pid="$1"
    [[ -n "${_pid}" ]] || return 1
    kill -0 "${_pid}" 2>/dev/null || return 1
    local _cmdline
    _cmdline="$(tr '\0' ' ' < "/proc/${_pid}/cmdline" 2>/dev/null)"
    [[ "${_cmdline}" == *gunicorn* || "${_cmdline}" == *app.py* ]]
}

# run_web_report — single implementation behind start_web_report (called
# at the tail of a recon run, backgrounded) and start_web_report_foreground
# (called by `collector --report-up` alone, exec-replaces this shell).
#
# Everything the two variants used to duplicate lives here:
#   * resolution of app_dir / host / port / db
#   * "already running?" pidfile check with stale-file cleanup
#   * env-var exports consumed by app.py
#   * gunicorn preferred, python3 app.py fallback
#
# Mode-dependent behavior is fenced by "$1":
#   background  — nohup + &, optional cloudflare tunnel, returns after
#                 confirming the child is alive. A missing app_dir / DB is
#                 a soft skip (return 0) so a recon run isn't aborted by a
#                 missing UI.
#   foreground  — exec so gunicorn takes over PID $$, no tunnel, no
#                 return-on-success (exec never returns). Preflight
#                 failures are hard errors (return 1) since the whole
#                 point of the invocation is to serve the UI.
# Both modes write the SAME logfile now — foreground also tees its
# stdout/stderr there in addition to the live terminal, so the shared log
# has a continuous history regardless of how the dashboard was started.
run_web_report(){
    local mode="$1"
    local tag                    # log-line prefix and pidfile lookup key
    case "${mode}" in
        background) tag="start_web_report" ;;
        foreground) tag="start_web_report_foreground" ;;
        *) echo "run_web_report: unknown mode '${mode}'" >&2; return 2 ;;
    esac

    # The dashboard used to start unconditionally at the tail of every
    # recon — but collector is the container's PID 1, so the instant it
    # exited afterward, the kernel SIGKILLed the whole PID namespace
    # (dashboard included), regardless of docker run --rm. Rather than
    # keep every recon's container alive "just in case", the dashboard
    # now only ever starts when the operator explicitly asked for it via
    # -ru|--report-up — background mode is a silent no-op otherwise.
    # Foreground mode needs no such gate: it's only ever reached via the
    # --report-up-alone dispatch in collector, so report_up_check is
    # already implied.
    if [[ "${mode}" == "background" && "${report_up_check:-}" != "yes" ]]; then
        return 0
    fi

    local app_dir="${web_report_dir}"
    [[ "${app_dir}" != /* ]] && app_dir="${collector_path:-.}/${app_dir}"
    local bind_address="${web_report_container_address}"
    local port="${web_report_container_port}"
    # host_address/host_port are what the OPERATOR types into a browser —
    # never the same thing as ${bind_address} above when it's 0.0.0.0 (a
    # bind address, meaningless to open in a browser). See the comments
    # on web_report_host_address/web_report_host_port in
    # conf.d/operation.conf.
    local host_address="${web_report_host_address}"
    local host_port="${web_report_host_port:-${port}}"
    local db="${collector_db}"
    mkdir -p "$(web_report_run_dir)" 2>/dev/null
    local pidfile logfile
    pidfile="$(web_report_pidfile)"
    logfile="$(web_report_logfile)"

    if [[ ! -d "${app_dir}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} ${tag}: ${app_dir} not found."
        [[ "${mode}" == "foreground" ]] && return 1 || return 0
    fi
    # DB preflight was missing in the old background path; adding it here
    # so both modes fail cleanly instead of letting Flask return 503 later.
    if [[ ! -f "${db}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} ${tag}: ${collector_db_name} not found at ${db}."
        if [[ "${mode}" == "foreground" ]]; then
            echo -e "  no scan has completed on this outputs dir, so there is nothing to render."
            return 1
        fi
        # Background: still soft-skip — the recon that called us will
        # write the DB on the next db_usage call, and a re-invocation
        # will find it.
        return 0
    fi

    # ─── already-running detection ─────────────────────────────────────
    # One shared pidfile for both launch modes (see file header) — a live
    # process behind it blocks starting a new instance in ANY mode, both
    # would race on the same TCP port.
    if [[ -s "${pidfile}" ]]; then
        local check_pid
        check_pid="$(cat "${pidfile}" 2>/dev/null)"
        if ! _web_report_pid_is_live "${check_pid}"; then
            # Stale pidfile from a previous run (or a previous CONTAINER —
            # see _web_report_pid_is_live) — clean and move on.
            rm -f "${pidfile}"
        else
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} ${tag}: already running (pid ${check_pid}) — access the dashboard at http://${host_address}:${host_port}"
            if [[ "${mode}" == "foreground" ]]; then
                echo -e "  stop it with ${yellow}collector --shutdown${reset} (or ${yellow}collector-docker --shutdown${reset}) before starting a new one."
                return 1
            fi
            return 0
        fi
    fi

    # Even without a matching pidfile, the TCP port may already be taken
    # (someone started gunicorn by hand, or a sibling container is
    # publishing to it). Refuse rather than let the launcher fail with an
    # opaque 'address already in use'. `ss` is present in the collector
    # image; when unavailable we silently skip this check and let gunicorn
    # surface the error itself.
    if command -v ss >/dev/null 2>&1; then
        if ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${port}$"; then
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} ${tag}: port ${port} is already bound by another process."
            if [[ "${mode}" == "foreground" ]]; then
                echo -e "  free the port or set ${yellow}web_report_container_port${reset} in conf.d/operation.conf to a different value."
                return 1
            fi
            return 0
        fi
    fi

    # Launcher selection is shared. Missing both binaries is a soft skip
    # in background (the recon carries on without a UI) but a hard error
    # in foreground (nothing else to do).
    local launcher=""
    if command -v gunicorn >/dev/null 2>&1; then
        launcher="gunicorn"
    elif command -v python3 >/dev/null 2>&1; then
        launcher="python3"
    else
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} ${tag}: neither gunicorn nor python3 found."
        [[ "${mode}" == "foreground" ]] && return 1 || return 0
    fi

    export COLLECTOR_DB="${db}"
    export COLLECTOR_OUTPUT_DIR="${output_dir}"
    export WEB_REPORT_CONTAINER_ADDRESS="${bind_address}"
    export WEB_REPORT_CONTAINER_PORT="${port}"

    if [[ "${mode}" == "foreground" ]]; then
        cd "${app_dir}" || return 1
        # Duplicate stdout/stderr to the shared logfile in addition to the
        # live terminal — tee via process substitution keeps Ctrl-C and
        # streaming output working normally; the redirection survives the
        # exec below since file descriptors carry over, only the program
        # image changes. Set up BEFORE the "serving at" announcement so
        # that line lands in the shared log too, not just the terminal.
        exec > >(tee -a "${logfile}") 2>&1
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} The web-report dashboard is up — access it at http://${host_address}:${host_port} (Ctrl-C or --shutdown to stop)"
        # Record OUR pid before exec — after exec, $$ is inherited by
        # gunicorn (same PID, different program), so --shutdown still
        # targets the right process. Written to a temp path + rename so a
        # concurrent --shutdown never sees a half-written file.
        echo "$$" > "${pidfile}.tmp" && mv "${pidfile}.tmp" "${pidfile}"
        if [[ "${launcher}" == "gunicorn" ]]; then
            exec gunicorn --workers 1 --bind "${bind_address}:${port}" \
                --access-logfile - --error-logfile - app:app
        else
            exec python3 app.py
        fi
        # exec should have replaced us. If we reach here, exec itself failed.
        rm -f "${pidfile}"
        return 1
    fi

    # ─── background path ───────────────────────────────────────────────
    (
        cd "${app_dir}" || exit 1
        if [[ "${launcher}" == "gunicorn" ]]; then
            nohup gunicorn --workers 1 --bind "${bind_address}:${port}" \
                --access-logfile - --error-logfile - app:app \
                >> "${logfile}" 2>&1 &
        else
            nohup python3 app.py >> "${logfile}" 2>&1 &
        fi
        echo $! > "${pidfile}"
    )

    sleep 1
    if [[ -s "${pidfile}" ]] && _web_report_pid_is_live "$(cat "${pidfile}")"; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} The web-report dashboard is up — access it at http://${host_address}:${host_port}"
    else
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} ${tag}: failed to start (see ${logfile})"
        rm -f "${pidfile}"
        return 1
    fi

    # Optional Cloudflare quick-tunnel — gives the gunicorn we just started
    # an ephemeral https://*.trycloudflare.com URL so the dashboard is
    # reachable without exposing the VPS IP/port. Opt-in via conf.d/operation.conf.
    # Only meaningful for the background path (foreground is one-shot).
    if [[ "${cloudflare_tunnel}" == "yes" ]]; then
        start_cloudflare_tunnel "${port}"
    fi
}

# Thin wrappers preserve the historical call-sites (domains_recon.sh,
# url_recon.sh, collector) — no other file had to change for the refactor.
start_web_report(){ run_web_report background; }
start_web_report_foreground(){ run_web_report foreground; }

# stop_web_report — counterpart of BOTH start_web_report and
# start_web_report_foreground, now that they share one pidfile (see file
# header). Signals the gunicorn master recorded in the pidfile with
# SIGTERM (which gunicorn handles gracefully), waits up to 5 seconds, then
# escalates to SIGKILL. Also cleans up stale pidfiles. Returns 0 on
# success or when there was nothing to stop, 1 only if the kill
# escalation failed.
#
# Note on containers: when the dashboard was started via `collector-docker
# --report-up`, the gunicorn PID lives inside that container's PID
# namespace, not the host's. `collector-docker --shutdown` handles that
# case by running `docker stop` from the host; this function is the
# in-container half, invoked when the operator hits `collector
# --shutdown` inside the same container (or runs the collector
# natively on the host), or when collector's own SIGINT/SIGTERM traps
# call it before exiting so a combined recon+--report-up container
# shuts gunicorn down gracefully instead of relying on the kernel's
# unconditional PID-namespace SIGKILL on PID 1 exit.
stop_web_report(){
    local pidfile
    pidfile="$(web_report_pidfile)"

    if [[ ! -s "${pidfile}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} stop_web_report: no pidfile at ${pidfile} — nothing to stop."
        return 0
    fi

    local pid
    pid="$(cat "${pidfile}" 2>/dev/null)"
    if ! _web_report_pid_is_live "${pid}"; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} stop_web_report: stale pidfile (pid ${pid:-?} not alive, or not our dashboard — see this container's own namespace), removing."
        rm -f "${pidfile}"
        return 0
    fi

    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} stop_web_report: sending SIGTERM to gunicorn (pid ${pid})"
    kill -TERM "${pid}" 2>/dev/null

    local waited=0
    while [[ "${waited}" -lt 5 ]]; do
        if ! kill -0 "${pid}" 2>/dev/null; then
            rm -f "${pidfile}"
            echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} stop_web_report: stopped."
            return 0
        fi
        sleep 1
        waited=$((waited + 1))
    done

    # Didn't exit within 5s — force it.
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} stop_web_report: SIGTERM ignored after 5s, escalating to SIGKILL."
    if kill -KILL "${pid}" 2>/dev/null; then
        rm -f "${pidfile}"
        return 0
    fi
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} stop_web_report: SIGKILL failed for pid ${pid}."
    return 1
}
