#!/usr/bin/env bash
# Build an unsigned device IPA on macOS with Xcode. The IPA must be signed (Sideloadly, AltStore,
# Apple Configurator/Xcode, or an enterprise/MDM pipeline) before installing on a non-jailbroken device.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCHEME="DSHMobile"
PROJECT="${ROOT}/${SCHEME}.xcodeproj"
BUILD_DIR="${ROOT}/build"
DERIVED="${BUILD_DIR}/DerivedData"
OUTPUT="${ROOT}/${SCHEME}-unsigned.ipa"

rm -rf "${BUILD_DIR}" "${OUTPUT}"
mkdir -p "${BUILD_DIR}"

echo "==> Building ${SCHEME} (Release, iphoneos, unsigned)"
xcodebuild \
  -project "${PROJECT}" \
  -scheme "${SCHEME}" \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath "${DERIVED}" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP="${DERIVED}/Build/Products/Release-iphoneos/${SCHEME}.app"
if [[ ! -d "${APP}" ]]; then
  echo "Build finished but ${APP} was not found." >&2
  exit 1
fi

PAYLOAD="${BUILD_DIR}/Payload"
mkdir -p "${PAYLOAD}"
cp -R "${APP}" "${PAYLOAD}/"
( cd "${BUILD_DIR}" && /usr/bin/ditto -c -k --sequesterRsrc --keepParent Payload "${OUTPUT}" )

echo "==> Unsigned IPA: ${OUTPUT}"
echo "    Sign it with your development certificate before installing."
