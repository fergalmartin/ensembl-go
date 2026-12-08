#!/usr/bin/env bash
#
# Install a built Linux package on a clean distribution and smoke-test it.
#
#   scripts/ci/test_linux_package_install.sh deb      <directory containing the .deb>
#   scripts/ci/test_linux_package_install.sh appimage <directory containing the .AppImage>
#
# Runs as root inside a distribution container (see linux-packages.yml).
#
# deb:      installs with apt, as a user would, so the declared dependencies must
#           resolve; then checks that the Electron executable finds every shared
#           library, and smoke-tests the installed backend.
# appimage: extracts the AppImage and smoke-tests its backend. Containers are not
#           desktops and lack the GTK/NSS libraries an AppImage takes from the host,
#           so this checks the bundled backend and MAFFT, not the Electron shell.

set -euo pipefail

kind="${1:?usage: test_linux_package_install.sh deb|appimage <directory>}"
package_dir="$(cd "${2:?missing package directory}" && pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

step() { printf '\n==> %s\n' "$1"; }

if [[ -r /etc/os-release ]]; then
  # shellcheck source=/dev/null
  . /etc/os-release
  echo "Distribution: ${PRETTY_NAME:-unknown}, $(uname -m)"
fi

install_curl() {
  command -v curl >/dev/null 2>&1 && return
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends curl ca-certificates
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y curl
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm curl
  else
    echo "No supported package manager to install curl" >&2
    exit 1
  fi
}

case "$kind" in
  deb)
    deb="$(find "$package_dir" -maxdepth 1 -name '*.deb' | head -n 1)"
    [[ -n "$deb" ]] || { echo "No .deb in $package_dir" >&2; exit 1; }

    step "Installing $(basename "$deb") with apt"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y "$deb"
    install_curl

    package_name="$(dpkg-deb -f "$deb" Package)"
    backend="$(dpkg -L "$package_name" | grep '/resources/backend_dist/ensembl_go_backend$' | head -n 1)"
    [[ -n "$backend" ]] || { echo "Installed package has no bundled backend" >&2; exit 1; }
    install_root="${backend%/resources/backend_dist/ensembl_go_backend}"
    electron_bin="$install_root/$package_name"
    echo "Installed to $install_root"

    step "Checking the Electron executable's shared libraries"
    [[ -x "$electron_bin" ]] || { echo "Electron executable missing: $electron_bin" >&2; exit 1; }
    missing="$(ldd "$electron_bin" | grep 'not found' || true)"
    if [[ -n "$missing" ]]; then
      echo "Libraries the .deb does not pull in (add them to build.deb.depends):" >&2
      echo "$missing" >&2
      exit 1
    fi
    echo "ok: every shared library resolves"

    step "Smoke-testing the installed backend"
    "$SCRIPT_DIR/smoke_linux_backend.sh" "$install_root/resources/backend_dist"
    ;;

  appimage)
    appimage="$(find "$package_dir" -maxdepth 1 -name '*.AppImage' | head -n 1)"
    [[ -n "$appimage" ]] || { echo "No .AppImage in $package_dir" >&2; exit 1; }
    install_curl

    step "Extracting $(basename "$appimage")"
    # Artifact downloads drop the execute bit, as browser downloads do.
    chmod +x "$appimage"
    extract_dir="$(mktemp -d)"
    (cd "$extract_dir" && "$appimage" --appimage-extract >/dev/null)

    step "Smoke-testing the AppImage's backend"
    "$SCRIPT_DIR/smoke_linux_backend.sh" "$extract_dir/squashfs-root/resources/backend_dist"
    ;;

  *)
    echo "Unknown package kind: $kind (expected deb or appimage)" >&2
    exit 1
    ;;
esac

echo
echo "Install test passed."
