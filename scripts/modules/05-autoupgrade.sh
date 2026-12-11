#!/bin/sh
# Smart-Net AutoUpgrade for OpenWrt 25.12 (APK)
# Installs a daily, allowlist-based package updater.
# No full-system upgrade, kernel/module upgrade, service restart, or reboot is performed.

set -eu

PATH="/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

SELF="/usr/sbin/smartnet-autoupgrade"
CONFIG="/etc/smartnet/autoupgrade.conf"
CRON_FILE="/etc/crontabs/root"
LOG_FILE="/var/log/smartnet-autoupgrade.log"
LOCK_DIR="/var/lock/smartnet-autoupgrade.lock"
CRON_LINE="0 0 * * * $SELF --run"

log() {
    timestamp="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date)"
    printf '[%s] %s\n' "$timestamp" "$*" | tee -a "$LOG_FILE"
}

report_error() {
    log "ERROR: $*"
}

is_installed() {
    apk info -e "$1" >/dev/null 2>&1
}

is_forbidden_package() {
    case "$1" in
        kernel*|kmod-*|*-kmod|*-firmware|firmware-*|\
        wpad*|hostapd*|netifd|procd|procd-*|\
        firewall4|firewall|dnsmasq*|odhcpd*|\
        base-files|busybox|libc|musl|\
        apk-tools)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

install_scheduler() {
    if [ "$(id -u)" -ne 0 ]; then
        echo "Run this installer as root." >&2
        exit 1
    fi

    mkdir -p /usr/sbin /etc/smartnet /etc/crontabs /var/log /var/lock

    # Install a persistent copy so cron does not depend on the bootstrap path.
    if [ "$(readlink -f "$0" 2>/dev/null || echo "$0")" != "$SELF" ]; then
        cp "$0" "$SELF"
        chmod 0755 "$SELF"
    fi

    if [ ! -f "$CONFIG" ]; then
        cat > "$CONFIG" <<'EOF'
# Smart-Net AutoUpgrade package allowlist.
# Add only packages that you explicitly want upgraded automatically.
# Separate package names with spaces.
#
# Kernel, kmod, firmware, Wi-Fi, base system, firewall and core network
# packages are deliberately blocked by the updater.
SMARTNET_AUTOUPGRADE_PACKAGES="ca-bundle curl"
EOF
        chmod 0600 "$CONFIG"
        log "Created default package allowlist: $CONFIG"
    fi

    touch "$CRON_FILE"
    chmod 0600 "$CRON_FILE"

    # Remove any previous Smart-Net AutoUpgrade schedule, then add one clean entry.
    tmp_cron="${CRON_FILE}.smartnet.$$"
    grep -Fv "$SELF --run" "$CRON_FILE" > "$tmp_cron" || true
    printf '%s\n' "$CRON_LINE" >> "$tmp_cron"
    cat "$tmp_cron" > "$CRON_FILE"
    rm -f "$tmp_cron"
    chmod 0600 "$CRON_FILE"

    if [ -x /etc/init.d/cron ]; then
        /etc/init.d/cron enable >/dev/null 2>&1 || true
        /etc/init.d/cron restart >/dev/null 2>&1 || /etc/init.d/cron start >/dev/null 2>&1 || {
            report_error "Could not start the cron service."
            exit 1
        }
    elif command -v crond >/dev/null 2>&1; then
        # BusyBox fallback for systems without the init script.
        if ! pidof crond >/dev/null 2>&1; then
            crond
        fi
    else
        report_error "Neither /etc/init.d/cron nor crond is available."
        exit 1
    fi

    log "Installed daily schedule: 00:00"
    log "Updater: $SELF --run"
    log "Package allowlist: $CONFIG"
}

run_upgrade() {
    if [ "$(id -u)" -ne 0 ]; then
        echo "Run the updater as root." >&2
        exit 1
    fi

    mkdir -p /var/log /var/lock /etc/smartnet

    # Atomic directory lock prevents overlapping scheduled/manual runs.
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        log "Another AutoUpgrade run is active; exiting."
        exit 0
    fi
    trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT HUP INT TERM

    if [ ! -f "$CONFIG" ]; then
        report_error "Configuration file is missing: $CONFIG"
        exit 1
    fi

    # Config is maintained locally by the administrator.
    # shellcheck disable=SC1090
    . "$CONFIG"

    packages="${SMARTNET_AUTOUPGRADE_PACKAGES:-}"
    if [ -z "$packages" ]; then
        log "Package allowlist is empty; nothing to upgrade."
        exit 0
    fi

    log "Starting allowlist-based package update."

    if ! apk update; then
        report_error "APK repository index update failed; no packages upgraded."
        exit 1
    fi

    selected=""
    for pkg in $packages; do
        case "$pkg" in
            *[!A-Za-z0-9+_.-]*|'')
                report_error "Invalid package name ignored: $pkg"
                continue
                ;;
        esac

        if is_forbidden_package "$pkg"; then
            report_error "Protected system package blocked from automatic upgrade: $pkg"
            continue
        fi

        if is_installed "$pkg"; then
            selected="$selected $pkg"
        else
            log "Allowlisted package is not installed; skipping: $pkg"
        fi
    done

    if [ -z "$selected" ]; then
        log "No installed, permitted packages found in the allowlist."
        exit 0
    fi

    # Intentional word splitting: selected contains validated package names only.
    # No apk upgrade without explicit package arguments is ever issued.
    # shellcheck disable=SC2086
    if apk upgrade --available $selected; then
        log "Selected package upgrade completed successfully."
    else
        report_error "One or more selected package upgrades failed."
        exit 1
    fi

    log "AutoUpgrade finished. No reboot or service restart was requested."
}

case "${1:-install}" in
    install|--install)
        install_scheduler
        ;;
    --run)
        run_upgrade
        ;;
    --help|-h)
        cat <<EOF
Usage:
  $0 install   Install daily 00:00 schedule and updater
  $0 --run     Run the configured package allowlist immediately
  $0 --help    Show this help

Configuration:
  $CONFIG

Log:
  $LOG_FILE
EOF
        ;;
    *)
        echo "Unknown argument: $1" >&2
        exit 2
        ;;
esac
