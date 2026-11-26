#!/usr/bin/env zsh
set -euo pipefail

INSTALLED_WORKFLOW="$HOME/Library/Services/De-Notch Wallpaper.workflow"

if [[ -d "$INSTALLED_WORKFLOW" ]]; then
  rm -rf "$INSTALLED_WORKFLOW"
  if [[ -x "/System/Library/CoreServices/pbs" ]]; then
    "/System/Library/CoreServices/pbs" -update >/dev/null 2>&1 || true
  fi
  echo "Removed $INSTALLED_WORKFLOW"
else
  echo "Not installed at $INSTALLED_WORKFLOW"
fi
