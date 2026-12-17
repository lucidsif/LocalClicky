#!/usr/bin/env bash
# Real-browser Safari + Chrome local form-fill AX & viewport E2E probe.
# Serves Tests/Fixtures/acme-tall-contact-form.html strictly on loopback 127.0.0.1
# (never touches any external site), opens the bottom contact form in Safari and/or Chrome,
# and verifies localbrain-harness --browser-form-probe discovers labeled inputs in < 350 ms.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURE_DIR="$REPO_ROOT/Tests/Fixtures"
BROWSER="both"
PORT="${LOCALCLICKY_FORM_E2E_PORT:-18742}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --browser)
      BROWSER="${2:-both}"
      shift 2
      ;;
    --port)
      PORT="${2:-18742}"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--browser safari|chrome|both] [--port 18742]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

HARNESS_BIN="$REPO_ROOT/.build/debug/localbrain-harness"
if [[ ! -x "$HARNESS_BIN" ]]; then
  echo "Building localbrain-harness..."
  (cd "$REPO_ROOT" && swift build --product localbrain-harness)
fi

python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$FIXTURE_DIR" >/dev/null 2>&1 &
SERVER_PID=$!
trap 'kill "$SERVER_PID" >/dev/null 2>&1 || true' EXIT
sleep 0.4

URL="http://127.0.0.1:${PORT}/acme-tall-contact-form.html#contact"

probe_browser() {
  local target="$1"
  local app_name="$2"
  echo ""
  echo "=== Opening local fixture in ${app_name}: ${URL} ==="
  open -a "$app_name" "$URL"
  sleep 1.2
  "$HARNESS_BIN" --browser-form-probe "$target"
}

case "$BROWSER" in
  safari)
    probe_browser "safari" "Safari"
    ;;
  chrome)
    probe_browser "chrome" "Google Chrome"
    ;;
  both)
    probe_browser "safari" "Safari"
    if [[ -d "/Applications/Google Chrome.app" ]]; then
      probe_browser "chrome" "Google Chrome"
    else
      echo "Skipping Google Chrome (not installed in /Applications)."
    fi
    ;;
  *)
    echo "Unsupported --browser value: $BROWSER (expected safari|chrome|both)" >&2
    exit 1
    ;;
esac
