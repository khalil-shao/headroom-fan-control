#!/bin/bash
# Clean install after a read-only hardware check.
set -euo pipefail
cd "$(dirname "$0")"
label=local.fancurve.daemon
plist="/Library/LaunchDaemons/$label.plist"
binary=/Library/PrivilegedHelperTools/fancurved
config="/Library/Application Support/FanCurve"
helper=build/fancurved
defaults=Service/default.json
if [[ "${1:-}" == --bundled ]]; then
    helper=../Helpers/fancurved
    defaults=default.json
fi
if [[ $EUID -ne 0 || -z "${SUDO_USER:-}" || ! -x "$helper" ]]; then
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

codesign --verify --strict "$helper"
"$helper" preflight
umask 022
if [[ ! -d /Library/PrivilegedHelperTools ]]; then
    install -d -m 755 -o root -g wheel /Library/PrivilegedHelperTools
fi

# Creating the directory also prevents a concurrent install from entering rollback.
mkdir "$config"
rollback() {
    rm -f "$plist" "$binary" "$config/config.json" "$config/status.json" "$config/Headroom.session"
    rmdir "$config" || true
}
trap rollback EXIT
trap 'exit 1' HUP INT TERM
install -m 755 -o root -g wheel "$helper" "$binary"
install -m 644 -o "$SUDO_USER" -g wheel "$defaults" "$config/config.json"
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
# Complete the launchd transaction before allowing an interrupt to remove its files.
trap '' HUP INT TERM
launchctl bootstrap system "$plist"
if ! chown "$SUDO_USER" "$config"; then
    launchctl bootout system/"$label"
    exit 1
fi
trap - EXIT
echo "Fan service installed. System Auto is active."
