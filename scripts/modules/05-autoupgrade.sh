#!/bin/sh
# Smart-Net: autoupdate essential packages.

set -eu

PATH="/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

REPORT="${SMARTNET_REPORT_FILE:-/root/smartnet-autoupdate.txt}"
