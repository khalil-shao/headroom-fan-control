#!/bin/bash
# Clean install after a read-only hardware check.
set -euo pipefail
cd "$(dirname "$0")"
label=local.fancurve.daemon
plist="/Library/LaunchDaemons/$label.plist"
binary=/Library/PrivilegedHelperTools/fancurved
config="/Library/Application Support/FanCurve"
if [[ $EUID -ne 0 || -z "${SUDO_USER:-}" || ! -x build/fancurved ]]; then
    echo "Run ./build.sh first, then sudo ./install-service.sh" >&2
    exit 1
fi
for path in "$plist" "$binary" "$config"; do
    if [[ -e "$path" || -L "$path" ]]; then
        echo "Existing fan service or configuration at $path. Installation stopped." >&2
        exit 1
    fi
done
if launchctl print "system/$label" >/dev/null 2>&1; then
    echo "The fan service is already loaded." >&2
    exit 1
fi
if [[ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null || true)" != 1 ]]; then
    echo "Headroom requires Apple Silicon." >&2
    exit 1
fi
if (( $(/usr/bin/sw_vers -productVersion | cut -d. -f1) < 14 )); then
    echo "Headroom requires macOS 14 or later." >&2
    exit 1
fi

codesign --verify --strict build/fancurved
build/fancurved preflight
umask 022
if [[ ! -d /Library/PrivilegedHelperTools ]]; then
    install -d -m 755 -o root -g wheel /Library/PrivilegedHelperTools
fi

# Creating the directory also prevents a concurrent install from entering rollback.
mkdir "$config"
rollback() {
    rm -f "$plist" "$binary" "$config/config.json" "$config/status.json"
    rmdir "$config" || true
}
trap rollback EXIT
trap 'exit 1' HUP INT TERM
install -m 755 -o root -g wheel build/fancurved "$binary"
install -m 644 -o "$SUDO_USER" -g wheel Service/default.json "$config/config.json"
cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>$binary</string><string>run</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
</dict></plist>
PLIST
plutil -lint "$plist"
chown "$SUDO_USER" "$config"
# Complete the launchd transaction before allowing an interrupt to remove its files.
trap '' HUP INT TERM
launchctl bootstrap system "$plist"
trap - EXIT
echo "Fan service installed. System Auto is active."
