#!/usr/bin/env bash
#
# self-test-loop.sh — Autonomous offline + live E2E self-test and baseline
# comparison runner for LocalClicky (Studio Broker, T3 Pi, and T3 Maple).
#
# Never loads/unloads/evicts Studio Broker resident models.
#

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

XCODE_TOOLCHAIN="/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin"
if [ -x "$XCODE_TOOLCHAIN/swift" ]; then
  export PATH="$XCODE_TOOLCHAIN:$PATH"
fi

mkdir -p "$ROOT/.build/spm-cache" "$ROOT/.build/module-cache" "$ROOT/.build/xdg-cache"
export CLANG_MODULE_CACHE_PATH="$ROOT/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT/.build/module-cache"
export XDG_CACHE_HOME="$ROOT/.build/xdg-cache"

SWIFT_BUILD_FLAGS=(--disable-sandbox --scratch-path "$ROOT/.build" --cache-path "$ROOT/.build/spm-cache")

OFFLINE_ONLY=false
BACKEND="all"
MODEL_ID=""
BASELINE_ARG=""
SAVE_BASELINE=false

usage() {
  cat <<'EOF'
Usage: scripts/self-test-loop.sh [options]

  --offline-only                     Run swift test, --selftest, --drive-sim, --cua-bench only
  --backend <studio-broker|pi-t3|pi-maple|both|all>
                                     Live E2E backend (default: all = studio-broker + pi-t3 + pi-maple)
  --model <id>                       Optional model ID override for --live-e2e
  --baseline <path>                  Compare against baseline JSON (defaults to per-backend baseline if present)
  --save-baseline                    Save latest passing run JSON as baseline
  --help, -h                         Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --offline-only)
      OFFLINE_ONLY=true
      shift
      ;;
    --backend)
      [ "$#" -ge 2 ] || { echo "❌ --backend requires a value" >&2; exit 1; }
      BACKEND="$2"
      shift 2
      ;;
    --model)
      [ "$#" -ge 2 ] || { echo "❌ --model requires a value" >&2; exit 1; }
      MODEL_ID="$2"
      shift 2
      ;;
    --baseline)
      [ "$#" -ge 2 ] || { echo "❌ --baseline requires a path" >&2; exit 1; }
      BASELINE_ARG="$2"
      shift 2
      ;;
    --save-baseline)
      SAVE_BASELINE=true
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "❌ Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

case "$BACKEND" in
  studio-broker|pi-t3|pi-maple|both|all) ;;
  *)
    echo "❌ Invalid --backend '$BACKEND'. Expected studio-broker, pi-t3, pi-maple, both, or all." >&2
    exit 1
    ;;
esac

echo "==> [1/4] Building LocalClicky & running swift test…"
swift test "${SWIFT_BUILD_FLAGS[@]}"

echo ""
echo "==> [2/4] Building localbrain-harness…"
swift build "${SWIFT_BUILD_FLAGS[@]}" --product localbrain-harness
BIN_DIR="$(swift build "${SWIFT_BUILD_FLAGS[@]}" --product localbrain-harness --show-bin-path)"
HARNESS="$BIN_DIR/localbrain-harness"
[ -x "$HARNESS" ] || { echo "❌ localbrain-harness binary not found at $HARNESS" >&2; exit 1; }

echo ""
echo "==> [3/4] Running offline harness suites (--selftest, --drive-sim, --cua-bench)…"
"$HARNESS" --selftest
"$HARNESS" --drive-sim
"$HARNESS" --cua-bench

if [ "$OFFLINE_ONLY" = true ]; then
  echo ""
  echo "✅ Offline self-test loop passed."
  exit 0
fi

echo ""
echo "==> [4/4] Running live E2E self-test (--live-e2e)…"

BACKENDS=()
IS_MULTI=false
if [ "$BACKEND" = "all" ]; then
  BACKENDS=("studio-broker" "pi-t3" "pi-maple")
  IS_MULTI=true
elif [ "$BACKEND" = "both" ]; then
  BACKENDS=("studio-broker" "pi-maple")
  IS_MULTI=true
else
  BACKENDS=("$BACKEND")
fi

OVERALL_EXIT=0
for b in "${BACKENDS[@]}"; do
  OUT_JSON="$ROOT/.build/live-e2e-${b}.json"
  ARGS=(--live-e2e --backend "$b" --out "$OUT_JSON")
  if [ -n "$MODEL_ID" ]; then
    ARGS+=(--model "$MODEL_ID")
  fi

  COMPARE_FILE=""
  if [ -n "$BASELINE_ARG" ] && [ "$IS_MULTI" = false ]; then
    if [ -f "$BASELINE_ARG" ]; then
      COMPARE_FILE="$BASELINE_ARG"
    fi
  elif [ -f "$ROOT/docs/benchmarks/live-e2e-baseline-${b}.json" ]; then
    COMPARE_FILE="$ROOT/docs/benchmarks/live-e2e-baseline-${b}.json"
  elif [ "$b" = "studio-broker" ] && [ -f "$ROOT/docs/benchmarks/live-e2e-studio-baseline.json" ]; then
    COMPARE_FILE="$ROOT/docs/benchmarks/live-e2e-studio-baseline.json"
  elif [ "$IS_MULTI" = false ] && [ -f "$ROOT/docs/benchmarks/live-e2e-baseline.json" ]; then
    COMPARE_FILE="$ROOT/docs/benchmarks/live-e2e-baseline.json"
  fi

  if [ -n "$COMPARE_FILE" ]; then
    ARGS+=(--compare "$COMPARE_FILE")
  fi

  echo ""
  echo "--- Live E2E: $b ---"
  if "$HARNESS" "${ARGS[@]}"; then
    if [ "$SAVE_BASELINE" = true ]; then
      if [ -n "$BASELINE_ARG" ] && [ "$IS_MULTI" = false ]; then
        TARGET_BASELINE="$BASELINE_ARG"
      elif [ "$IS_MULTI" = true ]; then
        TARGET_BASELINE="$ROOT/docs/benchmarks/live-e2e-baseline-${b}.json"
      else
        TARGET_BASELINE="$ROOT/docs/benchmarks/live-e2e-baseline.json"
      fi
      mkdir -p "$(dirname "$TARGET_BASELINE")"
      cp "$OUT_JSON" "$TARGET_BASELINE"
      echo "💾 Saved baseline -> $TARGET_BASELINE"
    fi
  else
    OVERALL_EXIT=1
  fi
done

exit "$OVERALL_EXIT"
