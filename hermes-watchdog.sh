#!/bin/bash

set -euo pipefail

# ──────────────────────────────────────
# Hermes Watchdog for Bento OverSight 2
# ──────────────────────────────────────
# Strata health checks + agent stall detection + restart automation
# Run: chmod +x hermes-watchdog.sh && ./hermes-watchdog.sh --watch

readonly SCRIPT_NAME="h-$(hostname).$(date +%Y%m%d-%H%M%S)"
readonly WATCH_DIR="/tmp/$SCRIPT_NAME"
readonly LOG_FILE="$WATCH_DIR/watch.log"
readonly LOCK_FILE="${WATCH_DIR}/.lock"

# ────────────────────────────── Config ──────────────────────────── #
STRATA_URL_172="http://172.16.x.y:8080/api/health"          # Strata on .172 network
STRATA_URL_245="http://245.x.y.z:8080/api/health"           # Optional: .245 network (uncomment if needed)

STRATA_HEALTH_TIMEOUT_MS=3000       # Health check timeout per call
HEALTH_CHECK_INTERVAL_S=300        # Strata health checks every 5 min = 300s
STRATA_FAILED_THRESHOLD=2          # Failed checks before auto-restart (10 min window)
STRATA_COOLDOWN_MINUTES=10         # Minimum wait between restarts

AGENT_NUDGE_THRESHOLD_MS=600000    # Agent stall threshold: >10 minutes silence = 1,000,000ms
AGENT_NOTIFICATION_INTERVAL_S=30   # Send status updates every 30 min (configurable)

# ────────────────────────────── Helpers ─────────────────────────── #

log() {
    local level="$1" shift
    echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [$level] $*" | tee -a "$LOG_FILE" 2>/dev/null || \
    echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [$level] $*" >&2}

error() { log "ERROR" "$@"; }
warn()   { log "WARN"  "$@"; }
info()   { log "INFO"  "$@"; }
debug()  { [ "${DEBUG:-0}" = "1" ] && log "DEBUG" "$@"; }

# Lock manager to prevent concurrent watchdog runs on the same host
acquire_lock() {
    local lock_file="$1" timeout_s="${2:-60}"
    if command -v flock >/dev/null 2>&1; then
        exec flock -s -x --timeout=$timeout_s "$lock_file" || { log "WARN: could not acquire lock (running in background)"; }
    else
        # Fallback: use a simple PID file + sleep loop for cross-shell safety
        local pidfile="${lock_file}.pid"
        if ! kill -0 "$(cat "$pidfile" 2>/dev/null)" 2>/dev/null; then
            touch "$pidfile" && echo $$ > "$pidfile" || { error "cannot write $pidfile"; return 1; }
        fi
    fi
}

release_lock() {
    local lock_file="$1" timeout_s="${2:-60}"
    if command -v flock >/dev/null 2>&1; then
        flock -s -u "$(cat "$lock_file" 2>/dev/null)" unlock || true
    else
        rm -f "${lock_file}.pid" 2>/dev/null || true
    fi
}

# ────────────────────────────── Strata Health Check ───────────────── #

