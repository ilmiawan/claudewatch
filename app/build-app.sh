#!/usr/bin/env bash
#
# build-app.sh — Build, assemble, code-sign, and install Claude Usage Bar as a
#                real macOS .app bundle using a STABLE local self-signed identity.
#
# Why this exists (Plan 004 — Local Signing / Personal Use):
#   This is a pure SwiftPM project. `swift build` produces a bare Unix executable
#   in .build/, NOT a .app bundle. macOS features we need — SMAppService
#   launch-at-login (FR-6.1) and Keychain "Always Allow" persistence (FR-5.1) —
#   only work from a proper, code-signed .app bundle whose signature is STABLE
#   across rebuilds. Ad-hoc signatures change every build, so macOS treats each
#   rebuild as a different app (login-item registration breaks, Keychain re-prompts).
#
#   This script assembles the bundle by hand and signs it with a self-signed
#   code-signing certificate that Muslim created ONCE in Keychain Access. That
#   certificate provides a permanent identity, so the codesign Identifier and
#   Authority stay identical across every rebuild.
#
# Usage:
#   ./build-app.sh "ClaudeUsageBar SelfSign"      # sign with the named identity
#   SIGN_IDENTITY="ClaudeUsageBar SelfSign" ./build-app.sh
#   ./build-app.sh --adhoc                         # dev only: ad-hoc sign (UNSTABLE, for smoke-testing the bundle assembly)
#   ./build-app.sh --no-install "My Identity"      # build+sign but do NOT copy to /Applications
#
# Requirements:
#   - Swift toolchain (swift build)
#   - A self-signed CODE SIGNING certificate in the login keychain (see
#     .claude/diagnosis/plan-004-signing-procedure.md, Step A). Verify with:
#         security find-identity -v -p codesigning
#
set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration (derived from Info.plist — keep in sync)
# ---------------------------------------------------------------------------
APP_NAME="ClaudeUsageBar"                       # bundle + executable name
BUNDLE_ID="tech.hyperjump.claudeusagebar"       # MUST match CFBundleIdentifier in Info.plist
INSTALL_DIR="/Applications"

# Resolve paths relative to this script so it works from any cwd.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_INFO_PLIST="${SCRIPT_DIR}/Sources/ClaudeUsageBar/Resources/Info.plist"
BUILD_DIR="${SCRIPT_DIR}/.build/release"
STAGE_DIR="${SCRIPT_DIR}/.build/app"            # where we assemble the .app before install
APP_BUNDLE="${STAGE_DIR}/${APP_NAME}.app"

# ---------------------------------------------------------------------------
# Parse arguments
# ---------------------------------------------------------------------------
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
ADHOC=0
DO_INSTALL=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --adhoc)       ADHOC=1; shift ;;
    --no-install)  DO_INSTALL=0; shift ;;
    -h|--help)
      grep '^#' "$0" | sed 's/^# \{0,1\}//' | sed '/^!/d'
      exit 0 ;;
    *)             SIGN_IDENTITY="$1"; shift ;;
  esac
done

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m ✓ \033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m ! \033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m ✗ \033[0m %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 0. Pre-flight: verify the signing identity exists (unless --adhoc)
# ---------------------------------------------------------------------------
if [[ "$ADHOC" -eq 0 ]]; then
  [[ -n "$SIGN_IDENTITY" ]] || die "No signing identity given.
    Pass it as an argument:   ./build-app.sh \"ClaudeUsageBar SelfSign\"
    or export SIGN_IDENTITY.  To create the cert, see:
    .claude/diagnosis/plan-004-signing-procedure.md (Step A).
    Or run ./build-app.sh --adhoc to smoke-test the bundle assembly (UNSTABLE signature)."

  if ! security find-identity -v -p codesigning | grep -qF "$SIGN_IDENTITY"; then
    die "Code-signing identity \"$SIGN_IDENTITY\" not found in your keychains.
    Available code-signing identities:
$(security find-identity -v -p codesigning | sed 's/^/      /')
    Create the self-signed cert first — see .claude/diagnosis/plan-004-signing-procedure.md (Step A)."
  fi
  ok "Found code-signing identity: $SIGN_IDENTITY"
else
  warn "Ad-hoc signing requested (--adhoc). Signature is NOT stable across rebuilds."
  warn "This is for smoke-testing bundle assembly only — SMAppService/Keychain persistence will NOT work."
fi

# ---------------------------------------------------------------------------
# 1. Build the release executable
# ---------------------------------------------------------------------------
say "Building release executable (swift build -c release)…"
( cd "$SCRIPT_DIR" && swift build -c release )
[[ -f "${BUILD_DIR}/${APP_NAME}" ]] || die "Expected binary not found at ${BUILD_DIR}/${APP_NAME}"
ok "Built ${BUILD_DIR}/${APP_NAME}"

# ---------------------------------------------------------------------------
# 2. Assemble the .app bundle by hand
#    Contents/
#      ├── MacOS/ClaudeUsageBar     (the executable)
#      ├── Info.plist               (copied from Resources — it's excluded from the SwiftPM target)
#      └── _CodeSignature/          (created by codesign in step 3)
# ---------------------------------------------------------------------------
say "Assembling ${APP_NAME}.app bundle…"
[[ -f "$SRC_INFO_PLIST" ]] || die "Info.plist not found at $SRC_INFO_PLIST"

# Clean any prior staged bundle so we never sign stale contents (idempotent).
rm -rf "$APP_BUNDLE"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp "${BUILD_DIR}/${APP_NAME}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "$SRC_INFO_PLIST" "${APP_BUNDLE}/Contents/Info.plist"

# Sanity: the executable name inside the bundle must be discoverable. macOS falls
# back to the bundle name when CFBundleExecutable is absent (it is, in our plist),
# and our executable is named exactly ClaudeUsageBar, so this is fine. Add it
# explicitly for robustness if not present.
if ! /usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "${APP_BUNDLE}/Contents/Info.plist" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Add :CFBundleExecutable string ${APP_NAME}" "${APP_BUNDLE}/Contents/Info.plist"
fi

# Verify the bundle identifier we're about to sign matches what we expect.
PLIST_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "${APP_BUNDLE}/Contents/Info.plist")"
[[ "$PLIST_ID" == "$BUNDLE_ID" ]] || die "CFBundleIdentifier in Info.plist ($PLIST_ID) != expected ($BUNDLE_ID). Fix Info.plist or this script's BUNDLE_ID."
ok "Bundle assembled at ${APP_BUNDLE} (CFBundleIdentifier=${PLIST_ID})"

