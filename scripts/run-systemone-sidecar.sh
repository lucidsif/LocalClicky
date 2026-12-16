#!/usr/bin/env bash
#
# run-systemone-sidecar.sh — Launch the local loopback-only System-1 sidecar
# (`/v1/systemone`) for LocalClicky's DriveFastChoiceSelector.
#
# Defaults:
#   SYSTEMONE_HOST=127.0.0.1
#   SYSTEMONE_PORT=8311
#   SYSTEMONE_MODEL=omlab/VLX-Decide-1.0-2B
#   SYSTEMONE_TRUST_REMOTE_CODE=0
#
# Supported model aliases for SYSTEMONE_MODEL:
#   vlx | vlx-decide                      -> omlab/VLX-Decide-1.0-2B
#   d1-2b | liquid-d1-2b | liquidai/d1-2b -> LiquidAI/d1-2B (requires --trust-remote-code)
#   valen | valen-1.5                     -> Valen-Decision-1.5
#   d1                                    -> omlab/D1-1.0-2B
#   clef                                  -> omlab/CLEF-1.0-2B
#   or any custom Hugging Face / local model ID.
#
set -euo pipefail

SYSTEMONE_HOST="${SYSTEMONE_HOST:-127.0.0.1}"
SYSTEMONE_PORT="${SYSTEMONE_PORT:-8311}"
SYSTEMONE_MODEL="${SYSTEMONE_MODEL:-omlab/VLX-Decide-1.0-2B}"
SYSTEMONE_TRUST_REMOTE_CODE="${SYSTEMONE_TRUST_REMOTE_CODE:-0}"
SYSTEMONE_PYTHON="${SYSTEMONE_PYTHON:-python3}"

usage() {
  cat <<'EOF'
Usage: run-systemone-sidecar.sh [--host HOST] [--port PORT] [--model MODEL] [--trust-remote-code]

Environment variables:
  SYSTEMONE_HOST               Loopback host only: 127.0.0.1 (default), localhost, or ::1
  SYSTEMONE_PORT               Loopback TCP port (default: 8311; ports 3773/3774 blocked)
  SYSTEMONE_MODEL              vlx | vlx-decide | d1-2b | liquid-d1-2b | valen | valen-1.5 |
                               d1 | clef | custom HF/local model ID
                               (default: omlab/VLX-Decide-1.0-2B)
  SYSTEMONE_TRUST_REMOTE_CODE  Set to 1 (or pass --trust-remote-code) to explicitly allow custom
                               model code for LiquidAI/d1-2B (default: 0)
  SYSTEMONE_PYTHON             Python executable to check for systemone_server (default: python3)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --host)
      [ $# -ge 2 ] || { echo "ERROR: --host requires a value" >&2; exit 2; }
      SYSTEMONE_HOST="$2"
      shift 2
      ;;
    --host=*)
      SYSTEMONE_HOST="${1#*=}"
      shift
      ;;
    --port)
      [ $# -ge 2 ] || { echo "ERROR: --port requires a value" >&2; exit 2; }
      SYSTEMONE_PORT="$2"
      shift 2
      ;;
    --port=*)
      SYSTEMONE_PORT="${1#*=}"
      shift
      ;;
    --model)
      [ $# -ge 2 ] || { echo "ERROR: --model requires a value" >&2; exit 2; }
      SYSTEMONE_MODEL="$2"
      shift 2
      ;;
    --model=*)
      SYSTEMONE_MODEL="${1#*=}"
      shift
      ;;
    --trust-remote-code)
      SYSTEMONE_TRUST_REMOTE_CODE="1"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

# Strictly enforce loopback-only binding so the sidecar can never bind 0.0.0.0 or LAN.
normalized_host="$(printf '%s' "$SYSTEMONE_HOST" | tr '[:upper:]' '[:lower:]' | sed 's/^\[//;s/\]$//')"
case "$normalized_host" in
  127.0.0.1|localhost|::1)
    ;;
  *)
    echo "ERROR: Refusing non-loopback SYSTEMONE_HOST='$SYSTEMONE_HOST'. Only 127.0.0.1, localhost, or ::1 are permitted." >&2
    exit 1
    ;;
esac

if ! printf '%s' "$SYSTEMONE_PORT" | grep -Eq '^[0-9]+$' || [ "$SYSTEMONE_PORT" -lt 1 ] || [ "$SYSTEMONE_PORT" -gt 65535 ]; then
  echo "ERROR: Invalid SYSTEMONE_PORT='$SYSTEMONE_PORT' (must be 1..65535)." >&2
  exit 1
fi

if [ "$SYSTEMONE_PORT" = "3773" ] || [ "$SYSTEMONE_PORT" = "3774" ]; then
  echo "ERROR: Port $SYSTEMONE_PORT is blocked (T3 Code control-plane port)." >&2
  exit 1
fi

