#!/bin/sh
# Tailscale update script for OpenWrt (replaces the binaries with the official upstream release)
#
# Usage:
#   sh tailscale-update.sh                # update to the latest stable version
#   sh tailscale-update.sh 1.106.4        # update to a specific version
#   sh tailscale-update.sh --force        # reinstall even if the version is the same
#   sh tailscale-update.sh --arch arm64   # set the architecture manually

set -eu

BIN_DIR="/usr/sbin"
BACKUP_DIR="/root/tailscale-backup"
WORK_DIR="/tmp/tailscale-update"
INIT="/etc/init.d/tailscale"

FORCE=0
REQ_VER=""
ARCH=""
while [ $# -gt 0 ]; do
    case "$1" in
        --force|-f) FORCE=1 ;;
        --arch)     shift; ARCH="${1:-}"; [ -n "$ARCH" ] || { echo "[!] --arch requires a value" >&2; exit 1; } ;;
        *)          REQ_VER="$1" ;;
    esac
    shift
done

log()  { echo "[*] $*"; }
warn() { echo "[!] $*" >&2; }
die()  { warn "$*"; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Please run as root."
command -v wget >/dev/null 2>&1 || die "wget is missing."
command -v tar  >/dev/null 2>&1 || die "tar is missing."
[ -x "$INIT" ] || die "$INIT not found. Is Tailscale installed?"

# Determine architecture (unless given via --arch)
# Primarily via OpenWrt's DISTRIB_ARCH (e.g. aarch64_cortex-a53, mipsel_24kc),
# because "uname -m" does not distinguish little and big endian MIPS.
DISTRIB_ARCH=""
if [ -r /etc/openwrt_release ]; then
    DISTRIB_ARCH=$(. /etc/openwrt_release 2>/dev/null; echo "${DISTRIB_ARCH:-}")
fi

if [ -z "$ARCH" ]; then
    case "$DISTRIB_ARCH" in
        aarch64*)   ARCH="arm64" ;;
        arm_*)      ARCH="arm" ;;
        x86_64*)    ARCH="amd64" ;;
        i386_*)     ARCH="386" ;;
        mips64el_*) ARCH="mips64le" ;;
        mips64_*)   ARCH="mips64" ;;
        mipsel_*)   ARCH="mipsle" ;;
        mips_*)     ARCH="mips" ;;
        riscv64*)   ARCH="riscv64" ;;
        *)
            case "$(uname -m)" in
                aarch64|arm64) ARCH="arm64" ;;
                armv5*|armv6*|armv7*|arm) ARCH="arm" ;;
                x86_64)        ARCH="amd64" ;;
                i386|i486|i586|i686) ARCH="386" ;;
                riscv64)       ARCH="riscv64" ;;
                *) die "Architecture not recognized (uname: $(uname -m), OpenWrt: ${DISTRIB_ARCH:-?}). Please use --arch." ;;
            esac
            ;;
    esac
fi
log "Detected architecture: $ARCH (OpenWrt: ${DISTRIB_ARCH:-unknown}, uname: $(uname -m))"

# Determine target version
if [ -n "$REQ_VER" ]; then
    VER="$REQ_VER"
else
    VER=$(wget -qO- "https://pkgs.tailscale.com/stable/?mode=json" \
        | grep -o '"TarballsVersion": *"[^"]*"' | cut -d'"' -f4 || true)
    [ -n "$VER" ] || die "Could not determine the latest version. Pass the version as an argument."
fi

CUR=$("$BIN_DIR/tailscale" version 2>/dev/null | head -n1 || true)
log "Installed: ${CUR:-unknown}"
log "Target:    $VER ($ARCH)"

if [ "$CUR" = "$VER" ] && [ "$FORCE" -eq 0 ]; then
    log "Already up to date. Nothing to do (use --force to reinstall anyway)."
    exit 0
fi

cleanup() { rm -rf "$WORK_DIR"; }
trap cleanup EXIT

# /tmp lives in RAM: tarball (~40 MB) + extracted binaries (~90 MB) must fit there
TMP_FREE_KB=$(df -k /tmp | awk 'NR==2 {print $4}')
if [ "$TMP_FREE_KB" -lt 153600 ]; then
    die "Not enough free space in /tmp ($((TMP_FREE_KB / 1024)) MB free, about 150 MB needed). Nothing was changed."
fi

# Download and verify
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

TARBALL="tailscale_${VER}_${ARCH}.tgz"
log "Downloading $TARBALL ..."
wget -q "https://pkgs.tailscale.com/stable/$TARBALL" || die "Download failed (correct version/architecture?)."

