#!/bin/bash
# One-time install of Earshot from source. Run from the repo folder: scripts/install.sh
set -euo pipefail
cd "$(dirname "$0")/.."
major=$(sw_vers -productVersion | cut -d. -f1)
if (( major < 26 )); then echo "Earshot needs macOS 26 or later (this Mac has $(sw_vers -productVersion))."; exit 1; fi
if ! xcode-select -p >/dev/null 2>&1; then
  echo "Installing Apple's Command Line Tools (a system dialog opens). Run this script again when it finishes."
  xcode-select --install || true
  exit 1
fi
swiftv=$(swift --version 2>/dev/null | sed -n 's/.*Swift version \([0-9]*\.[0-9]*\).*/\1/p' | head -1)
if [[ -z "$swiftv" ]] || ! awk -v v="$swiftv" 'BEGIN{ exit !(v >= 6.2) }'; then
  echo "Earshot needs Swift 6.2 or later (found ${swiftv:-none}). Update the Command Line Tools in System Settings > General > Software Update."
  exit 1
fi
echo "Building Earshot (the first build downloads dependencies and takes a few minutes)..."
scripts/build.sh --install
cat <<MSG

Earshot is installed in ~/Applications and running (look for its icon in the menu bar).

Next:
1. Allow what macOS asks for: Microphone, System Audio Recording, Speech Recognition, Automation (browser tab
   titles) and Accessibility (participant names). Settings > General > Check Permissions lists any you missed.
2. Pick who writes your notes: Settings > Notes > Claude Code, Codex, or an OpenAI-compatible API (OpenAI,
   OpenRouter, or Ollama running locally). Transcription itself always runs on this Mac.
3. Settings > You: your name and a line about your work, so the notes know who they are for.
4. Optional: Settings > Vocabulary, add names and terms your calls use.
MSG
