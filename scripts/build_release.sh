#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/.build/release"
APP_NAME="Typeflux"
RELEASE_VARIANT="${TYPEFLUX_RELEASE_VARIANT:-minimal}"
RELEASE_ARCH="${TYPEFLUX_RELEASE_ARCH:-native}"
DEFAULT_PACKAGE_NAME="$APP_NAME"
if [[ "$RELEASE_VARIANT" == "full" ]]; then
  DEFAULT_PACKAGE_NAME="${APP_NAME}-full"
elif [[ "$RELEASE_VARIANT" == "app-only" ]]; then
  DEFAULT_PACKAGE_NAME="${APP_NAME}-app-only"
fi
case "$RELEASE_ARCH" in
  native)
    ;;
  arm64)
    DEFAULT_PACKAGE_NAME="${DEFAULT_PACKAGE_NAME}-apple-silicon"
    ;;
  x86_64)
    DEFAULT_PACKAGE_NAME="${DEFAULT_PACKAGE_NAME}-intel"
    ;;
  universal)
    DEFAULT_PACKAGE_NAME="${DEFAULT_PACKAGE_NAME}-universal"
    ;;
  *)
    echo "Error: unsupported TYPEFLUX_RELEASE_ARCH: ${RELEASE_ARCH}" >&2
    exit 1
    ;;
esac
PACKAGE_NAME="${TYPEFLUX_PACKAGE_NAME:-$DEFAULT_PACKAGE_NAME}"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
APP_EXECUTABLE="${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
ZIP_PATH="${BUILD_DIR}/${PACKAGE_NAME}.zip"
# macOS applies the legacy appearance to apps linked against an older SDK.
MIN_SDK_MAJOR=26

# Xcode 27 defaults to the swiftbuild build system, which stamps the executable
# with the deployment target (13.0) as its SDK. Older toolchains may not accept
# the flag, so detect it from the help text.
select_build_system() {
  local help_text
  help_text="$(swift build --help 2>/dev/null || true)"
  if [[ "$help_text" == *"--build-system"* ]]; then
    SWIFT_BUILD_ARGS+=(--build-system native)
    echo "Build system: native"
  else
    echo "Build system: toolchain default (--build-system is not supported)"
  fi
}

profile_supports_apple_sign_in() {
  local profile_path="$1"
  local decoded_profile
  decoded_profile="$(mktemp "${TMPDIR:-/tmp}/typeflux-profile.XXXXXX")"

  if ! security cms -D -i "$profile_path" >"$decoded_profile" 2>/dev/null; then
    rm -f "$decoded_profile"
    return 1
  fi

  local entitlement_output
  entitlement_output="$(
    /usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.developer.applesignin" "$decoded_profile" 2>/dev/null \
      || true
  )"
  rm -f "$decoded_profile"

  [[ "$entitlement_output" == *"Default"* ]]
}

create_zip_archive() {
  rm -f "$ZIP_PATH"
  (
    cd "$BUILD_DIR"
    ditto -c -k --sequesterRsrc --keepParent "$APP_NAME.app" "$PACKAGE_NAME.zip"
  )
}

verify_main_executable_architecture() {
  if ! command -v lipo >/dev/null 2>&1; then
    echo "Warning: lipo not available; skipping executable architecture audit."
    return 0
  fi

  local archs
  archs="$(lipo -archs "$APP_EXECUTABLE")"
  echo "Main executable architectures: ${archs}"

  case "$RELEASE_ARCH" in
    native)
      return 0
      ;;
    arm64)
      [[ " ${archs} " == *" arm64 "* ]] || {
        echo "Error: expected arm64 slice in ${APP_EXECUTABLE}" >&2
        exit 1
      }
      ;;
    x86_64)
      [[ " ${archs} " == *" x86_64 "* ]] || {
        echo "Error: expected x86_64 slice in ${APP_EXECUTABLE}" >&2
        exit 1
      }
      ;;
    universal)
      [[ " ${archs} " == *" arm64 "* && " ${archs} " == *" x86_64 "* ]] || {
        echo "Error: expected universal executable with arm64 and x86_64 slices in ${APP_EXECUTABLE}" >&2
        exit 1
      }
      ;;
  esac
}

