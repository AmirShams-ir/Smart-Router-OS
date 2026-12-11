#!/bin/sh
# Smart-Net AutoUpgrade for OpenWrt 25.12 (APK)
# Daily allowlist-based package updater. Never performs a full system upgrade.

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

report_error() { log "ERROR: $*"; }
is_installed() { apk info -e "$1" >/dev/null 2>&1; }

is_forbidden_package() {
    case "$1" in
        kernel*|kmod-*|*-kmod|*-firmware|firmware-*|\
        wpad*|hostapd*|netifd|procd|procd-*|\
        firewall4|firewall|dnsmasq*|odhcpd*|\
        base-files|busybox|libc|musl|apk-tools|\
        *-opkg|opkg)
            return 0 ;;
        *) return 1 ;;
    esac
}

install_scheduler() {
    [ "$(id -u)" -eq 0 ] || { echo "Run this installer as root." >&2; exit 1; }
    mkdir -p /usr/sbin /etc/smartnet /etc/crontabs /var/log /var/lock

    # This script must be invoked from a real file, not through `sh -c` or stdin.
    source_path="$(readlink -f "$0" 2>/dev/null || echo "$0")"
    if [ "$source_path" != "$SELF" ]; then
        [ -f "$source_path" ] || {
            report_error "Cannot locate installer file at '$source_path'. Download it to a file and run: sh /path/to/autoupgrade.sh install"
            exit 1
        }
        cp "$source_path" "$SELF"
        chmod 0755 "$SELF"
    fi

    if [ ! -f "$CONFIG" ]; then
        cat > "$CONFIG" <<'CONF'
# Smart-Net AutoUpgrade package allowlist.
# Space-separated package names. Only these explicitly listed packages
# can be selected for upgrade. APK may still update dependencies if required.
SMARTNET_AUTOUPGRADE_PACKAGES="ca-bundle curl"
CONF
        chmod 0600 "$CONFIG"
        log "Created default package allowlist: $CONFIG"
    fi

    touch "$CRON_FILE"
    chmod 0600 "$CRON_FILE"
    tmp_cron="${CRON_FILE}.smartnet.$$"
    grep -Fv "$SELF --run" "$CRON_FILE" > "$tmp_cron" || true
    printf '%s\n' "$CRON_LINE" >> "$tmp_cron"
    cat "$tmp_cron" > "$CRON_FILE"
    rm -f "$tmp_cron"
    chmod 0600 "$CRON_FILE"

    if [ -x /etc/init.d/cron ]; then
        /etc/init.d/cron enable >/dev/null 2>&1 || true
        /etc/init.d/cron restart >/dev/null 2>&1 || /etc/init.d/cron start >/dev/null 2>&1 || {
            report_error "Could not start the cron service."; exit 1;
        }
    elif command -v crond >/dev/null 2>&1; then
        pidof crond >/dev/null 2>&1 || crond
    else
        report_error "Neither /etc/init.d/cron nor crond is available."; exit 1
    fi

    log "Installed daily schedule: 00:00"
    log "Updater: $SELF --run"
    log "Package allowlist: $CONFIG"
}

run_upgrade() {
    [ "$(id -u)" -eq 0 ] || { echo "Run the updater as root." >&2; exit 1; }
    mkdir -p /var/log /var/lock /etc/smartnet

    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        log "Another AutoUpgrade run is active; exiting."
        exit 0
    fi
    trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT HUP INT TERM

    [ -f "$CONFIG" ] || { report_error "Configuration file is missing: $CONFIG"; exit 1; }
    # Config file is root-owned local admin configuration.
    # shellcheck disable=SC1090
    . "$CONFIG"
    packages="${SMARTNET_AUTOUPGRADE_PACKAGES:-}"
    [ -n "$packages" ] || { log "Package allowlist is empty; nothing to upgrade."; exit 0; }

    log "Starting allowlist-based package update."
    if ! apk update; then
        report_error "APK repository index update failed; no packages upgraded."; exit 1
    fi

    # Build an argv-safe list. Package names are validated before use.
    set --
    for pkg in $packages; do
        case "$pkg" in
            ''|*[!A-Za-z0-9+_.-]*)
                report_error "Invalid package name ignored: $pkg"
                continue ;;
        esac
        if is_forbidden_package "$pkg"; then
            report_error "Protected system package blocked: $pkg"
            continue
        fi
        if is_installed "$pkg"; then
            set -- "$@" "$pkg"
        else
            log "Allowlisted package is not installed; skipping: $pkg"
        fi
    done

    [ "$#" -gt 0 ] || { log "No installed, permitted packages found in the allowlist."; exit 0; }

    log "Checking/upgrading explicitly selected packages only: $*"
    # IMPORTANT: Do not use --available. That option can force reinstallations
    # of same-version packages and refresh package selection beyond this intent.
    if apk upgrade "$@"; then
        log "Allowlisted package upgrade command completed successfully."
    else
        report_error "Allowlisted package upgrade failed. Review APK output above."
        exit 1
    fi
    log "AutoUpgrade finished. No reboot or service restart was requested."
}

case "${1:-install}" in
    install|--install) install_scheduler ;;
    --run) run_upgrade ;;
    --help|-h)
        cat <<HELP
Usage:
  $0 install   Install daily 00:00 schedule and updater
  $0 --run     Run the configured package allowlist immediately
  $0 --help    Show this help

Configuration: $CONFIG
Log:           $LOG_FILE
HELP
        ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
esac
