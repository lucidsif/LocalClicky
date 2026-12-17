#!/usr/bin/env bash
#
# spike-smappservice-tcc.sh
#
# Repeatable smoke spike validating macOS 15.8.4+ (Sequoia / macOS 26) TCC
# responsible-process attribution for an embedded SMAppService.loginItem helper
# inside a single parent .app bundle:
#
#   MizanSpike.app                              (com.mirat.mizan.spike)
#     Contents/Library/LoginItems/
#       MizanScreenHelperSpike.app              (com.mirat.mizan.screen-helper.spike)
#
# Modes:
#   --build-only          (Default) Compile & sign both bundles inside /tmp/mizan-tcc-spike
#                         (safe with no side effects; works offline / inside sandboxes and
#                         falls back to ad-hoc `-` when no real signing identity is visible).
#   --run                 Build, sign (preferring Developer ID Application), register
#                         the nested login item via SMAppService.loginItem (launchd-spawned),
#                         trigger helper AX + Screen Recording probes, and inspect tccd
#                         responsible attribution + sfltool dumpbtm.
#   --run-direct-spawn    Negative control: build, sign, and have the parent process directly
#                         spawn the nested helper (NOT via launchd / SMAppService) to observe
#                         whether macOS attributes helper TCC prompts to the parent bundle.
#   --cleanup             Unregister the SMAppService login item, run `tccutil reset` for
#                         ScreenCapture & Accessibility on both bundle IDs, and delete
#                         /tmp/mizan-tcc-spike.
#   --identity <ID>       Explicit codesign identity SHA-1 or name.
#   --out-dir <DIR>       Override staging directory (default: /tmp/mizan-tcc-spike).
#
set -euo pipefail

MODE="build-only"
OUT_DIR="/tmp/mizan-tcc-spike"
SIGN_IDENTITY=""
PARENT_BUNDLE_ID="com.mirat.mizan.spike"
HELPER_BUNDLE_ID="com.mirat.mizan.screen-helper.spike"

