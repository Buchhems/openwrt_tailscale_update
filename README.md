# tailscale-update.sh for OpenWrt

A small shell script that updates Tailscale on OpenWrt to the latest (or a specific) version of the **official upstream release** when the package in the OpenWrt feed lags behind.

The script replaces the `tailscale` and `tailscaled` binaries in `/usr/sbin/`. It is **not** a package and is not managed by the package manager (`opkg`/`apk`).

---

## ⚠️ Warnings – please read first

**Use at your own risk.** The script modifies system files on your router. In the worst case, a failure can leave you able to reach the router only locally (cable/failsafe mode). If you manage the router exclusively over Tailscale, keep a second way in (LAN, Wi-Fi, console).

### Storage

- The official binaries are **large**: `tailscaled` is currently about **28–30 MB**, and `tailscale` is about the same size if it is not a symlink. Together roughly 60 MB.
- The script needs space in the overlay (`/overlay`) for the new binaries **plus** a backup of the old version. It checks this beforehand and aborts without changing anything.
- The download also needs space in `/tmp` (which lives in **RAM**): the tarball (~40 MB) plus the extracted files. At least **150 MB should be free** there.
- **Devices with little flash** (typically 8–16 MB, many older routers) **cannot** use this. The script detects the shortage, but an update is still not possible in that case. Alternatives:
  - [extroot](https://openwrt.org/docs/guide-user/additional-software/extroot_configuration) (overlay on a USB stick/SD card)
  - Keep the binaries on external storage and symlink them
  - UPX-compressed community builds (not covered by this script)
- Devices with little RAM (< 128 MB) may run into problems when extracting to `/tmp` and when running Tailscale.

### Other risks

- **Package manager conflict:** A later `opkg upgrade tailscale` or `apk upgrade tailscale` overwrites the manually installed binaries again.
- **Sysupgrade:** The script adds the binaries to `/etc/sysupgrade.conf` so they survive a sysupgrade. After upgrading to a new OpenWrt release, however, the binary and the package's init script/dependencies can drift apart. Check `tailscale version` afterwards.
- **Compatibility:** The init script and configuration come from the OpenWrt package. The script assumes `/etc/init.d/tailscale` exists. The official tarball is not built specifically for OpenWrt.
- **Trust:** The files are downloaded from `https://pkgs.tailscale.com/stable/`. The script only verifies integrity to the extent that the extracted binary reports the expected version, not via signature or checksum.
- **Not tested on all devices:** Developed with an `aarch64_cortex-a53` device in mind. Other architectures are implemented but untested.

---

## Requirements

- OpenWrt with the Tailscale package already installed (`/etc/init.d/tailscale` present)
- Root access via SSH
- `wget` and `tar` (included in standard OpenWrt) and HTTPS support (`ca-bundle`)
- Sufficient storage, see above

---

## Installation and usage

### Option 1: Download directly on the router (recommended)

Log in to the router via SSH and download the script with a single command:

```sh
wget -O /root/tailscale-update.sh https://raw.githubusercontent.com/buchhems/openwrt_tailscale_update/main/tailscale-update.sh
```

Then run it:

```sh
sh /root/tailscale-update.sh
```

Or download and run in one go:

```sh
wget -O /root/tailscale-update.sh https://raw.githubusercontent.com/buchhems/openwrt_tailscale_update/main/tailscale-update.sh && sh /root/tailscale-update.sh
```

> **Note:** Downloading over HTTPS requires `ca-bundle` on the router. If `wget` reports an SSL/certificate error, install it first with `opkg update && opkg install ca-bundle` (or `apk add ca-bundle` on OpenWrt 25.x and newer).
>
> It is good practice to look at a script before running it as root, e.g. with `less /root/tailscale-update.sh`.

#### Without saving the file (pipe to `sh`)

If you don't want to keep the script on the router, you can also pipe it directly into the shell. Options are passed after `-s --`:

```sh
wget -qO- https://raw.githubusercontent.com/buchhems/openwrt_tailscale_update/main/tailscale-update.sh | sh
wget -qO- https://raw.githubusercontent.com/buchhems/openwrt_tailscale_update/main/tailscale-update.sh | sh -s -- --force
```

The first variant (saving the file) is preferred, because you can check the script beforehand and reuse it for later updates.

### Option 2: Copy from your computer

Alternatively, copy the script from your computer to the router and run it:

```sh
scp -O tailscale-update.sh root@<router-ip>:/root/
ssh root@<router-ip>
sh /root/tailscale-update.sh
```

### Options

```sh
sh tailscale-update.sh                 # update to the latest stable version
sh tailscale-update.sh 1.106.4         # update to a specific version
sh tailscale-update.sh --force         # reinstall even if the version is the same
sh tailscale-update.sh --arch arm64    # set the architecture manually
```

### Updating the script itself

To get the latest version of the script, simply run the download command from option 1 again. It overwrites the existing file.

---

## What the script does

1. Checks root privileges, `wget`, `tar`, and the init script
2. Detects the **CPU architecture** (see below)
3. Determines the target version and exits if it is already installed
4. Checks free space in `/tmp` and in the overlay
5. Downloads the tarball to `/tmp` and verifies that the new binary reports the expected version
6. Backs up the old binaries to `/root/tailscale-backup/`
7. Stops Tailscale and replaces `tailscaled` and `tailscale`
   (in the OpenWrt package, `tailscale` is a symlink to `tailscaled`; the script handles this correctly)
8. Starts Tailscale and waits up to 30 seconds for the connection
9. Automatically **rolls back** to the old version on failure
10. Adds the binaries to `/etc/sysupgrade.conf` and cleans up `/tmp`

Login state and configuration (`/var/lib/tailscale`, `/etc/config/tailscale`) are left untouched.

---

## Architecture detection

To always download the matching tarball, the script first uses the `DISTRIB_ARCH` value from `/etc/openwrt_release` and falls back to `uname -m` only if needed. This is more reliable because `uname -m` does not distinguish little and big endian MIPS.

| OpenWrt `DISTRIB_ARCH` | Tailscale tarball |
|---|---|
| `aarch64_*` | `arm64` |
| `arm_*` | `arm` |
| `x86_64` | `amd64` |
| `i386_*` | `386` |
| `mipsel_*` | `mipsle` |
| `mips_*` | `mips` |
| `mips64el_*` | `mips64le` |
| `mips64_*` | `mips64` |
| `riscv64*` | `riscv64` |

The detected architecture is printed at startup. If it is wrong, override it with `--arch`.

You can check it manually like this:

```sh
. /etc/openwrt_release; echo "$DISTRIB_ARCH"
uname -m
```

---

## Manual rollback

If something goes wrong and the automatic rollback does not work:

```sh
/etc/init.d/tailscale stop
rm -f /usr/sbin/tailscale /usr/sbin/tailscaled
cp /root/tailscale-backup/tailscaled.bak /usr/sbin/tailscaled
ln -s tailscaled /usr/sbin/tailscale     # only if it was originally a symlink
/etc/init.d/tailscale start
```

If `tailscale` was originally a regular file, copy `tailscale.bak` back instead.

---

## Troubleshooting

```sh
tailscale version
tailscale status
pidof tailscaled
logread | grep -i tailscale | tail -n 30
```

- **"Tailscale is starting. Please wait."** shortly after startup is normal.
- **`TPM: error opening`, `iptables not found`, `tailscale0: Link not found`** in the logs at startup are usually harmless.
- **Download fails:** `opkg install ca-bundle` (or `apk add ca-bundle`) and check DNS.
- **`scp` reports an error:** use `scp -O`.

---

## License

Tailscale is a trademark of Tailscale Inc. This project is not affiliated with Tailscale or OpenWrt.