verify_main_executable_sdk() {
  local load_commands sdk_versions sdk
  # -arch all: every slice of a universal binary has its own SDK version.
  if ! load_commands="$(otool -arch all -l "$APP_EXECUTABLE")"; then
    echo "Error: cannot read the load commands of ${APP_EXECUTABLE}" >&2
    exit 1
  fi
  sdk_versions="$(awk '$1 == "sdk" { print $2 }' <<<"$load_commands")"
  if [[ -z "$sdk_versions" ]]; then
    echo "Error: no SDK version found in ${APP_EXECUTABLE}" >&2
    exit 1
  fi
  echo "Main executable SDK: $(paste -sd ' ' - <<<"$sdk_versions")"

  while IFS= read -r sdk; do
    if [[ ! "$sdk" =~ ^[0-9]+(\.[0-9]+)*$ ]] || (( 10#${sdk%%.*} < MIN_SDK_MAJOR )); then
      echo "Error: ${APP_EXECUTABLE} has SDK ${sdk}; ${MIN_SDK_MAJOR} or later is required." >&2
      exit 1
    fi
  done <<<"$sdk_versions"
}

source "$ROOT_DIR/scripts/signing_keychain.sh"
use_local_release_credentials "$0" "$@"
select_signing_identity release "${TYPEFLUX_CODESIGN_IDENTITY:-}" "${TYPEFLUX_CODESIGN_KEYCHAIN:-}"

echo "Building Typeflux release bundle..."
echo "Release variant: ${RELEASE_VARIANT}"
echo "Release architecture: ${RELEASE_ARCH}"

case "$RELEASE_VARIANT" in
  minimal|full|app-only)
    ;;
  *)
    echo "Error: unsupported TYPEFLUX_RELEASE_VARIANT: ${RELEASE_VARIANT}" >&2
    exit 1
    ;;
esac

SWIFT_BUILD_ARGS=(--package-path "$ROOT_DIR" -c release)
case "$RELEASE_ARCH" in
  native)
    ;;
  arm64 | x86_64)
    SWIFT_BUILD_ARGS+=(--arch "$RELEASE_ARCH")
    ;;
  universal)
    SWIFT_BUILD_ARGS+=(--arch arm64 --arch x86_64)
    ;;
esac
select_build_system

swift build "${SWIFT_BUILD_ARGS[@]}"

BIN_DIR="$(swift build "${SWIFT_BUILD_ARGS[@]}" --show-bin-path)"
BIN="$BIN_DIR/Typeflux"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$ROOT_DIR/app/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
BUILD_CHANNEL="${TYPEFLUX_BUILD_CHANNEL:-development}"
case "$BUILD_CHANNEL" in
  stable|preview|development) ;;
  *) echo "Invalid build channel: $BUILD_CHANNEL" >&2; exit 1 ;;
esac
BUILD_ID="$BUILD_CHANNEL-$(uuidgen | tr '[:upper:]' '[:lower:]')"
/usr/libexec/PlistBuddy -c "Add :TypefluxBuildID string $BUILD_ID" "$APP_BUNDLE/Contents/Info.plist"
cp "$BIN" "$APP_BUNDLE/Contents/MacOS/Typeflux"
bash "$ROOT_DIR/scripts/copy_inference_helper.sh" "$BIN_DIR" "$APP_BUNDLE"
bash "$ROOT_DIR/scripts/copy_media_helper.sh" "$BIN_DIR" "$APP_BUNDLE"
bash "$ROOT_DIR/scripts/copy_chat_window_helper.sh" "$BIN_DIR" "$APP_BUNDLE"
cp "$ROOT_DIR/app/Typeflux.icns" "$APP_BUNDLE/Contents/Resources/Typeflux.icns"
bash "$ROOT_DIR/scripts/copy_resource_bundles.sh" "$BIN_DIR" "$APP_BUNDLE/Contents/Resources"
verify_main_executable_architecture
verify_main_executable_sdk