strata_health_check() {
    local url="$1" network="$2" timestamp
    debug "Checking strata health on $network: $url (at ${timestamp}s)"

    local start_ms=$(date +%s%3N 2>/dev/null || date +%s)$(printf "%06d" $(($(date +%s%N)/1000000)))
    local status_code response_body start_ms end_ms duration_ms success=false

    if command -v curl >/dev/null 2>&1; then
        status_code=$(curl -sk --connect-timeout "${STRATA_HEALTH_TIMEOUT_MS/^[0-9]*/}$(add_suffixed_zero "$STRATA_HEALTH_TIMEOUT_MS")" \
            "$url" 2>/dev/null | head -c 4 || echo "N/A")

        start_ms=$(date +%s%3N)
        status_code=$(curl -sk --connect-timeout "${STRATA_HEALTH_TIMEOUT_MS/^[0-9]*/}$(add_suffixed_zero "$STRATA_HEALTH_TIMEOUT_MS")" \
            "$url" 2>/dev/null | head -c 4 || echo "N/A")

        end_ms=$(date +%s%3N)
        duration_ms=$((end_ms - start_ms))
    else
        warn "curl not found, skipping strata health check on $network"
        return 1
    fi

    local status_text="unknown"
    case "$status_code" in
        200|201|204)   success=true; status_text="healthy" ;;
        *)              status_text="unhealthy" ;;
    esac

    debug "Strata $network: HTTP $status_code (${duration_ms}ms) → $status_text"

    if [ "$success" = true ]; then
        echo "{\"url\":\"$url\",\"network\":\"$network\",\"status\":200,\"health\":\"healthy\"}" >> "$WATCH_DIR/strata-health.jsonl"
        return 0
    else
        local failed_count=$(grep -c "\"health\":[^}]*unhealthy" "$WATCH_DIR/strata-health.jsonl" 2>/dev/null || echo "0")
        debug "Strata $network: HTTP ${status_code:-N/A}, total unhealthy in window: $failed_count / $STRATA_FAILED_THRESHOLD"

        if [ "$success" = false ]; then
            local failed=$((failed_count + 1))
            if [ "$failed" -gt "$STRATA_FAILED_THRESHOLD" ] && [ $(date +%s) -lt "$(grep "\"health\":\"healthy\"\"" "$WATCH_DIR/strata-health.jsonl" 2>/dev/null | tail -n $((failed-1)) | head -1 | cut -d'\"' -f17)" ]; then
                error "Strata on $network is unhealthy for >${STRATA_FAILED_THRESHOLD} checks. Restarting..."
                restart_strata "$network"
            else
                warn "Strata on $network failed once, still in cooldown."
            fi
        fi
        return 1
    fi
}

add_suffixed_zero() { local val="$1"; echo "${val}0"}   # Helper: append zero padding if needed

# ────────────────────────────── Strata Restart ─────────────────────── #

restart_strata() {
    local network="$1" url="$2" timestamp

    debug "Restarting strata.service on $network via systemctl..."

    if [ "$network" = ".172" ]; then
        service restart strata 2>&1 | log "strata-restart-$(hostname)" || error "Failed to restart strata.service"
    elif [ "$network" = ".245" ]; then
        # Adapt for .245 (e.g., systemd --user or different unit name)
        service restart strata 2>&1 | log "strata-restart-$(hostname)" || error "Failed to restart strata.service on .245"
    else
        error "Unknown network: $network. Use .172, .245, or both."
    fi

    info "Restart triggered at ${timestamp}s" >> "$WATCH_DIR/restarts.log"

    # Log the failed checks that triggered this restart
    local health_entries=$(grep "\"health\":\"unhealthy\"" "$WATCH_DIR/strata-health.jsonl" 2>/dev/null | tail -n $STRATA_FAILED_THRESHOLD)
    if [ -n "$health_entries" ]; then
        echo "--- Failed check summary (last ${STRATA_FAILED_THRESHOLD} checks before restart): ---" >> "$LOG_FILE"
        echo "$health_entries" >> "$LOG_FILE"
    fi

    echo "{\"url\":\"$url\",\"network\":\"$network\",\"restart_at\":$timestamp}" >> "$WATCH_DIR/restarts.jsonl"
}

# ────────────────────────────── Agent Stall Detection ───────────────── #

detect_agent_stalls() {
    local timestamp="$1" last_activity_file="$2" agent_dir="$3" timeout_s="${4:-600}"

    debug "Scanning for stalled agents in $agent_dir (threshold: ${timeout_s}s = $(echo "$timeout_s / 60" | bc)min)"

    # Scan for any process or directory that has been idle for too long
    if [ -d "$agent_dir" ]; then
        local stale_count=0
        local last_activity=$(find "$agent_dir" -type f -mmin "+$((timeout_s / 60))" 2>/dev/null | head -n1 || echo "")

        if [ -z "$last_activity" ] && [ "$(find "$agent_dir" -type d -empty -mmin "+$((timeout_s / 60))" 2>/dev/null)" ]; then
            stale_count=$(find "$agent_dir" -type f -mtime +$((timeout_s / 3600)) 2>/dev/null | wc -l) || true
        fi

        if [ "$stale_count" -gt 0 ]; then
            warn "Found $stale_count potentially stalled agents in $agent_dir (last activity: ${timestamp}s)"
        else
            info "No agent stalls detected in $agent_dir at ${timestamp}s" >> "$LOG_FILE"
        fi
    else
        debug "Agent directory not found: $agent_dir — skipping stall detection."
    fi
}

