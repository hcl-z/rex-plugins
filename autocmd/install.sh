#!/bin/sh
# install.sh -- start the autocmd watcher at login with a launchd agent.
#
# This Rex version doesn't run rex.on handlers from init.lua, so a script keeps
# watching events. launchd restarts it if it stops, for example when the Rex
# server restarts.
#
#   ./install.sh        install and start
#   ./uninstall.sh      stop and remove

set -eu

LABEL="com.clhong.rex-autocmd"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
REX="$HOME/.local/bin/rex"
WATCH="$HOME/person/rex-plugins/autocmd/watch.lua"
LOG="$HOME/Library/Logs/rex-autocmd.log"

if [ ! -x "$REX" ]; then
  echo "rex not found at $REX" >&2
  exit 1
fi
if [ ! -f "$WATCH" ]; then
  echo "watcher not found at $WATCH" >&2
  exit 1
fi

mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$REX</string>
    <string>do</string>
    <string>--all</string>
    <string>--autostart=false</string>
    <string>$WATCH</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>30</integer>
  <key>ProcessType</key>
  <string>Background</string>
  <key>StandardOutPath</key>
  <string>$LOG</string>
  <key>StandardErrorPath</key>
  <string>$LOG</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl kickstart -k "gui/$(id -u)/$LABEL"

echo "autocmd watcher started. Logs: $LOG"
