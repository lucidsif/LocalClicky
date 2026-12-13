#!/usr/bin/env bash
#
# fetch-bengali-voice.sh — download 100% on-device open-source Bengali neural TTS,
# multilingual offline Whisper STT, neural speaker ID (CAM++), and optional Kokoro
# English neural TTS models from official k2-fsa/sherpa-onnx GitHub Releases into BOTH:
#   1. vendor/sherpa/{voice-bn,asr-whisper,speaker-id,voice-kokoro}
#   2. ~/Library/Application Support/LocalClicky/sherpa/{voice-bn,asr-whisper,speaker-id,voice-kokoro}
#
# Installing into Application Support lets an already-installed
# /Applications/LocalClicky.app pick up the models immediately without a rebuild,
# while vendor/sherpa lets `swift run` and `scripts/build-app.sh` find and bundle them.
#
# Usage:
#   ./scripts/fetch-bengali-voice.sh
#   ./scripts/fetch-bengali-voice.sh --speaker-id-only
#   ./scripts/fetch-bengali-voice.sh --kokoro
#   ./scripts/fetch-bengali-voice.sh --kokoro-only
#   ./scripts/fetch-bengali-voice.sh --whisper=small
#   ./scripts/fetch-bengali-voice.sh --tts-only
#   ./scripts/fetch-bengali-voice.sh --stt-only --whisper=medium
#   WHISPER_MODEL=small ./scripts/fetch-bengali-voice.sh
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO_SHERPA_DST="$ROOT/vendor/sherpa"
APP_SUPPORT_SHERPA_DST="$HOME/Library/Application Support/LocalClicky/sherpa"

WHISPER_MODEL="${WHISPER_MODEL:-turbo}"
INSTALL_TTS=1
INSTALL_STT=1
INSTALL_SPEAKER_ID=1
FETCH_KOKORO="${FETCH_KOKORO:-0}"

usage() {
  cat <<'EOF'
Usage: fetch-bengali-voice.sh [options]

Options:
  --tts-only                  Install only Bengali neural TTS (vits-coqui-bn-custom_female)
  --stt-only                  Install only offline Whisper STT
  --speaker-id                Also install neural speaker ID model (3D-Speaker CAM++, enabled by default)
  --speaker-id-only           Install only neural speaker ID model (3D-Speaker CAM++)
  --whisper=MODEL             Whisper model size: turbo (default), small, medium, or base
  --kokoro                    Also install optional Kokoro English neural TTS (kokoro-en-v0_19)
  --kokoro-only               Install only optional Kokoro English neural TTS (kokoro-en-v0_19)
  -h, --help                  Show this help message

Environment:
  WHISPER_MODEL               Same as --whisper=MODEL (default: turbo)
  FETCH_KOKORO                Set to 1 to also install Kokoro English neural TTS (default: 0)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --tts-only)
      INSTALL_TTS=1
      INSTALL_STT=0
      INSTALL_SPEAKER_ID=0
      shift
      ;;
    --stt-only)
      INSTALL_TTS=0
      INSTALL_STT=1
      INSTALL_SPEAKER_ID=0
      shift
      ;;
    --speaker-id)
      INSTALL_SPEAKER_ID=1
      shift
      ;;
    --speaker-id-only)
      INSTALL_TTS=0
      INSTALL_STT=0
      FETCH_KOKORO=0
      INSTALL_SPEAKER_ID=1
      shift
      ;;
    --kokoro)
      FETCH_KOKORO=1
      shift
      ;;
    --kokoro-only)
      INSTALL_TTS=0
      INSTALL_STT=0
      INSTALL_SPEAKER_ID=0
      FETCH_KOKORO=1
      shift
      ;;
    --whisper=*)
      WHISPER_MODEL="${1#*=}"
      shift
      ;;
    --whisper)
      if [ $# -lt 2 ]; then
        echo "error: --whisper requires a value (turbo, small, medium, base)" >&2
        exit 1
      fi
      WHISPER_MODEL="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

case "$WHISPER_MODEL" in
  small|medium|turbo|base) ;;
  *)
    echo "error: unsupported WHISPER_MODEL '$WHISPER_MODEL' (expected: turbo, small, medium, or base)" >&2
    exit 1
    ;;
