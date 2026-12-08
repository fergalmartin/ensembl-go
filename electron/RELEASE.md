# Building packages

This guide is for maintainers and testers who build installable packages. People
using Ensembl Go run it from source; see [INSTALLATION.md](../INSTALLATION.md).
No packages are currently distributed, so every target below exists for testing.

| Target | Command | Status | Backend shipped as | Build on |
| --- | --- | --- | --- | --- |
| Linux AppImage and `.deb` | `npm run dist:linux` | Experimental | PyInstaller executable | GitHub Actions, Linux, or a Linux container |
| Windows installer and zip | `npm run dist:win` | Experimental | Python source, run in WSL 2 | Windows |
| macOS app, unsigned | `npm run dist:mac:unsigned` | Local testing only | PyInstaller executable | macOS |
| macOS app, signed and notarized | `npm run dist` | Not currently used | PyInstaller executable | macOS |

PyInstaller produces an executable for the machine it runs on, so macOS and Linux
packages must be built on the platform they target; `check-backend-prereqs.js`
rejects a mismatched target. Output goes to `electron/dist` for every target.

- [Before building (all targets)](#before-building-all-targets)
- [After building (all targets)](#after-building-all-targets)
- [Linux](#linux)
- [Windows](#windows)
- [macOS](#macos)

## Before building (all targets)

### Build environment

On macOS or Linux, start from the source setup in
[INSTALLATION.md](../INSTALLATION.md), adding the packaging dependencies
(PyInstaller):

```bash
./scripts/bootstrap_dev.sh --with-packaging
source .venv/bin/activate
```

Keep the virtual environment active while building: the build scripts find
PyInstaller and the backend dependencies through the active `python3`. Windows
uses a different setup; see [Windows](#windows).

### Release checks

From a clean checkout, with the virtual environment active:

```bash
python -m pip install pytest httpx
python -m pytest backend/tests -q
python -m compileall -q backend
TZ=UTC npm --prefix frontend test
npm --prefix frontend run lint
npm --prefix frontend run build
npm --prefix frontend audit --omit=dev
npm --prefix electron audit --omit=dev
python backend/scripts/check_classification_coverage.py
```

The frontend build may warn about the large main bundle; that is a performance
backlog item, not a blocker. Lint warnings do not block packaging; lint errors
do. `TZ=UTC` matches the screenshot-filename tests' assumptions.

### Species grouping artifacts

The Download view uses `backend/data/taxonomy_classification.json` to group
species by NCBI lineage. Species missing from that file fall back to name
heuristics, which can place them in less specific groups. The catalogue is
downloaded at runtime and gains new species, so refresh the classification data
before building.

`dist`, `dist:win` and `dist:linux` run `npm run refresh:classification` before
packaging. It:

1. Downloads the current catalogue and measures classification coverage.
2. Stops if at most 1% of species are uncovered.
3. Otherwise downloads the NCBI taxdump (about 76 MB), regenerates the taxonomy
   classification, and refreshes `project_classification.json`.

Set `ENSEMBL_GO_SKIP_CLASSIFICATION_REFRESH=1` to skip this step and package the
checked-in artifacts as they are; test builds in GitHub Actions do this by default.

To run it by hand, or to see where things stand without building:

```bash
npm --prefix electron run refresh:classification          # refresh if needed
python backend/scripts/check_classification_coverage.py   # report only, changes nothing
npm --prefix electron run refresh:classification -- --force
npm --prefix electron run refresh:classification -- --max-uncovered-percent 0.5
```

The taxdump is cached under `backend/cache/build/`. NCBI rebuilds it daily, so the
cache only helps repeated builds on the same day; it is safe to delete. The
underlying generators, `backend/scripts/generate_taxonomy_classification.py` and
`generate_project_classification.py`, can be run directly to point at a specific
catalogue or taxdump; both take `--audit-only` to report without writing.
`check-backend-prereqs.js` fails the build if either artifact is missing.

### Dependency audit

Use `npm audit --omit=dev` for production npm dependencies, and review the full
audit separately for build tools such as Vite, Rollup, ESLint and
electron-builder. Rerun the audit for each build you share. Review dependency
changes before applying fixes: `npm audit fix --force` can change the major
version of Electron or the packager.

Electron is a dev dependency, but its runtime ships with the application and the
production audit excludes it. Check it separately:

```bash
npm --prefix electron run check:electron-runtime
```

This compares the bundled version with the support window configured in
`scripts/check-electron-runtime.js`, and fails the `dist*` builds that run it when
the runtime falls outside that window.

### MAFFT bundling

macOS and Linux packages bundle MAFFT from `PATH` by default, so Feature
Alignment works without a separate install. To bundle a specific installation,
point at its root, which must contain `bin/mafft` and either `libexec/mafft` or
`lib/mafft`. To package without MAFFT, set `SKIP_MAFFT_BUNDLE=1`:

```bash
export MAFFT_BUNDLE_ROOT=/absolute/path/to/mafft/install/root   # bundle this installation
SKIP_MAFFT_BUNDLE=1 npm run dist:linux                          # or package without MAFFT
```

Homebrew's `mafft` on macOS and the Debian/Ubuntu `mafft` package (`/usr/bin/mafft`
with helpers in `/usr/lib/mafft`) are both recognised. Windows packages never
bundle MAFFT; users install it inside WSL.

## After building (all targets)

### Smoke test

Launch the package, on a clean machine other than the build host where the
platform allows, and check:

- The Home screen renders.
- Backend status reaches ready. This is the check that fails if the backend was
  not bundled or does not match the machine.
- File selection works.
- The species catalogue loads, and a genome can be downloaded and opened.
- If MAFFT is bundled, Feature Alignment succeeds with at least three genomes and
  displays their annotation overlays.
- Screenshot/export save writes the expected file extension.

Packaged applications do not use the source launcher's fixed ports. Their managed
backend prefers port 8000 and picks another free loopback port if 8000 is taken.

### Security checks

- The backend binds to `127.0.0.1` by default.
- `/api/health` responds without a token.
- `/api/config` returns 401 when `ENSEMBL_GO_API_TOKEN` is set and the token
  header is missing.
- Remote genome downloads and Track Hub imports reject non-HTTPS/private-host
  URLs.
- Managed-genome deletion rejects paths outside `output_dir/local_data`.
- Manual-genome removal preserves source files and checks generated-file ownership.

## Linux

**Linux packages are experimental. Installation, launch, and application
features have not been fully tested on Linux desktops, and these steps may need
more for your system.**

Packages contain a native Electron shell and a native PyInstaller backend; people
installing them do not need Python, Node.js, or Docker. Each build produces an
`AppImage` and a `.deb`, for x86-64 or arm64.

### Which package to use

- **Debian, Ubuntu, Linux Mint and other Debian-based systems:** the `.deb`.
  `apt` installs the system libraries Electron needs, and the package installs the
  AppArmor profile that Ubuntu 24.04 and newer require before Electron's sandbox
  can start.
- **Everything else (Fedora, Arch, SteamOS and others):** the AppImage. It runs
  without installation, using the desktop's own GTK and NSS libraries.

On Ubuntu 24.04 and newer the AppImage is the weaker choice: it does not get the
AppArmor profile, so Electron's sandbox may refuse to start.

### Build host

The build environment's glibc sets the oldest system the package will run on, so
build on the oldest distribution you intend to support; a package built on current
Fedora can fail to start on an older Ubuntu release with a loader error. The
GitHub Actions workflow and the Docker command below build in Ubuntu 22.04
(glibc 2.35), which covers Debian 12, Ubuntu 22.04, Linux Mint 21, and newer.
`verify-linux-backend.js` prints the glibc version it built against; record it
with the test results.

The architecture follows the build host: an x86-64 host produces an x86-64
package, an arm64 host an arm64 one. Do not pass an explicit `--x64`/`--arm64`
that disagrees with the host, or the Electron shell and the PyInstaller backend
will not match.

### Build with GitHub Actions

The [Linux packages workflow](../.github/workflows/linux-packages.yml) builds both
packages for x86-64 and arm64 without a Linux machine. It runs only when started
by hand and publishes nothing.

1. On GitHub, open **Actions → Linux packages → Run workflow**, choose the branch,
   and start it. The workflow must exist on the default branch for the button to
   appear; it can then build any branch.
2. Each build job runs [`scripts/ci/build_linux_packages.sh`](../scripts/ci/build_linux_packages.sh)
   in an `ubuntu:22.04` container. It bootstraps the checkout, runs
   `npm run dist:linux`, and smoke-tests the packaged backend: it starts the
   executable, checks the health endpoint, the API token guard and the bundled
   structure viewer, and aligns two sequences with the bundled MAFFT.
3. The install-test jobs then install the `.deb` with `apt` on clean Ubuntu 22.04,
   Ubuntu 24.04 and Debian 12 containers, check that the Electron executable finds
   every shared library, and smoke-test the installed backend. They also run the
   AppImage's backend on Fedora and Arch Linux. Containers are not desktops, so
   these jobs do not open the application window.
4. When the run finishes, download the packages from the **Artifacts** section of
   its summary page (signed in to GitHub). Each artifact is a zip holding one
   package, and it expires after 14 days.

By default the build packages the checked-in species grouping data, so it does
not depend on the Ensembl and NCBI servers being reachable
(`ENSEMBL_GO_SKIP_CLASSIFICATION_REFRESH=1`; see
[Species grouping artifacts](#species-grouping-artifacts)). Tick **Refresh the
species grouping data** when starting the run to refresh it first.

### Build directly on Linux

On Debian or Ubuntu, install the [Linux prerequisites](../INSTALLATION.md#prerequisites)
plus the `.deb` packaging tools, set up the [build environment](#build-environment),
and build:

```bash
sudo apt install dpkg fakeroot
sudo apt install mafft      # optional; bundled when present
./scripts/bootstrap_dev.sh --with-packaging
source .venv/bin/activate
cd electron
npm run dist:linux
```

This runs the release preflight and prebuild, verifies that the produced backend
is an ELF binary matching the host architecture, then builds the AppImage and
`.deb`. For a faster unpacked build to check first, use `npm run dist:linux:dir`.

### Build in Docker

The CI build script also runs locally in Docker with Linux containers. It
installs everything it needs inside an `ubuntu:22.04` container, so the result
matches a GitHub Actions build. Copy the checkout in rather than mounting it, so
host `node_modules` and virtual environments stay out of the build. From the
repository root:

```bash
mkdir -p dist-linux
git ls-files -co --exclude-standard -z \
  | COPYFILE_DISABLE=1 tar --null -T - -cf - \
  | docker run -i --rm --platform linux/amd64 -v "$PWD/dist-linux:/output" ubuntu:22.04 \
      bash -c 'mkdir /build && tar -xf - -C /build && cd /build \
        && bash scripts/ci/build_linux_packages.sh \
        && cp electron/dist/*.AppImage electron/dist/*.deb electron/dist/SHA256SUMS.txt /output/'
```

`--platform linux/amd64` builds x86-64 packages; use `linux/arm64` for arm64. On
an Apple Silicon Mac, arm64 builds run natively, while x86-64 builds need the
Docker environment's x86-64 emulation and are much slower. Use an empty output
directory for each build to avoid mixing old and new artifacts. Building in
Docker does not test the graphical application; install the result on a desktop.

### Using a different catalogue URL

Packaging needs internet access for the species catalogue and, when grouping
needs regenerating, the NCBI taxonomy data. The build-time refresh uses
`https://ftp.ebi.ac.uk/pub/ensemblorganisms/species.json`. A checkout that still
fails with a 404 for `species.new_ftp_structure.json` predates that URL; update it
before retrying.

To use another endpoint, run the refresh yourself with `--catalog-url`, then
build with `ENSEMBL_GO_SKIP_CLASSIFICATION_REFRESH=1` so `dist:linux` does not
repeat the refresh with the default URL. From the repository root:

```bash
npm --prefix electron run refresh:classification -- --catalog-url <url>
(cd electron && ENSEMBL_GO_SKIP_CLASSIFICATION_REFRESH=1 npm run dist:linux)
```

The running application fetches the catalogue separately: it uses the same
`species.json` URL unless `ENSEMBL_GO_SPECIES_JSON_URL` is set, and that
variable does not affect the build-time refresh.

### Installing a test build

There is no code signing on Linux. Use a desktop with a graphical session and a
package matching its CPU architecture (`uname -m` prints `x86_64` or `aarch64`).
Replace the version and architecture in these examples with your package's
filename.

On Debian or Ubuntu, install the `.deb` with `apt` so its declared system
dependencies are installed too, then launch it from the application menu or a
terminal:

```bash
sudo apt update
sudo apt install ./ensembl-go_1.0.0_amd64.deb
ensembl-go
```

Or make the AppImage executable and run it:

```bash
chmod +x Ensembl-Go-1.0.0-x86_64.AppImage
./Ensembl-Go-1.0.0-x86_64.AppImage
```

If the AppImage reports a FUSE error, follow the
[AppImage FUSE instructions](https://docs.appimage.org/user-guide/troubleshooting/fuse.html)
or use the `.deb`. An AppImage does not add itself to the application menu; tools
such as Gear Lever can do that. If the package was built without MAFFT, install
it from the distribution's packages.

Run the [smoke test](#smoke-test), and also check that an output directory outside
`$HOME` is writable. Record the distribution and version, architecture, package
filename, source commit, and any startup errors with the results.

#### Steam Deck

Use the x86-64 AppImage in Desktop Mode. It runs directly on SteamOS, without
Distrobox, Python or Node.js:

1. In Desktop Mode, open the workflow run's page in a browser, download the
   `ensembl-go-linux-x64-appimage` artifact, and unzip it.
2. In Dolphin, right-click the AppImage, open **Properties → Permissions**, and
   tick **Is executable**; or run `chmod +x` on it in Konsole.
3. Double-click it, or run it from Konsole to see the backend's log output.

Running it from Konsole the first time is worth it: if the window does not
appear, the terminal shows why. The `.deb` can also be tried inside an Ubuntu
Distrobox with `sudo apt install ./ensembl-go_*_amd64.deb`, which checks that its
dependencies resolve, although Distrobox does not reproduce a real Ubuntu
desktop's sandbox rules.

### Known Linux specifics

- The backend is a PyInstaller `--onefile` build, so it unpacks to a temporary
  directory on each launch. On hardened systems that mount `/tmp` with `noexec`
  it will fail to start; set `TMPDIR` to an exec-capable path. Switching to
  `--onedir` would remove the caveat and start faster, at the cost of a larger
  resource tree.
- Electron needs a working Chromium sandbox. Requirements vary with the
  distribution's user-namespace policy and the package format. If launch reports
  a sandbox error, keep the error for troubleshooting rather than disabling the
  sandbox as a normal installation step.
- The AppImage uses electron-builder's static AppImage runtime
  (`build.toolsets.appimage` in `electron/package.json`), so it needs no
  `libfuse2`, which Ubuntu 22.04 and newer no longer install. The default legacy
  runtime needs FUSE 2 and, at least on arm64, an unversioned `libz.so` that
  desktops rarely have; the Fedora install test caught it failing to start.
- The `.deb` dependency list (`build.deb.depends`) must cover every library the
  Electron executable links against. The install-test jobs check this with `ldd`
  and name any missing library.
- `snap` is deliberately not a target. Its confinement interferes with launching
  the bundled backend and with reaching output directories outside the snap's own
  writable area.
- User data goes to `~/.config/Ensembl Go`, which Electron passes to the backend.
  The backend's own fallback, used only when that variable is absent, is
  `~/.ensembl_go`.

## Windows

**The Windows build is experimental.**

The Windows package is a native Electron shell whose backend runs in a Python
virtual environment inside an Ubuntu or Debian WSL 2 distro, over localhost HTTP.
It does not ship a native backend executable. Instead it bundles the backend
source, copies it into the distro's native filesystem under
`~/.local/share/ensembl-go/backend/<source-hash>/`, and launches it through
`wsl.exe`. A changed backend gets a new directory.

### Build

On a Windows machine, install Node.js `20.19` or newer. `dist:win` also needs a
Windows Python 3 (`py -3`, `python`, or `ENSEMBL_GO_PYTHON`) for the
[species grouping refresh](#species-grouping-artifacts); `dist:win:dir` does not.
From PowerShell at the repository root:

```powershell
npm --prefix frontend ci
npm --prefix electron ci
cd electron
npm run dist:win:dir
npm run dist:win
```

`dist:win:dir` is a faster unpacked build (`dist\win-unpacked\Ensembl Go.exe`)
for a first check. `dist:win` produces the NSIS installer and zip,
`dist\Ensembl Go-<version>-win-x64.exe` and `.zip`.

### Installing a test build

The test machine needs WSL 2 with an Ubuntu or Debian distro; see Microsoft's
[WSL installation guide](https://learn.microsoft.com/en-us/windows/wsl/install).
Windows Python and MAFFT are not needed.

Install and launch Ensembl Go. On first launch it copies its backend into the
distro's default user's home directory and, when `uv` is available in WSL,
creates the backend's virtual environment automatically, showing progress first.
If setup fails, the setup screen offers copyable `uv` and Python venv commands.
The `uv` route can download Python 3.12 itself; the venv route needs `python3`
and `python3-venv` in WSL. Nothing is installed into the Windows host or the WSL
system Python. MAFFT is optional: install it inside WSL with
`sudo apt install mafft`.

Data paths inside the app must be WSL-visible Linux paths, such as `/mnt/c/...`
for Windows drives. Keep large genome datasets in the WSL filesystem for best
performance.

The backend keeps its configuration and caches in
`~/.local/share/ensembl-go/user-data` in WSL, outside the per-version backend
directories, so they carry over when the bundled backend changes. Uninstalling
from Windows leaves everything under `~/.local/share/ensembl-go/` in place.

Work through [WINDOWS_TEST_CHECKLIST.md](./WINDOWS_TEST_CHECKLIST.md) for the
setup screen, retry flow, and installer checks.

## macOS

### Unsigned local build

With the [build environment](#build-environment) active:

```bash
cd electron
npm run dist:mac:unsigned
```

This builds an unsigned DMG and zip, bundling MAFFT as described under
[MAFFT bundling](#mafft-bundling). It skips the Electron runtime check and the
species grouping refresh that the other `dist` commands run, so run those first
if you need them. The result is not signed or notarized, so use it for local
testing, not distribution.

### Signed and notarized release (not currently used)

`npm run dist` (`dist:mac:release`) builds a signed, notarized DMG and zip.
Its preflight, `scripts/check-macos-release-prereqs.js`, stops unless a
`Developer ID Application` certificate is in the keychain and notarization
credentials are set: `APPLE_API_KEY_PATH`, `APPLE_API_KEY_ID` and
`APPLE_API_ISSUER`; or `APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD` and
`APPLE_TEAM_ID`; or a notarytool keychain profile (`APPLE_KEYCHAIN` and
`APPLE_KEYCHAIN_PROFILE`).
