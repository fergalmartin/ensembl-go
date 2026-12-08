#!/usr/bin/env bash
#
# Build the Linux AppImage and .deb from a clean checkout, then smoke-test the
# packaged backend.
#
# .github/workflows/linux-packages.yml runs this as root in an ubuntu:22.04
# container. The build host's glibc sets the oldest system a package runs on, and
# Ubuntu 22.04 (glibc 2.35) covers Debian 12, Ubuntu 22.04, Mint 21 and newer.
# The same command reproduces a CI build locally; see electron/RELEASE.md.
#
# Environment:
#   REFRESH_GROUPING=1   refresh the species grouping data from Ensembl and NCBI
#                        before packaging (default: package the checked-in copy)
#   SKIP_SYSTEM_DEPS=1   do not apt-get install the build prerequisites
#   NODE_MAJOR=22        Node.js major version to install when node is missing

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NODE_MAJOR="${NODE_MAJOR:-22}"

step() { printf '\n==> %s\n' "$1"; }

if [[ "${SKIP_SYSTEM_DEPS:-0}" != "1" ]]; then
  step "Installing system build prerequisites"
  SUDO=""
  [[ "$(id -u)" -eq 0 ]] || SUDO="sudo"
  export DEBIAN_FRONTEND=noninteractive
  $SUDO apt-get update
  # The -dev libraries let pysam and pyBigWig build from source where no wheel
  # exists for this Python and architecture. mafft is bundled into the packages;
  # dpkg and fakeroot build the .deb.
  $SUDO apt-get install -y --no-install-recommends \
    ca-certificates curl xz-utils git file \
    build-essential python3 python3-venv python3-dev python3-pip \
    zlib1g-dev libbz2-dev liblzma-dev libcurl4-openssl-dev libssl-dev \
    mafft dpkg fakeroot
fi

if ! command -v node >/dev/null 2>&1; then
  step "Installing Node.js ${NODE_MAJOR}"
  case "$(uname -m)" in
    x86_64) node_arch="x64" ;;
    aarch64 | arm64) node_arch="arm64" ;;
    *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
  esac
  node_base="https://nodejs.org/dist/latest-v${NODE_MAJOR}.x"
  node_tmp="$(mktemp -d)"
  curl -fsSL "$node_base/SHASUMS256.txt" -o "$node_tmp/SHASUMS256.txt"
  node_file="$(grep -o "node-v[0-9.]*-linux-${node_arch}\.tar\.xz" "$node_tmp/SHASUMS256.txt" | head -n 1)"
  [[ -n "$node_file" ]] || { echo "No Node.js ${NODE_MAJOR} build for linux-${node_arch}" >&2; exit 1; }
  curl -fsSL "$node_base/$node_file" -o "$node_tmp/$node_file"
  (cd "$node_tmp" && grep " $node_file\$" SHASUMS256.txt | sha256sum -c -)
  mkdir -p /opt/node
  tar -xJf "$node_tmp/$node_file" -C /opt/node --strip-components=1
  rm -rf "$node_tmp"
  export PATH="/opt/node/bin:$PATH"
fi

step "Toolchain"
echo "python3 $(python3 -c 'import platform; print(platform.python_version())')"
echo "node $(node --version), npm $(npm --version)"
getconf GNU_LIBC_VERSION
echo "architecture $(uname -m)"

step "Bootstrapping the checkout"
"$ROOT_DIR/scripts/bootstrap_dev.sh" --with-packaging --no-grouping

# shellcheck source=/dev/null
source "$ROOT_DIR/.venv/bin/activate"

if [[ "${REFRESH_GROUPING:-0}" == "1" ]]; then
  unset ENSEMBL_GO_SKIP_CLASSIFICATION_REFRESH
else
  export ENSEMBL_GO_SKIP_CLASSIFICATION_REFRESH=1
fi

step "Building the AppImage and .deb"
(cd "$ROOT_DIR/electron" && npm run dist:linux)

dist_dir="$ROOT_DIR/electron/dist"
unpacked_dir="$(find "$dist_dir" -maxdepth 1 -type d -name 'linux*-unpacked' | head -n 1)"
[[ -n "$unpacked_dir" ]] || { echo "No linux*-unpacked directory in $dist_dir" >&2; exit 1; }

step "Smoke-testing the packaged backend"
"$ROOT_DIR/scripts/ci/smoke_linux_backend.sh" "$unpacked_dir/resources/backend_dist"

step "Packages"
(
  cd "$dist_dir"
  ls -lh -- *.AppImage *.deb
  sha256sum -- *.AppImage *.deb | tee SHA256SUMS.txt
)