esac

if [ "$INSTALL_TTS" -eq 0 ] && [ "$INSTALL_STT" -eq 0 ] && [ "$FETCH_KOKORO" -eq 0 ] && [ "$INSTALL_SPEAKER_ID" -eq 0 ]; then
  echo "error: nothing to install (cannot combine mutually exclusive --*-only flags)" >&2
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

TTS_ARCHIVE_NAME="vits-coqui-bn-custom_female"
TTS_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/${TTS_ARCHIVE_NAME}.tar.bz2"

WHISPER_ARCHIVE_NAME="sherpa-onnx-whisper-${WHISPER_MODEL}"
WHISPER_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/${WHISPER_ARCHIVE_NAME}.tar.bz2"

SPEAKER_ID_MODEL_NAME="3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx"
SPEAKER_ID_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/${SPEAKER_ID_MODEL_NAME}"

KOKORO_ARCHIVE_NAME="kokoro-en-v0_19"
KOKORO_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/${KOKORO_ARCHIVE_NAME}.tar.bz2"

INSTALLED_SUMMARY=()

install_dir_to_both_targets() {
  local src_dir="$1"
  local subdir_name="$2"

  for base in "$REPO_SHERPA_DST" "$APP_SUPPORT_SHERPA_DST"; do
    local dest="$base/$subdir_name"
    mkdir -p "$base"
    rm -rf "$dest"
    mkdir -p "$dest"
    cp -R "$src_dir/." "$dest/"
    xattr -dr com.apple.quarantine "$dest" 2>/dev/null || true
  done
}

if [ "$INSTALL_TTS" -eq 1 ]; then
  echo "==> Downloading Bengali neural TTS (${TTS_ARCHIVE_NAME})…"
  curl -L --fail --progress-bar "$TTS_URL" -o "$TMP/voice-bn.tar.bz2"

  echo "==> Extracting Bengali neural TTS…"
  mkdir -p "$TMP/tts-extract"
  tar -xjf "$TMP/voice-bn.tar.bz2" -C "$TMP/tts-extract"

  TTS_SRC="$TMP/tts-extract/$TTS_ARCHIVE_NAME"
  if [ ! -d "$TTS_SRC" ]; then
    TTS_MODEL_PATH="$(find "$TMP/tts-extract" -maxdepth 2 -type f -name 'model.onnx' | head -n 1 || true)"
    if [ -n "$TTS_MODEL_PATH" ]; then
      TTS_SRC="$(dirname "$TTS_MODEL_PATH")"
    else
      echo "error: could not locate model.onnx in extracted Bengali TTS archive" >&2
      exit 1
    fi
  fi

  if [ ! -f "$TTS_SRC/model.onnx" ] || [ ! -f "$TTS_SRC/tokens.txt" ]; then
    echo "error: expected model.onnx and tokens.txt in $TTS_SRC" >&2
    exit 1
  fi

  echo "==> Installing Bengali neural TTS into vendor/sherpa/voice-bn and Application Support…"
  install_dir_to_both_targets "$TTS_SRC" "voice-bn"
  TTS_SIZE="$(du -sh "$REPO_SHERPA_DST/voice-bn" | awk '{print $1}')"
  INSTALLED_SUMMARY+=("Bengali TTS (${TTS_ARCHIVE_NAME}, ${TTS_SIZE}):")
  INSTALLED_SUMMARY+=("  - $REPO_SHERPA_DST/voice-bn")
  INSTALLED_SUMMARY+=("  - $APP_SUPPORT_SHERPA_DST/voice-bn")