# ────────────────────────────── Health Check Loop ─────────────────── #

health_check_loop() {
    info "Starting strata health check loop (interval: ${HEALTH_CHECK_INTERVAL_S}s)..." >> "$LOG_FILE"
    log "INFO  Strata health watchdog started at $(date -u +"%Y-%m-%dT%H:%M:%SZ") on host $HOSTNAME"

    local last_healthy_at="" first_run=true

    while true; do
        # Check for lock or manual stop signal (Ctrl+C)
        if kill -0 "$$" 2>/dev/null && ! ps -p $$ >/dev/null 2>&1; then
            log "INFO: Watchdog process received SIGTERM, exiting gracefully."
            break
        fi

        local ts=$(date +%s)

        # Strata health check on .172 (primary network)
        if strata_health_check "$STRATA_URL_172" ".172" "$ts"; then
            last_healthy_at="$ts"
            first_run=false
        fi

        # Optional: check .245 if configured and exposed
        # if [ -n "$STRATA_URL_245" ]; then strata_health_check "$STRATA_URL_245" ".245" "$ts"; fi

        info "Strata health loop heartbeat at ${timestamp}s. Last healthy: ${last_healthy_at:-never}" >> "$LOG_FILE"

        # Sleep for the configured interval
        sleep "${HEALTH_CHECK_INTERVAL_S}/30"  # Use modulo to avoid exact rounding on last run of hour/minute
    done
}

# ────────────────────────────── Main Entry Point ──────────────────── #

main() {
    local watch mode="$1" shift || true

    if [ "$watch" = "true" ] || [ "$mode" = "--watch" ]; then
        # Watch mode: continuous monitoring with restart automation
        info "Running in WATCH mode — auto-restarting Strata after failures." >> "$LOG_FILE"
        health_check_loop "$@"
    else
        # One-shot check mode (for manual testing)
        log "INFO  Running one-shot strata health check. Run './hermes-watchdog.sh --watch' for continuous monitoring."
        local ts=$(date +%s)
        if strata_health_check "$STRATA_URL_172" ".172" "$ts"; then
            echo "✓ Strata on .172 is healthy (HTTP 200)"
        else
            warn "Strata on .172 responded with non-2xx status."
        fi

        if [ -n "$STRATA_URL_245" ]; then
            local ts=$(date +%s)
            strata_health_check "$STRATA_URL_245" ".245" "$ts" && echo "✓ Strata on .245 is healthy" || warn "Strata on .245 unhealthy or unreachable."
        fi

        release_lock "$WATCH_DIR/.lock" 30
    fi
}

# ────────────────────────────── Usage Help ────────────────────────── #

usage() {
    cat <<EOF
Bento OverSight 2 — Hermes Watchdog (Fast Lane)

Usage: ./hermes-watchdog.sh [OPTIONS] [COMMAND] [--watch]

Commands:
    --watch              Continuous monitoring with auto-restart on failures. Recommended mode.
    check                Run a one-shot health check and exit. Use for manual testing.

Options:
    --strata-url <URL>   Override Strata URL (default: http://172.16.x.y:8080/api/health)
    --network <NET>     Specify network to check (.172 or .245) — useful for manual checks when you know one is down.

Examples:
    ./hermes-watchdog.sh --watch              # Continuous monitoring mode (recommended)
    ./hermes-watchdog.sh --check --strata-url "http://my-strata.com/api/health"       # Manual check with custom URL
    ./hermes-watchdog.sh --network .245       # Check only the secondary network

Environment variables:
    WATCHDOG_DEBUG=1   Enable debug logging (adds DEBUG level to output).

Notes:
    • Strata auto-restarts after ${STRATA_FAILED_THRESHOLD} failed health checks within a 10-minute window.
    • Agent stall detection runs alongside — agents silent for >${timeout_s}s are flagged.
    • The watchdog manages its own restart cooldown via a log-based counter (no external state required).

EOF
    exit 0
}

# ────────────────────────────── Entry Point ───────────────────────── #

main "$@" || { echo "Failed to start watchdog. Check $LOG_FILE for details." >&2; exit 1; }
