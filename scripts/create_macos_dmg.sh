#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARTIFACTS_DIR="${ROOT_DIR}/artifacts/mac"
EXPORT_PATH="${EXPORT_PATH:-${ARTIFACTS_DIR}/release}"
APP_PATH="${APP_PATH:-${EXPORT_PATH}/Cortexa.app}"
DMG_PATH="${DMG_PATH:-${ARTIFACTS_DIR}/Cortexa.dmg}"
VOLUME_NAME="${DMG_VOLUME_NAME:-Cortexa}"
BACKGROUND_SOURCE="${ROOT_DIR}/apps/macos/AppShell/Resources/CortexaInstallerBackground.svg"

log() {
  echo "[create_macos_dmg] $*"
}

error() {
  echo "[create_macos_dmg] ERROR: $*" >&2
  exit 1
}

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    error "Missing required tool '$1'"
  fi
}

require_command swift
require_command python3
require_command codesign
require_command hdiutil

[[ -d "${APP_PATH}" ]] || error "App bundle not found at ${APP_PATH}. Run ./scripts/export_macos_release.sh first."
[[ -f "${BACKGROUND_SOURCE}" ]] || error "Installer background not found at ${BACKGROUND_SOURCE}."

log "Validating bundled runtime payload"
"${ROOT_DIR}/scripts/validate_macos_app_runtime.sh" "${APP_PATH}"

SIGNING_DETAILS="$(codesign -dvvv "${APP_PATH}" 2>&1)" || error "Could not inspect app signature at ${APP_PATH}."
IS_ADHOC_SIGNATURE=0
if grep -Eq '^Signature=adhoc$' <<<"${SIGNING_DETAILS}"; then
  IS_ADHOC_SIGNATURE=1
fi

if [[ "${IS_ADHOC_SIGNATURE}" -eq 1 ]]; then
  if [[ "${CORTEXA_ALLOW_ADHOC:-0}" != "1" ]]; then
    error "Ad-hoc signed apps are accepted only for the open-source release path; set CORTEXA_ALLOW_ADHOC=1 explicitly."
  fi
  log "Packaging an ad-hoc signed app; macOS will require the user to approve it on first launch."
elif ! grep -Eq '^Authority=(Apple Development|Developer ID Application):' <<<"${SIGNING_DETAILS}"; then
  error "App must have an Apple Development, Developer ID Application, or explicitly enabled ad-hoc signature."
elif grep -Eq '^TeamIdentifier=(not set)?$' <<<"${SIGNING_DETAILS}"; then
  error "Refusing to package a persistent Apple signature without a TeamIdentifier; Privacy & Security grants may not survive replacement."
fi
codesign --verify --deep --strict "${APP_PATH}" || error "App signature verification failed at ${APP_PATH}."

mkdir -p "${ARTIFACTS_DIR}"
DMGBUILD_ENV="${ROOT_DIR}/.build/dmgbuild-venv"
DMGBUILD="${DMGBUILD_ENV}/bin/dmgbuild"

if [[ ! -x "${DMGBUILD}" ]]; then
  log "Preparing pinned dmgbuild environment"
  python3 -m venv "${DMGBUILD_ENV}"
  "${DMGBUILD_ENV}/bin/python" -m pip install --disable-pip-version-check -r "${ROOT_DIR}/scripts/requirements-macos-dmg.txt"
fi

TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/wisprlocal-dmg.XXXXXX")"
trap 'rm -rf "${TEMP_DIR}"' EXIT

mkdir -p "${TEMP_DIR}/.background"
BACKGROUND_PNG="${TEMP_DIR}/.background/installation.png"
BACKGROUND_2X_PNG="${TEMP_DIR}/.background/installation@2x.png"
swift -module-cache-path "${TEMP_DIR}/swift-module-cache" "${ROOT_DIR}/scripts/render_macos_dmg_background.swift" \
  "${BACKGROUND_SOURCE}" "${BACKGROUND_PNG}" "${BACKGROUND_2X_PNG}"
[[ -f "${BACKGROUND_PNG}" && -f "${BACKGROUND_2X_PNG}" ]] || error "Could not render installer backgrounds."

log "Creating Finder-layout DMG at ${DMG_PATH}"
"${DMGBUILD}" \
  --settings "${ROOT_DIR}/scripts/macos_dmg_settings.py" \
  -D "app=${APP_PATH}" \
  -D "background=${BACKGROUND_PNG}" \
  "${VOLUME_NAME}" \
  "${DMG_PATH}"

VERIFY_MOUNT_POINT="${TEMP_DIR}/verify"
mkdir -p "${VERIFY_MOUNT_POINT}"
hdiutil attach "${DMG_PATH}" -readonly -nobrowse -noautoopen \
  -mountpoint "${VERIFY_MOUNT_POINT}" >/dev/null
if ! codesign --verify --deep --strict "${VERIFY_MOUNT_POINT}/$(basename "${APP_PATH}")"; then
  hdiutil detach "${VERIFY_MOUNT_POINT}" -quiet
  error "The packaged app signature is invalid after creating the DMG."
fi
hdiutil detach "${VERIFY_MOUNT_POINT}" -quiet
log "Packaged app signature verified"

if [[ -n "${CODE_SIGN_IDENTITY:-}" ]]; then
  log "Signing DMG"
  codesign --force --sign "${CODE_SIGN_IDENTITY}" --timestamp "${DMG_PATH}"
fi

log "DMG created at ${DMG_PATH}"
