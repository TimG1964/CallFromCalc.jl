# Phase 5 results: packaging and deployment

Date: 13 Dec 2026. Platform: Windows 11 x64, LibreOffice 26.8.3.1, Julia 1.13.4.
Tags as in the plan: **[F]** measured or observed here, or read in source; **[C]** conclusion; **[S]** speculation.

## Verdict

**Windows: done and tested.** A clean deployment works end to end. Every check in `experiments/009-phase5-deploy/driver_deploy.py` passes (`out-run2.txt`) [F]:

- `install(startup=…)` installs the extension.
- The first formula starts Julia.
- `status()` reports correctly.
- Julia stops when LibreOffice exits.
- `uninstall()` removes the extension.

All 8,173 unit tests pass, and the Phase 4 driver still passes after the Phase 5 changes (`out-run6.txt`).

**Linux and macOS: built, not run.** The add-in cross-compiles cleanly for all four Tier 1 targets [F]. No Linux or Mac machine (or WSL) was available, so nothing has run on them. A GitHub Actions workflow that runs the full test suite with a real LibreOffice on all three systems is written but has not run, because the project is not yet a GitHub repository.

| Plan criterion | Result |
|---|---|
| `Pkg.add` + `install()` + restart works on a clean machine | Windows: yes, but without a clean VM. The driver installs into a fresh LibreOffice profile. Other systems: pending CI. |
| Upgrade path tested | Partly. `install` replaces an installed extension (`unopkg add --force`), and `status()` detects a function table that is out of date. A version-to-version upgrade awaits a second release. |
| CI green across the matrix | Not run (no repository yet). |

## Platforms

The user asked for Julia's Tier 1 platforms only. These are macOS aarch64, macOS x86-64, Windows x86-64, and Linux glibc x86-64 and i686 (julialang.org/downloads/support). Linux i686 is left out because The Document Foundation no longer builds LibreOffice for it [F]. That leaves four targets:

| Target | Zig target | Library |
|---|---|---|
| `windows_x86_64` | `x86_64-windows-gnu` | `callfromods.uno.dll` |
| `linux_x86_64` | `x86_64-linux-gnu.2.17` (glibc 2.17, as BinaryBuilder) | `callfromods.uno.so` |
| `macosx_x86_64` | `x86_64-macos.10.15` | `callfromods.uno.dylib` |
| `macosx_aarch64` | `aarch64-macos.11.0` | `callfromods.uno.dylib` |

`native/build.sh <target>` builds one target; with no arguments it builds all four. Windows and Linux on ARM64 also build, as optional targets. All builds are clean with `-Wall -Wextra` [F].

**Changes to the C add-in:**
- **Vendored headers.** The 18 LibreOffice SDK headers it needs are copied unchanged into `native/include/` (MPL-2.0, see its README), so builds need no SDK. They come with a portable `sal/typesizes.h`.
- **Finding LibreOffice's functions.** On POSIX the add-in looks them up with `dlsym(RTLD_DEFAULT)`, falling back to `dlopen(…, RTLD_NOLOAD)` on `libuno_sal`/`libuno_cppu`. The fallback is there in case LibreOffice loaded them with `RTLD_LOCAL` [S]. Only Windows has exercised this code.

**macOS signing.** It is still unknown whether a signed LibreOffice loads an unsigned extension dylib [S]. CI on macOS will answer this.

## LibreOffice discovery (`src/libreoffice.jl`)

`find_libreoffice()` returns the `program` folder, the kind of install (`:native` or `:flatpak`), commands for `unopkg` and `soffice`, and LibreOffice's platform.

- **Where it looks**, in order:
  - the environment variable `LO_PROGRAM`;
  - on Windows, the registry (`HKLM`/`HKCU\SOFTWARE\LibreOffice\UNO\InstallPath`), then `Program Files`;
  - on macOS, `/Applications` and `~/Applications`;
  - on Linux, `soffice` on `PATH` (with symlinks resolved), `/usr/lib*/libreoffice`, `/opt/libreoffice*`;
  - Flatpak `org.libreoffice.LibreOffice`, whose `unopkg` runs via `flatpak run --command=unopkg`.
- **Snap** is detected and refused with an explanation. Its strict confinement blocks the add-in's connection setup and the user's files [C].
- **The platform** comes from LibreOffice's own binary header (PE, ELF, Mach-O, or a fat Mach-O that prefers the host's architecture), not from Julia's. This covers x86-64 LibreOffice running under Rosetta beside an arm64 Julia [C]. `install` then builds the extension with the matching library.

On this machine it finds `C:\Program Files\LibreOffice\program` and `windows_x86_64` [F].

## install / uninstall / status

- **`install(; startup, launch=true, profile, …)`**:
  - builds the `.oxt` for LibreOffice's platform and runs `unopkg add --force`;
  - warns if LibreOffice is running;
  - takes 4.8 s [F].
  - The `.oxt` now also holds `callfromods.config`, with the comms folder and, when `launch` is true, the Julia command line.