# Resolve convenient model shorthands while preserving custom HF / local paths.
model_lower="$(printf '%s' "$SYSTEMONE_MODEL" | tr '[:upper:]' '[:lower:]')"
case "$model_lower" in
  vlx|vlx-decide)
    RESOLVED_MODEL="omlab/VLX-Decide-1.0-2B"
    ;;
  d1-2b|liquid-d1-2b|liquidai/d1-2b)
    RESOLVED_MODEL="LiquidAI/d1-2B"
    ;;
  valen|valen-1.5)
    RESOLVED_MODEL="Valen-Decision-1.5"
    ;;
  d1)
    RESOLVED_MODEL="omlab/D1-1.0-2B"
    ;;
  clef)
    RESOLVED_MODEL="omlab/CLEF-1.0-2B"
    ;;
  *)
    RESOLVED_MODEL="$SYSTEMONE_MODEL"
    ;;
esac

resolved_lower="$(printf '%s' "$RESOLVED_MODEL" | tr '[:upper:]' '[:lower:]')"
SERVER_ARGS=(--host "$SYSTEMONE_HOST" --port "$SYSTEMONE_PORT" --model "$RESOLVED_MODEL")
TRUST_REMOTE_NOTICE=""

if [ "$resolved_lower" = "liquidai/d1-2b" ]; then
  if [ "$SYSTEMONE_TRUST_REMOTE_CODE" != "1" ]; then
    cat >&2 <<'EOF'
ERROR: LiquidAI/d1-2B requires explicit --trust-remote-code opt-in.

Model details:
  - Model:   LiquidAI/d1-2B (LFM3-VL-2B architecture, PyTorch MPS on Apple Silicon)
  - License: LFM Open License v1.0 (<$10M annual revenue commercial cap)
  - Safety:  Custom model code (trust_remote_code=True) is NEVER enabled silently.

To opt in explicitly as the owner, re-run with either:
  ./scripts/run-systemone-sidecar.sh --model d1-2b --trust-remote-code
  SYSTEMONE_TRUST_REMOTE_CODE=1 ./scripts/run-systemone-sidecar.sh --model d1-2b
EOF
    exit 2
  fi
  TRUST_REMOTE_NOTICE="Trust Remote Code: enabled (explicit owner opt-in for LiquidAI/d1-2B, LFM Open License v1.0)"
  SERVER_ARGS+=(--trust-remote-code)
elif [ "$SYSTEMONE_TRUST_REMOTE_CODE" = "1" ]; then
  SERVER_ARGS+=(--trust-remote-code)
fi

echo "System-1 Sidecar target: http://${SYSTEMONE_HOST}:${SYSTEMONE_PORT}/v1/systemone"
echo "System-1 Model:          ${RESOLVED_MODEL}"
if [ -n "$TRUST_REMOTE_NOTICE" ]; then
  echo "$TRUST_REMOTE_NOTICE"
fi

if command -v systemone-server >/dev/null 2>&1; then
  exec systemone-server "${SERVER_ARGS[@]}"
fi

if command -v systemone_server >/dev/null 2>&1; then
  exec systemone_server "${SERVER_ARGS[@]}"
fi

if command -v "$SYSTEMONE_PYTHON" >/dev/null 2>&1 && "$SYSTEMONE_PYTHON" -c "import systemone_server" >/dev/null 2>&1; then
  exec "$SYSTEMONE_PYTHON" -m systemone_server "${SERVER_ARGS[@]}"
fi

rerun_trust_flag=""
if [ "$resolved_lower" = "liquidai/d1-2b" ] || [ "$SYSTEMONE_TRUST_REMOTE_CODE" = "1" ]; then
  rerun_trust_flag=" --trust-remote-code"
fi

cat >&2 <<EOF

ERROR: Local 'systemone_server' runtime was not found.

Prerequisites to run the optional System-1 sidecar:
  1. Install a Python environment with the System-1 sidecar package ('systemone_server'):
       python3 -m venv ~/.venvs/systemone
       source ~/.venvs/systemone/bin/activate
       pip install systemone-server   # or install from your local System-1 / VLX-Decide checkout
  2. Re-run this script (loopback-only on 127.0.0.1:${SYSTEMONE_PORT}):
       SYSTEMONE_MODEL=${RESOLVED_MODEL} ./scripts/run-systemone-sidecar.sh${rerun_trust_flag}
     Supported defaults/options:
       - Default:  omlab/VLX-Decide-1.0-2B (./scripts/run-systemone-sidecar.sh)
       - Optional: LiquidAI/d1-2B (./scripts/run-systemone-sidecar.sh --model d1-2b --trust-remote-code)

Note: Without the sidecar running, LocalClicky's SystemOneDecisionClient (.auto mode)
automatically falls back (zero extra RAM) to loopback Studio Broker oMLX 1-token logprobs
(default pinned model: gemma-4-e4b-it-OptiQ-4bit on http://127.0.0.1:8895/v1).
EOF
exit 1
