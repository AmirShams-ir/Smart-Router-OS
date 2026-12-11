#!/bin/sh
# Smart-Net Module 10: Samba4 Network Drive for OpenWrt 25.12+ (APK).
# Installs Samba4 and LuCI, creates one authenticated share on persistent
# /home/smartnet storage, and enables the Samba service.
# Does not alter firewall rules, WAN/LAN, Wi-Fi, or guest access.

set -eu

PATH="/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

REPORT="${SMARTNET_REPORT_FILE:-/root/smartnet-bootstrap-report.txt}"
LOG="${SMARTNET_LOG_FILE:-/var/log/smartnet-bootstrap.log}"
SHARE_ROOT="${SMARTNET_NETDRIVE_ROOT:-/home/smartnet/netdrive}"
SHARE_NAME="${SMARTNET_NETDRIVE_NAME:-NetDrive}"
WORKGROUP="${SMARTNET_SAMBA_WORKGROUP:-WORKGROUP}"
DESCRIPTION="${SMARTNET_SAMBA_DESCRIPTION:-Smart-Net Network Drive}"
SAMBA_USER="${SMARTNET_SAMBA_USER:-}"

log() {
    printf '%s\n' "[10-net-drive] $*"
    printf '%s\n' "[10-net-drive] $*" >> "$LOG" 2>/dev/null || true
}
report() { printf '%s\n' "$*" >> "$REPORT" 2>/dev/null || true; }
fail() {
    log "ERROR: $*"
    report "10-net-drive: FAILED - $*"
    exit 1
}
have() { command -v "$1" >/dev/null 2>&1; }
package_installed() { apk info -e "$1" >/dev/null 2>&1; }

[ "$(id -u)" -eq 0 ] || fail "must run as root"
[ -r /etc/openwrt_release ] || fail "not an OpenWrt system"
have apk || fail "APK package manager is unavailable"
have uci || fail "UCI is unavailable"
# Net Drive data must stay on Installer99's persistent ext4 mount.
MOUNT_FS="$(awk '$2=="/home/smartnet" {print $3; exit}' /proc/mounts)"
[ "$MOUNT_FS" = ext4 ] || fail "/home/smartnet must be mounted as ext4; refusing to write share data to rootfs"
[ "$(df -P /home/smartnet | awk 'NR==2 {print $NF}')" = /home/smartnet ] || fail "/home/smartnet is not a distinct persistent mount"

# Prompt securely when credentials were not passed by the caller.
if [ -z "$SAMBA_USER" ]; then
    printf 'Samba username: '
    IFS= read -r SAMBA_USER
fi
case "$SAMBA_USER" in
    ''|*[!A-Za-z0-9._-]*) fail "username must contain only letters, digits, dot, underscore or hyphen" ;;
esac
if [ "${#SAMBA_USER}" -gt 32 ]; then fail "username must be 32 characters or fewer"; fi

if [ -t 0 ]; then
    printf 'Samba password: '
    stty -echo
    IFS= read -r SAMBA_PASSWORD || { stty echo; printf '\n'; fail "could not read password"; }
    stty echo
    printf '\nConfirm password: '
    stty -echo
    IFS= read -r SAMBA_PASSWORD_CONFIRM || { stty echo; printf '\n'; fail "could not read password confirmation"; }
    stty echo
    printf '\n'
else
    fail "interactive terminal required for password setup; do not pass passwords on command line"
fi
[ -n "$SAMBA_PASSWORD" ] || fail "password cannot be empty"
[ "$SAMBA_PASSWORD" = "$SAMBA_PASSWORD_CONFIRM" ] || fail "passwords do not match"

# Install Samba server and LuCI page from configured signed repositories.
log "Refreshing APK indexes"
apk update || fail "APK index refresh failed"
for pkg in samba4-server luci-app-samba4; do
    if ! package_installed "$pkg"; then
        apk add "$pkg" || fail "could not install $pkg from configured repositories"
    fi
    package_installed "$pkg" || fail "$pkg is not installed after APK operation"
done

have smbpasswd || fail "smbpasswd command is missing after installing samba4-server"
have testparm || fail "testparm command is missing after installing samba4-server"

# Create and secure the shared directory; no guest/anonymous access is enabled.
mkdir -p "$SHARE_ROOT" || fail "could not create share directory"
chmod 2770 "$SHARE_ROOT" || fail "could not secure share directory permissions"