usage() {
  cat <<EOF
Usage: $(basename "$0") [--build-only | --run | --run-direct-spawn | --cleanup] [--identity <ID>] [--out-dir <DIR>]

Verifies macOS 15.8.4+ (Sequoia / macOS 26) SMAppService.loginItem TCC attribution:
  Parent: ${PARENT_BUNDLE_ID} (zero AX / ScreenCapture linkage)
  Helper: ${HELPER_BUNDLE_ID} (nested in Contents/Library/LoginItems/)

Options:
  --build-only        Build, sign, and verify bundle + Designated Requirements only (default).
  --run               Build, sign, register login item via launchd, probe TCC, inspect tccd logs.
  --run-direct-spawn  Negative control: parent spawns nested helper directly (contrast with launchd).
  --cleanup           Unregister login item, reset TCC grants for both IDs, and remove staging dir.
  --identity <ID>     Signing identity hash or common name.
  --out-dir <DIR>     Staging directory (default: /tmp/mizan-tcc-spike).
  -h, --help          Show this help text.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --build-only) MODE="build-only"; shift ;;
    --run) MODE="run"; shift ;;
    --run-direct-spawn) MODE="run-direct-spawn"; shift ;;
    --cleanup) MODE="cleanup"; shift ;;
    --identity)
      [[ $# -ge 2 ]] || { echo "error: --identity requires a value" >&2; exit 2; }
      SIGN_IDENTITY="$2"; shift 2 ;;
    --out-dir)
      [[ $# -ge 2 ]] || { echo "error: --out-dir requires a value" >&2; exit 2; }
      OUT_DIR="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

PARENT_APP="${OUT_DIR}/MizanSpike.app"
HELPER_APP="${PARENT_APP}/Contents/Library/LoginItems/MizanScreenHelperSpike.app"
SRC_DIR="${OUT_DIR}/src"

resolve_swiftc() {
  if [[ -x "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc" ]]; then
    echo "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
  else
    command -v swiftc
  fi
}

resolve_sdk() {
  if command -v xcrun >/dev/null 2>&1; then
    xcrun --sdk macosx --show-sdk-path 2>/dev/null || true
  fi
}

resolve_signing_identity() {
  if [[ -n "${SIGN_IDENTITY}" ]]; then
    echo "${SIGN_IDENTITY}"
    return 0
  fi

  local dev_id
  dev_id="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:/ { print $2; exit }' || true)"
  if [[ -n "${dev_id}" ]]; then
    echo "${dev_id}"
    return 0
  fi

  local apple_dev
  apple_dev="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ { print $2; exit }' || true)"
  if [[ -n "${apple_dev}" ]]; then
    echo "${apple_dev}"
    return 0
  fi

  local local_kc="${HOME}/Library/Keychains/LocalClickySigning.keychain-db"
  if [[ -f "${local_kc}" ]]; then
    local local_id
    local_id="$(security find-identity -v -p codesigning "${local_kc}" 2>/dev/null | awk -F'"' '/LocalClicky Local Signing/ { print $2; exit }' || true)"
    if [[ -n "${local_id}" ]]; then
      echo "${local_id}"
      return 0
    fi
  fi

  echo "-"
}

sign_bundle() {
  local target="$1"
  local id="$2"
  local sign_args=(--force --sign "${id}")
  if [[ "${id}" != "-" ]]; then
    sign_args+=(--options runtime --timestamp=none)
  fi
  codesign "${sign_args[@]}" "${target}"
}

build_spike() {
  local swiftc_bin sdk_path arch
  swiftc_bin="$(resolve_swiftc)"
  sdk_path="$(resolve_sdk)"
  arch="$(uname -m)"

  rm -rf "${PARENT_APP}" "${SRC_DIR}"
  rm -f "${OUT_DIR}/helper-status.txt"
  mkdir -p "${SRC_DIR}" \
           "${PARENT_APP}/Contents/MacOS" \
           "${HELPER_APP}/Contents/MacOS"

  cat > "${SRC_DIR}/ParentMain.swift" <<'SWIFT'
import Foundation
import ServiceManagement

let helperID = "com.mirat.mizan.screen-helper.spike"
let service = SMAppService.loginItem(identifier: helperID)
let args = Set(CommandLine.arguments.dropFirst())

func statusName(_ status: SMAppService.Status) -> String {
    switch status {
    case .notRegistered: return "notRegistered"
    case .enabled: return "enabled"
    case .requiresApproval: return "requiresApproval"
    case .notFound: return "notFound"
    @unknown default: return "unknown(\(status.rawValue))"
    }
}

if args.contains("--unregister") {
    do {
        try service.unregister()
        print("UNREGISTERED \(helperID) status=\(statusName(service.status))")
        exit(0)
    } catch {
        fputs("UNREGISTER_ERROR \(error)\n", stderr)
        exit(1)
    }
}

if args.contains("--register") {
    do {
        try service.register()
        print("REGISTERED \(helperID) status=\(statusName(service.status))")
        exit(0)
    } catch {
        fputs("REGISTER_ERROR \(error)\n", stderr)
        exit(1)
    }
}

if args.contains("--direct-spawn-helper") {
    let helperExec = URL(fileURLWithPath: Bundle.main.bundlePath)
        .appendingPathComponent("Contents/Library/LoginItems/MizanScreenHelperSpike.app/Contents/MacOS/MizanScreenHelperSpike")
    let proc = Process()
    proc.executableURL = helperExec
    proc.arguments = ["--probe-tcc"]
    do {
        try proc.run()
        proc.waitUntilExit()
        print("DIRECT_SPAWN_EXIT status=\(proc.terminationStatus)")
        exit(proc.terminationStatus)
    } catch {
        fputs("DIRECT_SPAWN_ERROR \(error)\n", stderr)
        exit(1)
    }
}

print("PARENT_STATUS bundle=\(Bundle.main.bundleIdentifier ?? "nil") helper=\(helperID) status=\(statusName(service.status))")
SWIFT

  cat > "${SRC_DIR}/HelperMain.swift" <<'SWIFT'
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

let args = Set(CommandLine.arguments.dropFirst())
// Contents/Library/LoginItems/MizanScreenHelperSpike.app -> 5 levels up is OUT_DIR
let outDirURL = URL(fileURLWithPath: Bundle.main.bundlePath)
    .deletingLastPathComponent() // LoginItems
    .deletingLastPathComponent() // Library
    .deletingLastPathComponent() // Contents
    .deletingLastPathComponent() // MizanSpike.app
    .deletingLastPathComponent() // OUT_DIR
let statusFile = outDirURL.appendingPathComponent("helper-status.txt").path

func runProbe(prompt: Bool) -> String {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
    let axTrusted = AXIsProcessTrustedWithOptions(options)
    let screenAccess = CGPreflightScreenCaptureAccess()
    var requestedScreen = screenAccess
    if prompt && !screenAccess {
        requestedScreen = CGRequestScreenCaptureAccess()
    }
    return """
    bundle=\(Bundle.main.bundleIdentifier ?? "nil")
    pid=\(ProcessInfo.processInfo.processIdentifier)
    ppid=\(getppid())
    axTrusted=\(axTrusted)
    screenPreflight=\(screenAccess)
    screenAfterRequest=\(requestedScreen)
    timestamp=\(ISO8601DateFormatter().string(from: Date()))
    """
}

let output = runProbe(prompt: args.contains("--probe-tcc") || !args.contains("--no-prompt"))
try? output.write(toFile: statusFile, atomically: true, encoding: .utf8)
print(output)

if args.contains("--probe-tcc") || args.contains("--no-prompt") {
    exit(0)
}

// When launched by launchd as a LoginItem, stay alive briefly so tccd/sfltool can inspect us.
RunLoop.main.run(until: Date().addingTimeInterval(3.0))
SWIFT

  cat > "${PARENT_APP}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>MizanSpike</string>
  <key>CFBundleIdentifier</key>
  <string>${PARENT_BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>MizanSpike</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
EOF

  cat > "${HELPER_APP}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>MizanScreenHelperSpike</string>
  <key>CFBundleIdentifier</key>
  <string>${HELPER_BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>MizanScreenHelperSpike</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
EOF

  local sdk_args=()
  if [[ -n "${sdk_path}" ]]; then
    sdk_args=(-sdk "${sdk_path}")
  fi

  local module_cache="${OUT_DIR}/module-cache"
  mkdir -p "${module_cache}"

  echo "==> Host macOS: $(sw_vers -productVersion 2>/dev/null || echo unknown) ($(sw_vers -buildVersion 2>/dev/null || echo unknown))"
  echo "==> Compiling MizanSpike (${PARENT_BUNDLE_ID})..."
  "${swiftc_bin}" \
    -target "${arch}-apple-macos14.0" \
    "${sdk_args[@]}" \
    -module-cache-path "${module_cache}" \
    -framework Foundation \
    -framework ServiceManagement \
    "${SRC_DIR}/ParentMain.swift" \
    -o "${PARENT_APP}/Contents/MacOS/MizanSpike"

  echo "==> Compiling MizanScreenHelperSpike (${HELPER_BUNDLE_ID})..."
  "${swiftc_bin}" \
    -target "${arch}-apple-macos14.0" \
    "${sdk_args[@]}" \
    -module-cache-path "${module_cache}" \
    -framework AppKit \
    -framework ApplicationServices \
    -framework CoreGraphics \
    -framework Foundation \
    "${SRC_DIR}/HelperMain.swift" \
    -o "${HELPER_APP}/Contents/MacOS/MizanScreenHelperSpike"

  local chosen_id
  chosen_id="$(resolve_signing_identity)"
  echo "==> Signing inside-out with identity: ${chosen_id}"
  if [[ "${MODE}" != "build-only" && "${chosen_id}" == "-" ]]; then
    echo "WARNING: No Developer ID / Apple Development / Local Signing identity found; SMAppService.loginItem on macOS 15.8.4+ may require a real signing identity (pass --identity <ID>)." >&2
  fi

  # Inside-out signing: nested helper first, then parent bundle.
  sign_bundle "${HELPER_APP}" "${chosen_id}"
  sign_bundle "${PARENT_APP}" "${chosen_id}"

  echo "==> Verifying nested codesign integrity..."
  codesign --verify --deep --strict --verbose=2 "${PARENT_APP}"

  echo "==> Designated Requirements (for MDM PPPC / audit):"
  echo "--- Parent (${PARENT_BUNDLE_ID}) ---"
  codesign -dr - "${PARENT_APP}" 2>&1 || true
  echo "--- Helper (${HELPER_BUNDLE_ID}) ---"
  codesign -dr - "${HELPER_APP}" 2>&1 || true

  echo "==> Checking parent binary Mach-O imports (must NOT link ScreenCaptureKit / ApplicationServices):"
  if otool -L "${PARENT_APP}/Contents/MacOS/MizanSpike" | grep -E "ScreenCaptureKit|ApplicationServices" >/dev/null; then
    echo "FAIL: Parent binary unexpectedly linked ScreenCaptureKit or ApplicationServices!" >&2
    exit 1
  else
    echo "PASS: Parent binary has zero ScreenCaptureKit / ApplicationServices linkage."
  fi
}

inspect_tcc_logs() {
  echo ""
  echo "==> Recent tccd attribution logs (last 45s):"
  log show --last 45s --predicate 'subsystem == "com.apple.TCC"' --style compact 2>/dev/null \
    | grep -i -E "mizan|screen-helper|kTCCServiceScreenCapture|kTCCServiceAccessibility" \
    | tail -n 40 || echo "(No matching TCC log entries in last 45s)"
}

cleanup_spike() {
  if [[ -x "${PARENT_APP}/Contents/MacOS/MizanSpike" ]]; then
    echo "==> Unregistering SMAppService loginItem (${HELPER_BUNDLE_ID})..."
    "${PARENT_APP}/Contents/MacOS/MizanSpike" --unregister || true
  fi
  echo "==> Resetting ScreenCapture & Accessibility TCC grants for both spike bundle IDs..."
  tccutil reset ScreenCapture "${PARENT_BUNDLE_ID}" 2>/dev/null || true
  tccutil reset ScreenCapture "${HELPER_BUNDLE_ID}" 2>/dev/null || true
  tccutil reset Accessibility "${PARENT_BUNDLE_ID}" 2>/dev/null || true
  tccutil reset Accessibility "${HELPER_BUNDLE_ID}" 2>/dev/null || true
  rm -rf "${OUT_DIR}"
  echo "==> Cleaned up ${OUT_DIR} and reset spike TCC state."
}

run_live_spike() {
  build_spike

  echo ""
  echo "==> Registering nested LoginItem via SMAppService.loginItem(identifier: ${HELPER_BUNDLE_ID})..."
  "${PARENT_APP}/Contents/MacOS/MizanSpike" --register

  sleep 2
  echo ""
  echo "==> Helper status output (ppid=1 confirms launchd spawn):"
  if [[ -f "${OUT_DIR}/helper-status.txt" ]]; then
    cat "${OUT_DIR}/helper-status.txt"
  else
    echo "(No helper-status.txt yet; check System Settings -> Login Items & Extensions if status=requiresApproval.)"
  fi

  echo ""
  echo "==> sfltool dumpbtm (filtered for mizan):"
  sfltool dumpbtm 2>/dev/null | grep -i -C 3 "mizan" || echo "(No mizan entries returned by sfltool dumpbtm)"

  inspect_tcc_logs

  echo ""
  echo "Verification checklist (launchd-spawned SMAppService.loginItem):"
  echo "  1. Primary proof: tccd log above reports responsible == ${HELPER_BUNDLE_ID} (note: ppid=1 in helper-status.txt is only a supporting launchd hint, not proof of TCC attribution by itself)."
  echo "  2. System Settings -> Privacy & Security -> Screen & System Audio Recording shows ONLY MizanScreenHelperSpike (${HELPER_BUNDLE_ID}), NOT MizanSpike (${PARENT_BUNDLE_ID})."
  echo "  3. System Settings -> Privacy & Security -> Accessibility shows ONLY MizanScreenHelperSpike (${HELPER_BUNDLE_ID}), NOT MizanSpike (${PARENT_BUNDLE_ID})."
  echo "  4. Optional negative control: $(basename "$0") --cleanup && $(basename "$0") --run-direct-spawn"
  echo "  5. When finished, run: $(basename "$0") --cleanup"
}

run_direct_spawn_negative_control() {
  build_spike

  echo ""
  echo "==> Negative Control: Parent (${PARENT_BUNDLE_ID}) directly spawning nested helper (NO SMAppService / launchd)..."
  "${PARENT_APP}/Contents/MacOS/MizanSpike" --direct-spawn-helper

  echo ""
  echo "==> Helper status output (ppid != 1 confirms direct parent spawn):"
  if [[ -f "${OUT_DIR}/helper-status.txt" ]]; then
    cat "${OUT_DIR}/helper-status.txt"
  fi

  inspect_tcc_logs

  echo ""
  echo "Negative-control check:"
  echo "  Observe whether tccd attributes responsible process to parent ${PARENT_BUNDLE_ID} (confirming parent must NEVER direct-spawn the helper; always use SMAppService.loginItem)."
  echo "  Reset TCC state afterwards with: $(basename "$0") --cleanup"
}

case "${MODE}" in
  build-only) build_spike ;;
  run) run_live_spike ;;
  run-direct-spawn) run_direct_spawn_negative_control ;;
  cleanup) cleanup_spike ;;
esac