rm -rf "$APP_BUNDLE/Contents/Resources/BundledModels"
rm -rf "$APP_BUNDLE/Contents/Resources/LocalRuntimes"
if [[ "$RELEASE_ARCH" != "x86_64" ]]; then
  bash "$ROOT_DIR/scripts/install_semantic_helper.sh" "$APP_BUNDLE/Contents/Resources/LocalRuntimes"
fi
SHERPA_RUNTIME_ROOT="$APP_BUNDLE/Contents/Resources/LocalRuntimes/sherpa-onnx-v1.12.35-osx-universal2-shared-no-tts"
if [[ "$RELEASE_VARIANT" != "app-only" ]]; then
  "${ROOT_DIR}/scripts/install_bundled_sherpa_runtime.sh" "$SHERPA_RUNTIME_ROOT"
fi

if [[ "$RELEASE_VARIANT" == "full" ]]; then
  # Directory name must match LocalSTTModel.senseVoiceSmall.defaultModelIdentifier
  # so that BundledLocalModelLocator resolves the bundled copy at runtime.
  BUNDLED_SENSEVOICE_DIR="$APP_BUNDLE/Contents/Resources/BundledModels/senseVoiceSmall/sensevoice-small"
  "${ROOT_DIR}/scripts/install_bundled_sensevoice.sh" "$BUNDLED_SENSEVOICE_DIR" "$SHERPA_RUNTIME_ROOT"

  expected_model_file="$BUNDLED_SENSEVOICE_DIR/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/model.int8.onnx"
  if [[ ! -f "$expected_model_file" ]]; then
    echo "Error: bundled SenseVoice model missing at $expected_model_file" >&2
    exit 1
  fi
fi

chmod +x "$APP_BUNDLE/Contents/MacOS/Typeflux"

RUNTIME_ENTITLEMENTS="$ROOT_DIR/app/TypefluxRuntime.entitlements"
APPLE_SIGN_IN_ENTITLEMENTS="$ROOT_DIR/app/Typeflux.entitlements"
TYPEFLUX_PROVISIONING_PROFILE="${TYPEFLUX_PROVISIONING_PROFILE:-}"

# Sign In with Apple requires both the entitlement and an embedded macOS
# provisioning profile whose App ID matches ai.gulu.app.typeflux. Without the profile,
# AMFI rejects the app at launch when restricted entitlements are present, so
# we fall back to runtime-only entitlements and warn the operator.
use_apple_sign_in_entitlements=false
if [[ -n "$TYPEFLUX_PROVISIONING_PROFILE" ]]; then
  if [[ -f "$TYPEFLUX_PROVISIONING_PROFILE" ]]; then
    cp "$TYPEFLUX_PROVISIONING_PROFILE" "$APP_BUNDLE/Contents/embedded.provisionprofile"
    if profile_supports_apple_sign_in "$TYPEFLUX_PROVISIONING_PROFILE"; then
      use_apple_sign_in_entitlements=true
    else
      echo "Warning: embedded provisioning profile does not grant Sign In with Apple."
      echo "Warning: signing release bundle with runtime-only entitlements so it remains launchable."
    fi
  else
    echo "Warning: TYPEFLUX_PROVISIONING_PROFILE does not exist: $TYPEFLUX_PROVISIONING_PROFILE"
    rm -f "$APP_BUNDLE/Contents/embedded.provisionprofile"
  fi
else
  rm -f "$APP_BUNDLE/Contents/embedded.provisionprofile"
fi

entitlements_to_use="$RUNTIME_ENTITLEMENTS"
if [[ "$use_apple_sign_in_entitlements" == true ]]; then
  entitlements_to_use="$APPLE_SIGN_IN_ENTITLEMENTS"
fi