log "Extracting ..."
tar xzf "$TARBALL" || die "Extraction failed."
cd "tailscale_${VER}_${ARCH}"
[ -f tailscale ] && [ -f tailscaled ] || die "Binaries not found in the archive."
chmod +x tailscale tailscaled

NEW_VER=$(./tailscale version 2>/dev/null | head -n1 || true)
[ "$NEW_VER" = "$VER" ] || die "New binary reports '$NEW_VER' instead of '$VER', aborting."

# Check free space: backup + new files (.new) + reserve
NEW_KB=$(du -k tailscale tailscaled | awk '{s+=$1} END {print s}')
OLD_KB=$(du -k "$BIN_DIR/tailscaled" | awk '{print $1}')
NEED_KB=$((NEW_KB + OLD_KB + 4096))
FREE_KB=$(df -k "$BIN_DIR" | awk 'NR==2 {print $4}')
log "Space needed approx. $((NEED_KB / 1024)) MB, free: $((FREE_KB / 1024)) MB"
if [ "$FREE_KB" -lt "$NEED_KB" ]; then
    die "Not enough free space in $BIN_DIR. Nothing was changed. See the README (Storage section)."
fi

# Backup
mkdir -p "$BACKUP_DIR"
TS_WAS_SYMLINK=0
[ -L "$BIN_DIR/tailscale" ] && TS_WAS_SYMLINK=1
cp -f "$BIN_DIR/tailscaled" "$BACKUP_DIR/tailscaled.bak"
if [ "$TS_WAS_SYMLINK" -eq 0 ] && [ -f "$BIN_DIR/tailscale" ]; then
    cp -f "$BIN_DIR/tailscale" "$BACKUP_DIR/tailscale.bak"
fi
log "Backup is in $BACKUP_DIR"

rollback() {
    warn "Rolling back to the previous version ..."
    "$INIT" stop >/dev/null 2>&1 || true
    rm -f "$BIN_DIR/tailscaled" "$BIN_DIR/tailscale"
    cp -f "$BACKUP_DIR/tailscaled.bak" "$BIN_DIR/tailscaled"
    if [ "$TS_WAS_SYMLINK" -eq 1 ]; then
        ln -s tailscaled "$BIN_DIR/tailscale"
    else
        cp -f "$BACKUP_DIR/tailscale.bak" "$BIN_DIR/tailscale"
    fi
    chmod +x "$BIN_DIR/tailscaled"
    "$INIT" start >/dev/null 2>&1 || true
    warn "Rollback finished."
}

# Replace (first write as .new, then rename)
log "Stopping Tailscale ..."
"$INIT" stop >/dev/null 2>&1 || true

log "Installing new binaries ..."
if ! { cp tailscaled "$BIN_DIR/tailscaled.new" \
    && cp tailscale "$BIN_DIR/tailscale.new" \
    && chmod +x "$BIN_DIR/tailscaled.new" "$BIN_DIR/tailscale.new" \
    && rm -f "$BIN_DIR/tailscale" \
    && mv -f "$BIN_DIR/tailscaled.new" "$BIN_DIR/tailscaled" \
    && mv -f "$BIN_DIR/tailscale.new" "$BIN_DIR/tailscale"; }; then
    rm -f "$BIN_DIR/tailscaled.new" "$BIN_DIR/tailscale.new"
    rollback
    die "Installation failed (space in the overlay?)."
fi

log "Starting Tailscale ..."
"$INIT" start >/dev/null 2>&1 || true

# Wait until the daemon is connected
i=0
while [ "$i" -lt 30 ]; do
    if "$BIN_DIR/tailscale" status >/dev/null 2>&1; then
        break
    fi
    sleep 1
    i=$((i + 1))
done

if ! pidof tailscaled >/dev/null 2>&1; then
    rollback
    die "tailscaled is not running after the update. Previous version restored."
fi

if "$BIN_DIR/tailscale" status >/dev/null 2>&1; then
    log "Tailscale is running and connected."
else
    warn "tailscaled is running but not connected yet (login may be required, or it is still starting)."
    warn "Check with: tailscale status   or   logread | grep -i tailscale | tail -n 30"
fi

# Keep the binaries across sysupgrade (add only once)
touch /etc/sysupgrade.conf
for f in "$BIN_DIR/tailscale" "$BIN_DIR/tailscaled"; do
    grep -qxF "$f" /etc/sysupgrade.conf || echo "$f" >> /etc/sysupgrade.conf
done

log "Done. New version: $("$BIN_DIR/tailscale" version | head -n1)"