# ---------------------------------------------------------------------------
# 3. Code-sign the bundle
#    NOTE: NO --options runtime (hardened runtime). Hardened runtime is meant for
#    notarized Developer-ID distribution; combining it with a self-signed cert can
#    cause launch problems and is out of scope for local personal use (Plan 004).
# ---------------------------------------------------------------------------
say "Code-signing the bundle…"
if [[ "$ADHOC" -eq 1 ]]; then
  codesign --force --deep --sign - "$APP_BUNDLE"
else
  # --deep signs nested code (none here, but harmless & future-proof).
  # --force re-signs even if a signature already exists (idempotent rebuilds).
  codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
fi
ok "Signed."

# ---------------------------------------------------------------------------
# 4. Verify the signature (this is the CORE of Plan 004 — stable identity)
# ---------------------------------------------------------------------------
say "Verifying signature…"
echo "----- codesign -dv -----"
# codesign writes its detail to stderr; capture both.
codesign -dv "$APP_BUNDLE" 2>&1 || die "codesign -dv failed"
echo "------------------------"

# Strict structural verification.
codesign --verify --strict --verbose=2 "$APP_BUNDLE" 2>&1 || die "codesign --verify --strict FAILED — bundle signature is invalid"
ok "codesign --verify --strict passed"

# Assert the Identifier is stable & correct (the whole point of Plan 004).
ACTUAL_ID="$(codesign -dv "$APP_BUNDLE" 2>&1 | sed -n 's/^Identifier=//p')"
[[ "$ACTUAL_ID" == "$BUNDLE_ID" ]] || die "codesign Identifier ($ACTUAL_ID) != $BUNDLE_ID — identity is not what we expect"
ok "Stable Identifier confirmed: $ACTUAL_ID"

if [[ "$ADHOC" -eq 0 ]]; then
  if codesign -dv "$APP_BUNDLE" 2>&1 | grep -q "Signature=adhoc"; then
    die "Signature is still adhoc despite signing with an identity — SMAppService/Keychain persistence will NOT work."
  fi
  AUTHORITY="$(codesign -dvv "$APP_BUNDLE" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
  [[ -n "$AUTHORITY" ]] && ok "Authority: $AUTHORITY (stable self-signed identity — NOT adhoc)"
fi

# ---------------------------------------------------------------------------
# 5. Install to /Applications (idempotent — replaces any prior install)
# ---------------------------------------------------------------------------
if [[ "$DO_INSTALL" -eq 1 ]]; then
  say "Installing to ${INSTALL_DIR}/${APP_NAME}.app…"
  DEST="${INSTALL_DIR}/${APP_NAME}.app"
  # Remove the old install first so we never merge stale files into the new bundle.
  rm -rf "$DEST"
  cp -R "$APP_BUNDLE" "$DEST"
  ok "Installed at $DEST"

  # Re-verify the INSTALLED copy (path can matter for some checks).
  codesign --verify --strict "$DEST" 2>&1 || warn "Installed copy failed strict verify — investigate."
  INSTALLED_ID="$(codesign -dv "$DEST" 2>&1 | sed -n 's/^Identifier=//p')"
  ok "Installed bundle Identifier: $INSTALLED_ID"
else
  warn "Skipping install (--no-install). Bundle left at: $APP_BUNDLE"
fi

# ---------------------------------------------------------------------------
# Done — next steps
# ---------------------------------------------------------------------------
echo
ok "BUILD + SIGN COMPLETE."
if [[ "$DO_INSTALL" -eq 1 ]]; then
  cat <<EOF

Next steps (see .claude/diagnosis/plan-004-signing-procedure.md):
  • Launch:   open "${INSTALL_DIR}/${APP_NAME}.app"
  • Verify identity is STABLE: re-run this script, then compare:
        codesign -dv "${INSTALL_DIR}/${APP_NAME}.app"
    (Identifier= and Authority= must be identical across rebuilds; NO Signature=adhoc)
  • Then test SMAppService (Login Items) and Keychain "Always Allow" persistence
    per Steps D and E of the procedure doc.
EOF
fi