# Ensure a matching Unix account exists. Use a locked password: Samba handles
# authentication separately, so the account cannot be used for SSH login.
if ! id "$SAMBA_USER" >/dev/null 2>&1; then
    if have adduser; then
        adduser -D -H -s /bin/false "$SAMBA_USER" || fail "could not create local Samba user"
    else
        fail "adduser utility is unavailable"
    fi
fi
if have passwd; then
    passwd -l "$SAMBA_USER" >/dev/null 2>&1 || true
fi

# Samba's UCI configuration is consumed by /etc/init.d/samba4.
# Reset only the managed share section; preserve unrelated Samba shares/options.
SHARE_SECTION=""
for section in $(uci -q show samba 2>/dev/null | sed -n 's/^samba\.\([^.=]*\)=sambashare$/\1/p'); do
    section_name="$(uci -q get "samba.$section.name" 2>/dev/null || true)"
    if [ "$section_name" = "$SHARE_NAME" ]; then SHARE_SECTION="$section"; break; fi
done
if [ -z "$SHARE_SECTION" ]; then
    uci add samba sambashare >/dev/null || fail "could not add NetDrive share section"
    SHARE_SECTION="@sambashare[-1]"
fi

GLOBAL_SECTION="$(uci -q show samba 2>/dev/null | sed -n 's/^samba\.\([^.=]*\)=samba$/\1/p' | head -n 1)"
if [ -z "$GLOBAL_SECTION" ]; then
    GLOBAL_SECTION="$(uci add samba samba 2>/dev/null)" || fail "could not create Samba global section"
fi
uci set "samba.$GLOBAL_SECTION.workgroup=$WORKGROUP" || fail "could not set Samba workgroup"
uci set "samba.$GLOBAL_SECTION.description=$DESCRIPTION" || fail "could not set Samba description"
uci set "samba.$GLOBAL_SECTION.interface=lan" || fail "could not bind Samba to LAN interface"
uci set "samba.$GLOBAL_SECTION.homes=0" || fail "could not disable automatic home shares"
uci set "samba.$GLOBAL_SECTION.disable_netbios=1" || true

uci set "samba.$SHARE_SECTION.name=$SHARE_NAME" || fail "could not set share name"
uci set "samba.$SHARE_SECTION.path=$SHARE_ROOT" || fail "could not set share path"
uci set "samba.$SHARE_SECTION.read_only='no'" || fail "could not enable share writes"
uci set "samba.$SHARE_SECTION.guest_ok='no'" || fail "could not disable guest access"
uci set "samba.$SHARE_SECTION.create_mask='0660'" || fail "could not set file creation mask"
uci set "samba.$SHARE_SECTION.dir_mask='2770'" || fail "could not set directory creation mask"
uci set "samba.$SHARE_SECTION.users='$SAMBA_USER'" || fail "could not restrict share to selected user"
uci set "samba.$SHARE_SECTION.force_user='$SAMBA_USER'" || fail "could not set share file owner"
uci commit samba || fail "could not commit Samba configuration"

# Create or update the Samba password interactively without echoing it.
printf '%s\n%s\n' "$SAMBA_PASSWORD" "$SAMBA_PASSWORD" | smbpasswd -s -a "$SAMBA_USER" >/dev/null || fail "Samba password registration failed"
smbpasswd -e "$SAMBA_USER" >/dev/null 2>&1 || fail "could not enable Samba account"
unset SAMBA_PASSWORD SAMBA_PASSWORD_CONFIRM

# Validate generated configuration before enabling/restarting service.
testparm -s >/dev/null 2>&1 || fail "Samba configuration validation failed (testparm)"

INIT=""
for candidate in /etc/init.d/samba4 /etc/init.d/samba; do
    if [ -x "$candidate" ]; then INIT="$candidate"; break; fi
done
[ -n "$INIT" ] || fail "Samba init script not found"
"$INIT" enable || fail "could not enable Samba at boot"
if "$INIT" running >/dev/null 2>&1; then
    "$INIT" restart || fail "Samba restart failed"
else
    "$INIT" start || fail "Samba start failed"
fi

report "10-net-drive: Samba4 server and LuCI app installed"
report "10-net-drive: authenticated share '$SHARE_NAME' at $SHARE_ROOT; user=$SAMBA_USER; guest access disabled"
report "10-net-drive: Samba bound to LAN; firewall rules were not modified"
log "Net Drive is enabled. From Windows use \\\\<router-LAN-IP>\\$SHARE_NAME and sign in as $SAMBA_USER."
