#!/bin/sh
# Smart-Net: WireGuard client compatibility and installation.
# Prepares WireGuard for use as a tunnel interface and Proxy Engine outbound.
# No keys, tunnels, firewall rules, routes, or network configuration are created.

set -eu

PATH="/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

REPORT="${SMARTNET_REPORT_FILE:-/root/smartnet-bootstrap-report.txt}"

log() {
    printf '[05-wireguard] %s\\n' "$*"
}

report() {
    printf '%s\\n' "$*" >> "$REPORT"
}

check_package() {
    pkg="$1"

    if apk info -e "$pkg" >/dev/null 2>&1; then
        report "05-wireguard: installed: $pkg"
        return 0
    fi

    if ! apk search -x "$pkg" 2>/dev/null | grep -q .; then
        report "05-wireguard: unavailable in configured feeds: $pkg"
        log "Package unavailable in configured feeds: $pkg"
        return 1
    fi

    if apk add "$pkg" >/dev/null 2>&1 && apk info -e "$pkg" >/dev/null 2>&1; then
        report "05-wireguard: installation successful: $pkg"
        return 0
    fi

    report "05-wireguard: installation failed: $pkg"
    log "Package installation failed: $pkg"
    return 1
}

# Required runtime and LuCI integration packages.
TOOLS_OK=0
KMOD_OK=0
LUCI_OK=0

check_package wireguard-tools && TOOLS_OK=1 || true
check_package kmod-wireguard && KMOD_OK=1 || true
check_package luci-proto-wireguard && LUCI_OK=1 || true

# Optional utilities. Their absence must not fail the WireGuard module.
IP_FULL_OK=0
QRENCODE_OK=0

check_package ip-full && IP_FULL_OK=1 || true
check_package qrencode && QRENCODE_OK=1 || true

if [ "$TOOLS_OK" -eq 1 ] && command -v wg >/dev/null 2>&1; then
    log "WireGuard userspace tools available: $(wg --version)"
else
    log "WireGuard userspace tools unavailable"
fi

if [ "$KMOD_OK" -eq 1 ]; then
    if [ ! -d /sys/module/wireguard ] && command -v modprobe >/dev/null 2>&1; then
        modprobe wireguard 2>/dev/null || true
    fi

    if [ -d /sys/module/wireguard ]; then
        report "05-wireguard: kernel module loaded"
        log "WireGuard kernel module loaded"
    else
        report "05-wireguard: kernel module not loaded"
        log "WireGuard kernel module not loaded (may load on interface activation)"
    fi
fi

if [ "$LUCI_OK" -eq 1 ]; then
    log "LuCI WireGuard protocol support available"
else
    log "LuCI WireGuard protocol support unavailable"
fi

# Summarize readiness without creating or activating a tunnel.
if [ "$TOOLS_OK" -eq 1 ] && [ "$KMOD_OK" -eq 1 ] && [ "$LUCI_OK" -eq 1 ]; then
    report "05-wireguard: client prerequisites ready"
    log "WireGuard client prerequisites ready"
else
    report "05-wireguard: client prerequisites incomplete"
    log "WireGuard client prerequisites incomplete; review package report"
fi

log "Optional utilities: ip-full=$IP_FULL_OK qrencode=$QRENCODE_OK"
log "No tunnel, key, route, firewall, or proxy configuration was changed."
