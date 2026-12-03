#!/usr/bin/env bash
set -euo pipefail

# ----------------------------------------------------------------------------
# DaggerConnect 5.0.0 - automatic installer
# This script downloads the release zip, extracts it, and runs the bundled
# install.sh with root privileges.
#
# Usage:
#   curl -fsSL <raw URL of this file> | sudo bash
#   or:
#   chmod +x install.sh && sudo ./install.sh
# ----------------------------------------------------------------------------

RELEASE_URL="https://github.com/parhampahlevann/dagger5.0/releases/download/v5.0/DaggerConnect-5.0.0.zip"
ZIP_NAME="DaggerConnect-5.0.0.zip"
EXTRACT_DIR="DaggerConnect-5.0.0"

log() { echo -e "\033[1;32m==>\033[0m $*"; }
err() { echo -e "\033[1;31mError:\033[0m $*" >&2; }

if [[ $EUID -ne 0 ]]; then
    err "This script needs root privileges. Run it with sudo:  sudo bash install.sh"
    exit 1
fi

WORK_DIR="$(mktemp -d /tmp/daggerconnect.XXXXXX)"
log "Working directory: ${WORK_DIR}"
cd "${WORK_DIR}"

log "Updating package lists and installing prerequisites (unzip, curl)..."
apt-get update -y
apt-get install -y unzip curl

log "Downloading ${ZIP_NAME} ..."
curl -fsSL -o "${ZIP_NAME}" "${RELEASE_URL}"

log "Extracting archive ..."
unzip -o "${ZIP_NAME}"

if [[ ! -d "${EXTRACT_DIR}" ]]; then
    err "Directory ${EXTRACT_DIR} was not found after extraction. Check the downloaded archive."
    exit 1
fi

cd "${EXTRACT_DIR}"

if [[ ! -f "install.sh" ]]; then
    err "install.sh was not found inside the extracted package."
    exit 1
fi

log "Running the bundled installer (install.sh) ..."
bash install.sh

log "Installation finished successfully."
log "Temporary directory: ${WORK_DIR} — remove it if you no longer need it:  rm -rf ${WORK_DIR}"