fi

if [ "$INSTALL_STT" -eq 1 ]; then
  echo "==> Downloading offline Whisper STT (${WHISPER_ARCHIVE_NAME})…"
  curl -L --fail --progress-bar "$WHISPER_URL" -o "$TMP/whisper.tar.bz2"

  echo "==> Extracting offline Whisper STT…"
  mkdir -p "$TMP/stt-extract"
  tar -xjf "$TMP/whisper.tar.bz2" -C "$TMP/stt-extract"

  STT_SRC="$TMP/stt-extract/$WHISPER_ARCHIVE_NAME"
  if [ ! -d "$STT_SRC" ]; then
    STT_TOKENS_PATH="$(find "$TMP/stt-extract" -maxdepth 2 -type f -name '*tokens.txt' | head -n 1 || true)"
    if [ -n "$STT_TOKENS_PATH" ]; then
      STT_SRC="$(dirname "$STT_TOKENS_PATH")"
    else
      echo "error: could not locate *tokens.txt in extracted Whisper archive" >&2
      exit 1
    fi
  fi

  STT_STAGE="$TMP/asr-whisper-stage"
  mkdir -p "$STT_STAGE"

  shopt -s nullglob
  INT8_ENCODERS=("$STT_SRC"/*encoder*.int8.onnx)
  INT8_DECODERS=("$STT_SRC"/*decoder*.int8.onnx)

  if [ ${#INT8_ENCODERS[@]} -gt 0 ] && [ ${#INT8_DECODERS[@]} -gt 0 ]; then
    echo "    selecting lean int8 Whisper weights…"
    cp "${INT8_ENCODERS[@]}" "$STT_STAGE/"
    cp "${INT8_DECODERS[@]}" "$STT_STAGE/"
  else
    echo "    int8 weights not present; copying standard ONNX Whisper weights…"
    ENCODERS=("$STT_SRC"/*encoder*.onnx)
    DECODERS=("$STT_SRC"/*decoder*.onnx)
    if [ ${#ENCODERS[@]} -eq 0 ] || [ ${#DECODERS[@]} -eq 0 ]; then
      echo "error: missing encoder or decoder ONNX files in $STT_SRC" >&2
      exit 1
    fi
    cp "${ENCODERS[@]}" "$STT_STAGE/"
    cp "${DECODERS[@]}" "$STT_STAGE/"
  fi

  TOKENS=("$STT_SRC"/*tokens.txt)
  if [ ${#TOKENS[@]} -eq 0 ]; then
    echo "error: missing *tokens.txt in $STT_SRC" >&2
    exit 1
  fi
  cp "${TOKENS[@]}" "$STT_STAGE/"

  for meta in "$STT_SRC"/LICENSE* "$STT_SRC"/README*; do
    [ -f "$meta" ] && cp "$meta" "$STT_STAGE/"
  done
  shopt -u nullglob

  echo "==> Installing offline Whisper STT into vendor/sherpa/asr-whisper and Application Support…"
  install_dir_to_both_targets "$STT_STAGE" "asr-whisper"
  STT_SIZE="$(du -sh "$REPO_SHERPA_DST/asr-whisper" | awk '{print $1}')"
  INSTALLED_SUMMARY+=("Whisper STT (${WHISPER_ARCHIVE_NAME}, ${STT_SIZE}):")
  INSTALLED_SUMMARY+=("  - $REPO_SHERPA_DST/asr-whisper")
  INSTALLED_SUMMARY+=("  - $APP_SUPPORT_SHERPA_DST/asr-whisper")
fi

if [ "$INSTALL_SPEAKER_ID" -eq 1 ]; then
  echo "==> Downloading neural speaker ID model (${SPEAKER_ID_MODEL_NAME})…"
  SPEAKER_ID_STAGE="$TMP/speaker-id-stage"
  mkdir -p "$SPEAKER_ID_STAGE"
  curl -L --fail --progress-bar "$SPEAKER_ID_URL" -o "$SPEAKER_ID_STAGE/$SPEAKER_ID_MODEL_NAME"

  if [ ! -s "$SPEAKER_ID_STAGE/$SPEAKER_ID_MODEL_NAME" ]; then
    echo "error: downloaded speaker ID model is empty: $SPEAKER_ID_MODEL_NAME" >&2
    exit 1
  fi

  echo "==> Installing neural speaker ID model into vendor/sherpa/speaker-id and Application Support…"
  install_dir_to_both_targets "$SPEAKER_ID_STAGE" "speaker-id"
  SPEAKER_ID_SIZE="$(du -sh "$REPO_SHERPA_DST/speaker-id" | awk '{print $1}')"
  INSTALLED_SUMMARY+=("Neural Speaker ID (${SPEAKER_ID_MODEL_NAME}, ${SPEAKER_ID_SIZE}):")
  INSTALLED_SUMMARY+=("  - $REPO_SHERPA_DST/speaker-id")
  INSTALLED_SUMMARY+=("  - $APP_SUPPORT_SHERPA_DST/speaker-id")
fi

if [ "$FETCH_KOKORO" -eq 1 ]; then
  echo "==> Downloading Kokoro English neural TTS (${KOKORO_ARCHIVE_NAME})…"
  curl -L --fail --progress-bar "$KOKORO_URL" -o "$TMP/voice-kokoro.tar.bz2"

  echo "==> Extracting Kokoro English neural TTS…"
  mkdir -p "$TMP/kokoro-extract"
  tar -xjf "$TMP/voice-kokoro.tar.bz2" -C "$TMP/kokoro-extract"

  KOKORO_SRC="$TMP/kokoro-extract/$KOKORO_ARCHIVE_NAME"
  if [ ! -d "$KOKORO_SRC" ]; then
    KOKORO_MODEL_PATH="$(find "$TMP/kokoro-extract" -maxdepth 2 -type f -name 'model.onnx' | head -n 1 || true)"
    if [ -n "$KOKORO_MODEL_PATH" ]; then
      KOKORO_SRC="$(dirname "$KOKORO_MODEL_PATH")"
    else
      echo "error: could not locate model.onnx in extracted Kokoro TTS archive" >&2
      exit 1
    fi
  fi

  if [ ! -f "$KOKORO_SRC/model.onnx" ] || [ ! -f "$KOKORO_SRC/tokens.txt" ] || [ ! -f "$KOKORO_SRC/voices.bin" ]; then
    echo "error: expected model.onnx, tokens.txt, and voices.bin in $KOKORO_SRC" >&2
    exit 1
  fi

  echo "==> Installing Kokoro English neural TTS into vendor/sherpa/voice-kokoro and Application Support…"
  install_dir_to_both_targets "$KOKORO_SRC" "voice-kokoro"
  KOKORO_SIZE="$(du -sh "$REPO_SHERPA_DST/voice-kokoro" | awk '{print $1}')"
  INSTALLED_SUMMARY+=("Kokoro English TTS (${KOKORO_ARCHIVE_NAME}, ${KOKORO_SIZE}):")
  INSTALLED_SUMMARY+=("  - $REPO_SHERPA_DST/voice-kokoro")
  INSTALLED_SUMMARY+=("  - $APP_SUPPORT_SHERPA_DST/voice-kokoro")
fi

# Strip quarantine across both parent sherpa directories for safety.
xattr -dr com.apple.quarantine "$REPO_SHERPA_DST" 2>/dev/null || true
xattr -dr com.apple.quarantine "$APP_SUPPORT_SHERPA_DST" 2>/dev/null || true

echo ""
echo "==> On-device voice & multilingual Whisper models ready:"
for line in "${INSTALLED_SUMMARY[@]}"; do
  echo "$line"
done
