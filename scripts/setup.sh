#!/usr/bin/env bash
#
# setup.sh — the one command that takes a fresh clone to a running LocalClicky.
# Does everything, in order, and is safe to re-run:
#
#   1. Fetches the neural voice + on-device TTS runtime (fetch-tts; optional —
#      if it fails, the app simply speaks with the built-in Apple voice).
#   2. Probes available local inference engines (Studio Broker, T3 Pi, T3 Maple)
#      and prints setup notes if none are reachable yet.
#   3. Builds, clean-installs to /Applications, and launches the app (install).
#
# Usage:  scripts/setup.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "════════════════════════════════════════════════════════════"
echo "  LocalClicky setup — local-first, nothing leaves your Mac"
echo "════════════════════════════════════════════════════════════"
echo ""

echo "▸ Step 1/3: neural voice (optional)"
if ! "$ROOT/scripts/fetch-tts.sh"; then
  echo "  (neural voice download failed — that's fine, the app will use the"
  echo "   built-in Apple voice instead. You can re-run scripts/fetch-tts.sh later.)"
fi
echo ""

echo "▸ Step 2/3: local inference engines"
FOUND_ENGINE=0
if curl -fsS --max-time 2 http://127.0.0.1:8895/v1/models >/dev/null 2>&1; then
  echo "  ✓ Studio Broker reachable at http://127.0.0.1:8895/v1"
  FOUND_ENGINE=1
else
  echo "  • Studio Broker not detected on http://127.0.0.1:8895/v1 (default engine)"
fi
if [ -x "$HOME/.local/bin/pi-t3" ]; then
  echo "  ✓ T3 Pi found at $HOME/.local/bin/pi-t3"
  FOUND_ENGINE=1
else
  echo "  • T3 Pi not found at $HOME/.local/bin/pi-t3"
fi
if [ -x "$HOME/.local/bin/pi-maple" ]; then
  echo "  ✓ T3 Maple found at $HOME/.local/bin/pi-maple"
  FOUND_ENGINE=1
else
  echo "  • T3 Maple not found at $HOME/.local/bin/pi-maple"
fi
if [ "$FOUND_ENGINE" -eq 0 ]; then
  echo ""
  echo "  Note: Start Studio Broker on 127.0.0.1:8895/v1, or install ~/.local/bin/pi-t3"
  echo "        or ~/.local/bin/pi-maple, then verify with:"
  echo "          swift run localbrain-harness --providers"
fi
echo ""

echo "▸ Step 3/3: build + install + launch"
"$ROOT/scripts/install.sh"
