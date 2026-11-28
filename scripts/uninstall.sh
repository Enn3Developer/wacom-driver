#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Undoes scripts/install.sh. Replug the tablet afterwards to use it as a basic mouse.
set -euo pipefail

APP="$HOME/Applications/WacomDriver.app"

LABEL=com.cadenburleson.wacom-driver

if [ -x "$APP/Contents/MacOS/wacom-driver" ]; then
    "$APP/Contents/MacOS/wacom-driver" --uninstall
fi
# Also when the app is already gone or was installed from the disk image into /Applications:
# a LaunchAgent left behind keeps relaunching a missing binary at every login.
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
tccutil reset Accessibility "$LABEL" >/dev/null 2>&1 || true
rm -rf "$APP"
