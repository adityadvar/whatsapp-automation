#!/bin/zsh
# Stops the jobs and removes the app. Exported files and settings are left in place.
set -uo pipefail
uid="$(id -u)"
for label in local.wa-export local.wa-export.check; do
  launchctl bootout "gui/$uid/$label" 2>/dev/null
  rm -f "$HOME/Library/LaunchAgents/$label.plist"
done
rm -rf "$HOME/Applications/WAExport.app"
echo "removed. Left in place: ~/Library/Application Support/wa-export and the export folder."
