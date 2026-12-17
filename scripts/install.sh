#!/bin/zsh
# Builds the exporter and (re)loads its two jobs:
#   local.wa-export        runs the export every 5 minutes
#   local.wa-export.check  at minute 30, flags it if no export succeeded in 3 hours
set -euo pipefail

repo="${0:A:h:h}"
uid="$(id -u)"
agents="$HOME/Library/LaunchAgents"
work="$HOME/Library/Application Support/wa-export"

"$repo/scripts/make-signing-identity.sh"
"$repo/scripts/build-helper.sh"

mkdir -p "$HOME/Library/Logs/wa-export" "$agents"
for label in local.wa-export local.wa-export.check; do
  plist="$agents/$label.plist"
  launchctl bootout "gui/$uid/$label" 2>/dev/null || true
  template="$(<"$repo/launchd/$label.plist.template")"
  print -r -- "${template//__HOME__/$HOME}" > "$plist"
  launchctl enable "gui/$uid/$label"
  # bootout can take a moment to finish; retry briefly.
  for try in 1 2 3 4 5; do
    launchctl bootstrap "gui/$uid" "$plist" 2>/dev/null && break
    [[ $try == 5 ]] && { echo "could not load $label" >&2; exit 1; }
    sleep 1
  done
done

# Keep message data out of Time Machine backups. The export folder excludes
# itself when the exporter first creates it.
mkdir -p "$work"
tmutil addexclusion "$work" 2>/dev/null || true

echo "loaded. Run once now with: launchctl kickstart -k gui/$uid/local.wa-export"
