#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "This measurement requires macOS and the native FluidAudio runtime." >&2
  exit 1
fi

if [[ -z "${CORTEXA_NATIVE_SMOKE_AUDIO:-}" ]]; then
  echo "Set CORTEXA_NATIVE_SMOKE_AUDIO to a short 16-kHz mono WAV with the expected phrase." >&2
  exit 1
fi

if [[ -z "${CORTEXA_NATIVE_SMOKE_EXPECTED:-}" ]]; then
  echo "Set CORTEXA_NATIVE_SMOKE_EXPECTED to a phrase that must appear in the transcript." >&2
  exit 1
fi

if [[ ! -f "${CORTEXA_NATIVE_SMOKE_AUDIO}" ]]; then
  echo "Smoke audio does not exist: ${CORTEXA_NATIVE_SMOKE_AUDIO}" >&2
  exit 1
fi

if [[ -n "$(git -C "${ROOT_DIR}" status --porcelain --untracked-files=all)" ]]; then
  echo "Run the baseline from a clean Git worktree so the recorded commit identifies the measured code." >&2
  exit 1
fi

PACKAGE_RESOLVED_FILE="${ROOT_DIR}/Package.resolved"
PACKAGE_RESOLVED_SNAPSHOT="$(mktemp /private/tmp/cortexa-package-resolved.XXXXXX)"
cp "${PACKAGE_RESOLVED_FILE}" "${PACKAGE_RESOLVED_SNAPSHOT}"
restorePackageResolved() {
  if ! cmp -s "${PACKAGE_RESOLVED_SNAPSHOT}" "${PACKAGE_RESOLVED_FILE}"; then
    cp "${PACKAGE_RESOLVED_SNAPSHOT}" "${PACKAGE_RESOLVED_FILE}"
  fi
  rm -f "${PACKAGE_RESOLVED_SNAPSHOT}"
}
trap restorePackageResolved EXIT

export CORTEXA_NATIVE_SMOKE_AUDIO
export CORTEXA_NATIVE_SMOKE_EXPECTED
if [[ -n "${CORTEXA_NATIVE_SMOKE_MODEL_ROOT:-}" ]]; then
  export CORTEXA_NATIVE_SMOKE_MODEL_ROOT
fi

GIT_COMMIT="$(git -C "${ROOT_DIR}" rev-parse HEAD)"
MACHINE_MODEL="$(sysctl -n hw.model)"
MACOS_VERSION="$(sw_vers -productVersion)"
PHYSICAL_MEMORY_BYTES="$(sysctl -n hw.memsize)"

echo "timestamp_utc=$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
echo "git_commit=${GIT_COMMIT}"
echo "architecture=$(uname -m)"
echo "machine=${MACHINE_MODEL}"
echo "macos=${MACOS_VERSION}"
echo "physical_memory_bytes=${PHYSICAL_MEMORY_BYTES}"
echo "audio_file=${CORTEXA_NATIVE_SMOKE_AUDIO}"
echo "audio_sha256=$(shasum -a 256 "${CORTEXA_NATIVE_SMOKE_AUDIO}" | awk '{print $1}')"

for model_id in fermion.phonon2 moondream.parakeet-redux; do
  echo "Running isolated ASR performance smoke for ${model_id}"
  case "${model_id}" in
    fermion.phonon2)
      expected_phrase="${CORTEXA_NATIVE_SMOKE_EXPECTED_FERMION_PHONON2:-${CORTEXA_NATIVE_SMOKE_EXPECTED}}"
      ;;
    moondream.parakeet-redux)
      expected_phrase="${CORTEXA_NATIVE_SMOKE_EXPECTED_MOONDREAM_PARAKEET_REDUX:-${CORTEXA_NATIVE_SMOKE_EXPECTED}}"
      ;;
  esac
  CORTEXA_NATIVE_SMOKE_MODEL_ID="${model_id}" \
    CORTEXA_NATIVE_SMOKE_EXPECTED="${expected_phrase}" \
    swift test --package-path "${ROOT_DIR}" \
      --filter 'FluidSpeechEngineSmokeTests/testBothManagedModelsTranscribeAndResetOffline'
done
