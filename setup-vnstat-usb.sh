#!/bin/sh
# Set up vnstat on OpenWrt with its database on a USB drive, so stats
# survive reboots (the default /var/lib/vnstat is tmpfs).
#
# Runs ON the router. From your machine:
#   ssh -i ~/.ssh/id_openwrt root@192.168.1.1 'sh -s' < setup-vnstat-usb.sh
#
# Overrides (env vars, prefix them inside the ssh command):
#   USB_UUID  filesystem UUID of the USB partition (default: auto-detect the only /dev/sd* partition)
#   MOUNT     mount point                         (default: /mnt/usb)
#   IFACES    interfaces to monitor               (default: "eth1 br-lan")
#   WAIT      seconds to wait for the USB at boot (default: 60)
#
# Safe to re-run. Never formats anything and never reboots.

set -eu

MOUNT=${MOUNT:-/mnt/usb}
IFACES=${IFACES:-"eth1 br-lan"}
WAIT=${WAIT:-60}
DBDIR="$MOUNT/vnstat"

die() { echo "ERROR: $*" >&2; exit 1; }
log() { echo ">> $*"; }

[ -f /etc/openwrt_release ] || die "not an OpenWrt system"

# 1. Packages
PKGS="block-mount vnstat2 luci-app-vnstat2"
if command -v apk >/dev/null; then
	log "installing $PKGS (apk)"
	apk update >/dev/null
	apk add $PKGS
else
	log "installing $PKGS (opkg)"
	opkg update >/dev/null
	opkg install $PKGS
fi

# 2. Find the USB partition (ext4/f2fs/etc. must already exist; we don't format)
if [ -z "${USB_UUID:-}" ]; then
	USB_UUID=$(block info | grep '^/dev/sd' | sed -n 's/.*UUID="\([^"]*\)".*/\1/p')
	[ -n "$USB_UUID" ] || die "no USB partition with a filesystem found (plug it in / format it yourself)"
	[ "$(echo "$USB_UUID" | wc -l)" -eq 1 ] || die "several USB partitions found, set USB_UUID to one of: $(echo $USB_UUID)"
fi
log "USB partition UUID: $USB_UUID"

# 3. fstab: mount by UUID at $MOUNT, fsck before mounting
[ -f /etc/config/fstab ] || block detect > /etc/config/fstab
SEC=$(uci show fstab | sed -n "s/^fstab\.\([^.]*\)\.uuid='$USB_UUID'$/\1/p" | head -n1)
[ -n "$SEC" ] || SEC=$(uci add fstab mount)
uci set fstab."$SEC".uuid="$USB_UUID"
uci set fstab."$SEC".target="$MOUNT"
uci set fstab."$SEC".enabled=1
uci set fstab.@global[0].check_fs=1
uci commit fstab
block mount
grep -q " $MOUNT " /proc/mounts || die "USB did not mount at $MOUNT"
log "mounted at $MOUNT"

# 4. vnstat: database on USB, interfaces to monitor
/etc/init.d/vnstat stop 2>/dev/null || true
mkdir -p "$DBDIR"
sed -i "s|^;\{0,1\}DatabaseDir .*|DatabaseDir \"$DBDIR\"|" /etc/vnstat.conf
grep -q "^DatabaseDir \"$DBDIR\"" /etc/vnstat.conf || die "could not set DatabaseDir in /etc/vnstat.conf"
uci -q delete vnstat.@vnstat[0].interface || true
for i in $IFACES; do uci add_list vnstat.@vnstat[0].interface="$i"; done
uci commit vnstat
[ -f "$DBDIR/vnstat.db" ] && log "keeping existing database $DBDIR/vnstat.db"

# 5. Boot: start vnstat from rc.local only once the USB is mounted,
#    so it never silently records to RAM.
/etc/init.d/vnstat disable
# drop any previous copy of our block (marked, or the original unmarked one)
sed -i '/^# BEGIN vnstat-usb/,/^# END vnstat-usb/d; /^# vnstat: DB lives/,/^) &$/d' /etc/rc.local
BLOCK=$(cat <<EOF
# BEGIN vnstat-usb (managed by setup-vnstat-usb.sh)
(
	i=0
	while ! grep -q " $MOUNT " /proc/mounts; do
		[ \$i -ge $WAIT ] && { logger -t vnstat-usb "USB not mounted at $MOUNT after ${WAIT}s, vnstat NOT started"; exit 0; }
		[ \$i -eq 15 ] && block mount
		sleep 1; i=\$((i+1))
	done
	mkdir -p $DBDIR
	/etc/init.d/vnstat start && logger -t vnstat-usb "vnstat started, DB on $DBDIR"
) &
# END vnstat-usb
EOF
)
# insert before the final "exit 0"
awk -v block="$BLOCK" '/^exit 0$/ && !done { print block; done=1 } { print } END { if (!done) print block }' \
	/etc/rc.local > /tmp/rc.local.new && cat /tmp/rc.local.new > /etc/rc.local && rm /tmp/rc.local.new

# 6. Start now
/etc/init.d/vnstat start
sleep 2
pgrep vnstatd >/dev/null || die "vnstatd is not running"
log "done: vnstatd running, DB in $DBDIR, monitoring: $IFACES"
log "check later with: vnstat  |  logread | grep vnstat-usb"
