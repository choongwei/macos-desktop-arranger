#!/bin/bash
# desktop_arranger_ctl.sh  —  install / uninstall / status / run-now

LABEL="com.user.desktop-arranger"
PLIST="$HOME/Library/LaunchAgents/${LABEL}.plist"
SCRIPT="$HOME/Scripts/arrange_desktop.sh"

case "${1:-help}" in

    install)
        [[ -x "$SCRIPT" ]] || chmod +x "$SCRIPT"
        if launchctl bootstrap "gui/$(id -u)" "$PLIST"; then
            echo "Installed. Desktop icons will auto-arrange from the left."
            echo "Re-run with 'uninstall' to remove."
        else
            echo "Install failed — check that $PLIST and $SCRIPT exist."
        fi
        ;;

    uninstall)
        # 2>/dev/null suppresses the error when the agent was never loaded
        if launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null; then
            echo "Uninstalled."
        else
            echo "Was not loaded."
        fi
        ;;

    status)
        if launchctl list "$LABEL" >/dev/null 2>&1; then
            echo "(running)"
        else
            echo "(not loaded)"
        fi
        ;;

    run-now)
        "$SCRIPT"
        echo "Done — icons repositioned."
        ;;

    *)
        echo "Usage: $0 [install | uninstall | status | run-now]"
        ;;
esac