- **`uninstall()`** runs `unopkg remove`.
- **`status()`** prints ✓/✗ lines and returns a named tuple with:
  - LibreOffice;
  - the library;
  - whether the extension is installed;
  - whether its function table matches the session's `@calc` functions;
  - whether Julia is serving.

  `unopkg list` fails while LibreOffice holds the profile. `status` then reads the installed `description.xml` directly from the profile's extension cache [F].
- **`register_functions`** is now the same as `install` (kept for Phase 3 users).

## Starting Julia from Calc

When a call finds no live Julia, the add-in starts Julia and waits for it. That covers both cases: no port file, or a port file whose server doesn't answer. Julia is started with the settings in `callfromods.config`:

```
julia --project=<active project> --startup-file=no -e 'using CallFromODS; CallFromODS.serve_launched("<startup>")'
```

- **How it is started.** Windows uses `CreateProcessW` with no console window, and only the log and NUL handles are inherited, so the child holds none of LibreOffice's handles. POSIX uses `posix_spawn` with `setsid`.
- **What Julia receives.** Output goes to `<comms>/julia.log`. The environment adds `CALLFROMODS_HOST_PID` and `CALLFROMODS_COMMS_DIR`.
- **Waiting.** The add-in waits for a port file with a live server (`CALLFROMODS_LAUNCH_TIMEOUT_MS`, default 120 s). One launch serves every caller, since they wait on a lock. After a failed launch, calls fail at once for 30 s instead of each waiting.
- **Watchdog.** `serve_launched` includes the startup file (errors are logged, not fatal) and serves. A watchdog stops Julia when the LibreOffice process exits: 0.5 s after exit in the test [F].
- **Flatpak.** Flatpak LibreOffice can't start host programs, so `install` disables launching there. The user runs `serve()` [C].

Measured on Windows [F]:
- the first call, from a stale port file, gives the right answer after 4.7 s (Julia start, package load, include, serve);
- later calls take 0.01 s.

## Time to first call (PrecompileTools)

The workload in `src/precompile.jl` serves on a random local port and sends real requests: `JLEVAL`, `JL`, a matrix `JLCALL`, an async call and a string call. It also builds the function table and the `.rdb`.

| | Before | After |
|---|---|---|
| `using` + `serve()` + first named call | 3.78 s | about 0.7 s (`using` 0.2, `serve` 0.38, first call 0.09) |

## Security

`docs/security.md` sets out what is protected:
- loopback only, token, `Origin`/`Host` checks, server token;
- the comms folder is now mode 0700 and the port file 0600 on POSIX.

What is not protected: a document can run arbitrary Julia code through `JLEVAL`/`JLCALL`. The same file lists possible controls; trusted documents are possible, because the add-in's hidden argument is the calling document.

## Decisions

- **The transport stays HTTP over loopback TCP.** The planned named pipes and Unix sockets are deferred. Phase 2 showed that Calc's own per-cell cost dominates (an add-in call is about 90 µs, Julia's share is small) [F]. TCP also works for Flatpak. The token model, together with the new file permissions, is adequate for a single-user machine [C].
- **The JLL needs a public repository.** `native/build_tarballs.jl` is a Yggdrasil recipe for the four targets. It is untested and has a placeholder repository URL and commit. Until it is published, `native_library` uses `native/out/<platform>/` or `CALLFROMODS_NATIVE_LIBRARY`. Recommendation: after the repo exists, submit the recipe to Yggdrasil and make `native_library` prefer `CallFromODS_jll` [C].
- **Snap is unsupported; Flatpak is supported without auto-launch.**

## CI (`.github/workflows/CI.yml`, not yet run)

The matrix is ubuntu-24.04 (Julia 1 and 1.10), windows-latest, macos-latest (Apple Silicon) and macos-15-intel (the runner label needs checking). Each job:

1. Installs Zig (`mlugg/setup-zig`) and builds the add-in for the runner.
2. Installs LibreOffice: apt `libreoffice-calc-nogui python3-uno`, `brew install --cask libreoffice`, or `choco install libreoffice-fresh`.
3. Creates a profile and runs `Pkg.test()` and `status()`.
4. Runs the Phase 3, 4 and 5 drivers. These use LibreOffice's bundled Python (test-only) and are checked for `RESULT: PASS`.
5. Uploads logs on failure.

The distro LibreOffice on Ubuntu 24.04 is 24.2, older than the 26.8 tested here. That makes it a useful oldest-version check [C].

## Before a public release

- **Licence: done (13 Dec 2026).** MIT, in `LICENSE` (repo root and package folder), crediting CallFromExcel.jl and carrying its notice. The vendored headers stay MPL-2.0.
- **GitHub repository: https://github.com/TimG1964/CallFromODS.jl** (created 13 Dec 2026; the recipe and README point at it). Next: push, then run CI, fix whatever Linux and macOS reveal, and fill in the recipe's commit hash.
- **Contact point 3 with PGS62** before registration or an announcement (plan, section 13).
- **Optional:** a switch to disable `JLEVAL`/`JLCALL`, and trusted documents (see `security.md`).
