# Persistent vnstat on OpenWrt: keep traffic stats on a USB drive across reboots

OpenWrt keeps vnstat's database in `/var/lib/vnstat`, which is tmpfs, so every reboot wipes your traffic stats. `setup-vnstat-usb.sh` moves the database onto a USB drive and makes vnstat start only once that drive is mounted.

## Requirements

The script assumes these are already in place. It doesn't set any of them up.

- **SSH key login as root.** Your public key is in `/etc/dropbear/authorized_keys` (LuCI: System → Administration → SSH-Keys), and you can run `ssh root@<router-ip>` without a password prompt. If your key isn't the default one, add `-i ~/.ssh/<your-key>` to the commands below.
- **A USB drive with an existing partition and filesystem.** ext4 is recommended. The script never formats anything. If the drive is blank, create a filesystem yourself first, for example `mkfs.ext4 /dev/sda1` (this erases the partition).
- **Kernel support for USB storage and that filesystem.** You need `kmod-usb-storage` plus, for example, `kmod-fs-ext4`. Check that the drive shows up in `ls /dev/sd*`.
- **Internet access on the router**, so it can install packages with `apk` (OpenWrt 25.x) or `opkg` (older releases).
- **Only one USB partition plugged in**, unless you set `USB_UUID`.

## Run

The script runs on the router. From your machine:

```sh
ssh root@192.168.1.1 'sh -s' < setup-vnstat-usb.sh
```

Override defaults by setting env vars inside the ssh command:

```sh
ssh root@192.168.1.1 'IFACES="eth1" MOUNT=/mnt/usb sh -s' < setup-vnstat-usb.sh
```

| Var | Default | Meaning |
|---|---|---|
| `USB_UUID` | auto (the only `/dev/sd*` partition) | filesystem UUID of the USB partition |
| `MOUNT` | `/mnt/usb` | mount point |
| `IFACES` | `eth1 br-lan` | interfaces to monitor |
| `WAIT` | `60` | seconds to wait for the USB at boot before giving up |

The script can be run again safely. It never formats a drive and never reboots the router.

## What it changes

1. Installs `block-mount`, `vnstat2` and `luci-app-vnstat2`. The LuCI app also pulls in `vnstati2`.
2. `/etc/config/fstab` mounts the USB partition by UUID at `$MOUNT`, with `check_fs=1`.
3. `/etc/vnstat.conf` sets `DatabaseDir "$MOUNT/vnstat"`. An existing `vnstat.db` there is kept.
4. `/etc/config/vnstat` lists the interfaces to monitor.
5. Turns off vnstat's own autostart (`/etc/init.d/vnstat disable`) and adds a marked block to `/etc/rc.local`. At boot, that block waits for the USB mount, then starts vnstat. If the drive is missing, vnstat stays off and logs a `vnstat-usb` message, instead of quietly recording to RAM.

Sysupgrade backups keep all of these files.

## Check

```sh
vnstat                         # stats
logread | grep vnstat-usb      # boot-time start / missing-drive messages
```

Graphs are in LuCI under Status → vnStat Traffic Monitor.

## Undo

```sh
sed -i '/^# BEGIN vnstat-usb/,/^# END vnstat-usb/d' /etc/rc.local
/etc/init.d/vnstat enable        # or: apk del luci-app-vnstat2 vnstati2 vnstat2
uci set fstab.<section>.enabled=0 && uci commit fstab   # find <section> with: uci show fstab
```
