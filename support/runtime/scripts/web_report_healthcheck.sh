#!/bin/sh
#############################################################
#                                                           #
# Docker HEALTHCHECK probe for the web-report dashboard.   #
#                                                           #
# This container serves two very different roles depending #
# on how it was launched (see functions/web_report.sh):    #
#   * plain recon (no -ru|--report-up)        — gunicorn   #
#     never starts, there is no dashboard to probe.          #
#   * -ru|--report-up                          — gunicorn  #
#     is up and support/web-report/run/web-report.pid       #
#     (conf.d/operation.conf: web_report_dir +               #
#     web_report_pidfile_name) exists.                        #
#                                                           #
# A HEALTHCHECK that always curls /health would report       #
# "unhealthy" for every plain-recon container, where that's    #
# expected and not a failure of anything. So: no pidfile ==    #
# dashboard was never requested == nothing to check == success  #
# (sh's own exit status, 0). Pidfile present == the operator      #
# asked for the dashboard, so its /health MUST answer or this      #
# container is genuinely unhealthy.                                 #
#                                                           #
# IMPORTANT: support/web-report/run/ (where the pidfile lives) is  #
# bind-mounted from the SAME host path into every collector         #
# container collector-docker starts — plain -d/-dl recon containers  #
# included, not just -ru ones (see docker_common_args in             #
# collector-docker: WEB_REPORT_RUN_DIR is mounted unconditionally).    #
# So a -dl container running alongside a real -ru dashboard on the     #
# same host sees that OTHER container's live pidfile through the        #
# shared mount — confirmed live: every concurrent collector-dl-*          #
# container went "unhealthy" the first time this script only checked      #
# "does the pidfile exist", because it then tried to curl ITS OWN           #
# port 8000, where nothing is listening (that container never started       #
# gunicorn at all). A PID number only means something within the             #
# namespace that assigned it — kill -0 + /proc/<pid>/cmdline below            #
# resolve it in THIS container's own PID namespace, mirroring               #
# _web_report_pid_is_live() in functions/web_report.sh exactly, so a        #
# pidfile that isn't OUR dashboard (wrong namespace, or a stale/foreign    #
# PID that happens to be reused by something else in ours) is treated     #
# the same as no pidfile at all: nothing to probe, success.               #
#                                                           #
# Paths/port mirror the fixed in-container layout from the  #
# Dockerfile's VOLUME line and conf.d/operation.conf's       #
# defaults (web_report_dir=support/web-report,                #
# web_report_pidfile_name=web-report.pid,                       #
# web_report_container_port=8000) — not re-derived from        #
# conf.d/ here since this runs as its own short-lived process,  #
# outside collector's normal bash bootstrap (conf.d loading,      #
# exported vars from run_web_report, etc.), and WEB_REPORT_PORT    #
# below only helps if it was baked in via Dockerfile ENV or        #
# `docker run -e` — a dynamic `export` from inside a running        #
# collector/gunicorn process never reaches a HEALTHCHECK's own       #
# process environment.                                                #
#                                                           #
#############################################################

PIDFILE="${WEB_REPORT_PIDFILE:-/opt/collector/support/web-report/run/web-report.pid}"
PORT="${WEB_REPORT_CONTAINER_PORT:-8000}"

if [ ! -s "${PIDFILE}" ]; then
    # Dashboard was never requested in this container — nothing to probe.
    exit 0
fi

PID="$(cat "${PIDFILE}" 2>/dev/null)"
if [ -z "${PID}" ] || ! kill -0 "${PID}" 2>/dev/null; then
    # Stale pidfile, or (far more likely given the shared mount — see
    # above) a PID that simply doesn't exist in THIS container's own
    # namespace at all.
    exit 0
fi

CMDLINE="$(tr '\0' ' ' < "/proc/${PID}/cmdline" 2>/dev/null)"
case "${CMDLINE}" in
    *gunicorn*|*app.py*) ;; # confirmed: it's really OUR dashboard
    *)
        # Alive in our namespace, but not gunicorn/app.py — a foreign
        # pidfile (someone else's dashboard, seen through the shared
        # mount) that happens to collide with an unrelated PID in here.
        exit 0
        ;;
esac

curl -fsS --max-time 3 "http://localhost:${PORT}/health" >/dev/null 2>&1
