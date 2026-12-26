#!/bin/bash
# Gives Snapper the permissions a person grants during setup. Only for GitHub's
# disposable Macs, where System Integrity Protection is off. On a real Mac,
# grant them in System Settings.
set -euo pipefail

if [ "${GITHUB_ACTIONS:-}" != "true" ] || [ "${RUNNER_ENVIRONMENT:-}" != "github-hosted" ]; then
  echo "This only runs on GitHub's own Macs." >&2
  exit 1
fi

APP="${1:-/Applications/Snapper.app}"
NOW="$(date +%s)"
for service in kTCCServiceScreenCapture kTCCServiceAccessibility kTCCServiceListenEvent kTCCServicePostEvent; do
  sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" \
    "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, indirect_object_identifier, flags, last_modified)
     VALUES ('$service', 'com.snapper.app', 0, 2, 4, 1, 'UNUSED', 0, $NOW);"
done
sudo killall tccd 2>/dev/null || true

# macOS 15 and later ask again now and then; record that as answered.
approvals="$HOME/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"
mkdir -p "$(dirname "$approvals")"
for key in com.snapper.app "$APP/Contents/MacOS/Snapper"; do
  defaults write "$approvals" "$key" -date "3024-01-01 00:00:00 +0000"
done
killall cfprefsd replayd 2>/dev/null || true
