#!/usr/bin/env bash
set -euo pipefail

URL="https://github.com/parhampahlevann/dagger5.0/releases/download/v5.0/DaggerConnect-5.0.0.zip"
ZIP_NAME="DaggerConnect-5.0.0.zip"
DIR_NAME="DaggerConnect-5.0.0"

SUDO=""
if [[ $EUID -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
        SUDO="sudo"
    else
        echo "Error: Please run as root or install sudo." >&2
        exit 1
    fi
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

MISSING_PKGS=()
command -v curl >/dev/null 2>&1 || MISSING_PKGS+=(curl)
command -v unzip >/dev/null 2>&1 || MISSING_PKGS+=(unzip)

if [[ ${#MISSING_PKGS[@]} -gt 0 ]]; then
    echo "Installing dependencies: ${MISSING_PKGS[*]}..."
    $SUDO apt-get update -qq
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y -qq "${MISSING_PKGS[@]}"
fi

echo "Downloading ${ZIP_NAME}..."
curl -fsSL -o "${TMP_DIR}/${ZIP_NAME}" "$URL"

echo "Extracting ${ZIP_NAME}..."
unzip -qo "${TMP_DIR}/${ZIP_NAME}" -d "$TMP_DIR"

if [[ -f "${TMP_DIR}/${DIR_NAME}/install.sh" ]]; then
    cd "${TMP_DIR}/${DIR_NAME}"
elif [[ -f "${TMP_DIR}/install.sh" ]]; then
    cd "$TMP_DIR"
else
    echo "Error: install.sh not found in the archive." >&2
    exit 1
fi

chmod +x install.sh

echo "Running DaggerConnect installer..."
if [[ ! -t 0 && -r /dev/tty ]]; then
    $SUDO bash install.sh < /dev/tty
else
    $SUDO bash install.sh
fi
