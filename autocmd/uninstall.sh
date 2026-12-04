#!/bin/sh
# uninstall.sh -- stop the autocmd watcher and remove its launchd agent.

set -eu

LABEL="com.clhong.rex-autocmd"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$PLIST"

echo "autocmd watcher stopped."
