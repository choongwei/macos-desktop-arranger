#!/bin/bash
# arrange_desktop.sh
# Rearranges macOS Desktop icons into a left-side column grid (Windows-style).
# Triggered automatically by launchd when ~/Desktop changes.

LOCKFILE="/tmp/arrange_desktop.lock"
if ! mkdir "$LOCKFILE" 2>/dev/null; then
    exit 0
fi
trap 'rmdir "$LOCKFILE" 2>/dev/null' EXIT

sleep 1  # Give Finder time to register new files

/Users/ngchoongwei/Scripts/arrange_desktop_drag2 \
    >> /tmp/desktop-arranger.log 2>&1
