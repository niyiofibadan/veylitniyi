#!/bin/zsh
# Opens the built app and has it draw itself, for a look without a Mac at hand. Usage: scripts/shots.sh <folder>
set -u
cd "$(dirname "$0")/.."
OUT="${1:-/tmp/shots}"; mkdir -p "$OUT"
ID=app.veylitniyi.mac
defaults write $ID debugURLs -bool YES; defaults write $ID onboarded -bool YES; defaults write $ID tips -bool NO; defaults write $ID launchAtLogin -bool NO
open "build/Veylit Niyi.app"; sleep 8
pgrep -fl "Veylit Niyi.app" || { echo "It didn't stay open"; exit 1; }
go() { open "veylitniyi://debug/$1"; sleep 2; }
go "snapshot?mode=expanded&tab=ai&path=$OUT/1-empty.png"
go "agents?draft=Turn%20this%20into%20a%20one-page%20plan"
go "snapshot?mode=expanded&tab=ai&path=$OUT/2-prompt.png"
go "snapshot?mode=compact&path=$OUT/3-working.png"
defaults write $ID pet -string cat
osascript -e 'quit app id "app.veylitniyi.mac"' || pkill -f "Veylit Niyi.app"; sleep 3
open "build/Veylit Niyi.app"; sleep 6
go "agents?ask=1"
go "snapshot?mode=expanded&tab=ai&path=$OUT/4-request.png"
go "snapshot?mode=compact&path=$OUT/5-needs-you-pet.png"
go "snapshot?mode=expanded&tab=ai&drag=1&path=$OUT/6-drag.png"
go "settings?pane=agents&path=$OUT/7-settings.png"
pgrep -f "Veylit Niyi.app" >/dev/null && echo "Still running" || { echo "It crashed"; exit 1; }
ls -l "$OUT"
