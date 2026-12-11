#!/bin/sh
# Smart-Net Bootstrap orchestrator for OpenWrt 25.12+
# Runs the ten Smart-Net modules in a fixed order.
# Storage layout is exclusively managed by Installer99.
# AmirNote is intentionally maintained and installed separately.

set -u

PATH="/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)"
MODULE_DIR="$ROOT_DIR/scripts/modules"
LOG_FILE="/var/log/smartnet-bootstrap.log"
LOCK_DIR="/var/lock/smartnet-bootstrap.lock"
REPORT_FILE="/root/smartnet-bootstrap-report.txt"

# Exactly ten Smart-Net modules. AmirNote (10-amirnote.sh) is not part
# of this project bootstrap and is deliberately never invoked here.
MODULES="
00-system.sh
01-memory.sh
02-kernel.sh
03-security.sh
04-network.sh
05-autoupgrade.sh
06-proxy-stack.sh
07-docker.sh
08-webhosting.sh
09-node-runtime.sh
10-net-drive.sh
"

log() {
    line="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo time-unknown) [Bootstrap] $*"
    printf '%s\n' "$line"
    printf '%s\n' "$line" >> "$LOG_FILE" 2>/dev/null || true
}

die() {
    log "ERROR: $*"
    exit 1
}

[ "$(id -u)" -eq 0 ] || die "Run as root."
[ -r /etc/openwrt_release ] || die "This does not appear to be OpenWrt."
[ -d "$MODULE_DIR" ] || die "Missing module directory: $MODULE_DIR"
command -v apk >/dev/null 2>&1 || die "OpenWrt apk package manager was not found."

mkdir -p /var/lock /var/log || die "Could not create bootstrap runtime directories."
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    die "Another Bootstrap process is running."
fi
trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT HUP INT TERM

: > "$LOG_FILE" 2>/dev/null || true
: > "$REPORT_FILE" || die "Could not create report file."
printf 'Smart-Net Bootstrap report\nGenerated: %s\n\n' "$(date 2>/dev/null || true)" >> "$REPORT_FILE"

. /etc/openwrt_release
ARCH="$(uname -m 2>/dev/null || echo unknown)"
BOARD="$(cat /tmp/sysinfo/board_name 2>/dev/null || echo unknown)"
MODEL="$(cat /tmp/sysinfo/model 2>/dev/null || echo unknown)"
MEM_KB="$(awk '/MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)"

log "Starting on ${DISTRIB_DESCRIPTION:-OpenWrt}; board=$BOARD; model=$MODEL; arch=$ARCH; RAM=${MEM_KB}KiB"
{
    echo "Release: ${DISTRIB_DESCRIPTION:-unknown}"
    echo "Target: ${DISTRIB_TARGET:-unknown}"
    echo "Board: $BOARD"
    echo "Model: $MODEL"
    echo "Architecture: $ARCH"
    echo "RAM KiB: $MEM_KB"
    echo "Kernel: $(uname -r)"
    echo "Modules planned: 10"
    echo "AmirNote: excluded (separate project; manual installation)"
} >> "$REPORT_FILE"

export SMARTNET_ROOT_DIR="$ROOT_DIR"
export SMARTNET_MODULE_DIR="$MODULE_DIR"
export SMARTNET_REPORT_FILE="$REPORT_FILE"
export SMARTNET_LOG_FILE="$LOG_FILE"

TOTAL=0
SUCCESS=0
FAILED=0
SKIPPED=0
FAILED_MODULES=""
SKIPPED_MODULES=""

for module in $MODULES; do
    TOTAL=$((TOTAL + 1))
    path="$MODULE_DIR/$module"

    if [ ! -f "$path" ]; then
        SKIPPED=$((SKIPPED + 1))
        SKIPPED_MODULES="$SKIPPED_MODULES $module"
        printf '%s: SKIPPED (module file missing)\n' "$module" >> "$REPORT_FILE"
        log "SKIP missing module: $module"
        continue
    fi

    log "Running module: $module"
    if sh "$path"; then
        SUCCESS=$((SUCCESS + 1))
        printf '%s: SUCCESS\n' "$module" >> "$REPORT_FILE"
        log "OK: $module"
    else
        rc=$?
        FAILED=$((FAILED + 1))
        FAILED_MODULES="$FAILED_MODULES $module"
        printf '%s: FAILED (exit %s)\n' "$module" "$rc" >> "$REPORT_FILE"
        log "ERROR: $module failed (exit $rc); continuing with remaining modules."
    fi
done

{
    echo
    echo "========== Bootstrap Summary =========="
    echo "Planned modules: $TOTAL"
    echo "Successful: $SUCCESS"
    echo "Failed: $FAILED"
    echo "Skipped: $SKIPPED"
    echo "Failed modules:${FAILED_MODULES:- none}"
    echo "Skipped modules:${SKIPPED_MODULES:- none}"
    echo "AmirNote: NOT RUN (separate project)"
    echo "======================================="
} >> "$REPORT_FILE"

log "Bootstrap summary: planned=$TOTAL successful=$SUCCESS failed=$FAILED skipped=$SKIPPED"
log "Detailed report: $REPORT_FILE"
cat "$REPORT_FILE"

# Return a failing exit status when any module failed or was missing.
if [ "$FAILED" -gt 0 ] || [ "$SKIPPED" -gt 0 ]; then
    exit 1
fi

exit 0