# Notarization requires every Mach-O inside the bundle to carry a Developer ID
# signature, a secure timestamp, and the hardened runtime. The `full` variant
# used to be the only variant with third-party sherpa-onnx binaries; now every
# variant ships the shared local runtime under Contents/Resources/LocalRuntimes.
# These upstream binaries must be signed individually before the outer bundle is
# sealed. `codesign --deep` is deprecated for this and does not cover arbitrary
# Mach-O files under Contents/Resources.
sign_nested_binaries() {
  local resources_root="$APP_BUNDLE/Contents/Resources"
  [[ -d "$resources_root" ]] || return 0

  while IFS= read -r -d '' candidate; do
    [[ -L "$candidate" ]] && continue
    if file "$candidate" 2>/dev/null | grep -qE 'Mach-O|dynamically linked shared library'; then
      echo "Signing nested binary: ${candidate#$APP_BUNDLE/}"
      codesign --keychain "$signing_keychain" --force --sign "$signing_hash" --timestamp --options runtime "$candidate"
    fi
  done < <(find "$resources_root/LocalRuntimes" "$resources_root/BundledModels" -type f \( -perm -u+x -o -name '*.dylib' -o -name '*.so' \) -print0 2>/dev/null)
}

codesign_args=(
  --keychain "$signing_keychain"
  --force
  --sign "$signing_hash"
  --timestamp
  --options runtime
  --identifier "ai.gulu.app.typeflux"
  --entitlements "$entitlements_to_use"
)
python3 "$ROOT_DIR/scripts/embed_swift_runtime.py" "$APP_BUNDLE"
for library in "$APP_BUNDLE"/Contents/Frameworks/libswift*.dylib; do
  [[ -f "$library" ]] || continue
  codesign --keychain "$signing_keychain" --force --sign "$signing_hash" --timestamp --options runtime "$library"
done
sign_nested_binaries
codesign --keychain "$signing_keychain" --force --sign "$signing_hash" --timestamp --options runtime \
  "$APP_BUNDLE/Contents/Helpers/swift-transformers_Hub.bundle"
codesign --keychain "$signing_keychain" --force --sign "$signing_hash" --timestamp --options runtime \
  --entitlements "$ROOT_DIR/app/TypefluxInferenceHelper.entitlements" \
  "$APP_BUNDLE/Contents/Helpers/TypefluxInferenceHelper"
codesign --keychain "$signing_keychain" --force --sign "$signing_hash" --timestamp --options runtime \
  "$APP_BUNDLE/Contents/Helpers/TypefluxMediaHelper"
codesign --keychain "$signing_keychain" --force --sign "$signing_hash" --timestamp --options runtime \
  "$APP_BUNDLE/Contents/Helpers/TypefluxChatWindowHelper.app"
codesign "${codesign_args[@]}" "$APP_EXECUTABLE"
codesign "${codesign_args[@]}" "$APP_BUNDLE"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
echo "Signed with identity: $signing_name"

if [[ "$use_apple_sign_in_entitlements" == true ]]; then
  echo "Embedded provisioning profile: $TYPEFLUX_PROVISIONING_PROFILE"
else
  echo "Warning: Sign In with Apple is disabled for this release build."
  echo "Warning: To enable it, set TYPEFLUX_PROVISIONING_PROFILE to a macOS provisioning profile whose App ID matches ai.gulu.app.typeflux and includes the Sign In with Apple capability."
fi

if [[ "$RELEASE_ARCH" == "arm64" || "$RELEASE_ARCH" == "x86_64" || "$RELEASE_ARCH" == "universal" ]]; then
  "${ROOT_DIR}/scripts/audit_macho_minos.sh" "$APP_BUNDLE" "${TYPEFLUX_MAX_MACHO_MINOS:-13.4}" "$RELEASE_ARCH"
else
  "${ROOT_DIR}/scripts/audit_macho_minos.sh" "$APP_BUNDLE" "${TYPEFLUX_MAX_MACHO_MINOS:-13.4}"
fi

create_zip_archive

echo "Release bundle created: $APP_BUNDLE"
echo "Release archive created: $ZIP_PATH"
