# Contributing

Bug fixes, documentation improvements, performance work, focused features, and thoughtful ideas are welcome. This is the canonical guide for building Pomni and submitting a change, also available [on the website](website/src/content/docs/developers/contributing.md). For larger changes, open an issue or discussion first so we can agree on direction.

Documentation-only contributions do not require building the app. For website changes, follow the [website development guide](website/README.md).

## Quick Start

### 1. Install Xcode

Building Pomni requires an **Apple Silicon Mac running macOS 27**, **Xcode 27** for the macOS SDK and signing tools, and the **Swift toolchain pinned in `.swift-version`**. The released Pomni app still supports macOS 26.0 or later.

Install Xcode from [Apple Developer Downloads](https://developer.apple.com/download/all/), open it, and finish its first-launch setup. In **Xcode → Settings → Locations → Command Line Tools**, select Xcode 27. The standalone Command Line Tools package is not a substitute for this Xcode installation.

Install [swiftly](https://www.swift.org/install/macos/) to manage the pinned Swift toolchain.

### 2. Select the Swift toolchain

Use a checkout of this fork for the native workspace bar and YAML support.

From the repository directory, install and confirm the pinned toolchain:

```bash
swiftly install
swift --version
```

The result must report the Swift 6.6 development snapshot named in `.swift-version`.

### 3. Set Up Dependencies

```bash
make setup
```

Setup needs [Lix](https://lix.systems/install/) (or another Nix with flakes). It builds the repository's `flake.nix`: the pinned, prebuilt GhosttyKit is linked at `Frameworks/GhosttyKit.xcframework` and checked against its checksum, and the pinned SwiftFormat, SwiftLint, Python, Fish and Nushell are linked at `.cache/flake-tools`. **You do not need to compile GhosttyKit**, and no Homebrew installation is required.

`nix develop` opens a shell with the pinned tools on `PATH`. With [direnv](https://direnv.net) configured for your shell, run `direnv allow` to load the same environment whenever you enter the checkout. The shell also supplies the pinned tools to `make format-check`, `make lint` and the Git hook. Put checkout-specific environment variables such as `POMNI_RELEASE_APP` in an optional `.env.local` file using `NAME=value` syntax. Git ignores this file.

Run `make hooks` once to enable the pre-commit hook. If you work outside the Nix shell, `make setup-tools` installs the tools for the hook and the formatting and lint commands.

Tool versions and download checksums are recorded in [Scripts/dev-tools.env](Scripts/dev-tools.env), which the flake reads; other packages are pinned by `flake.lock`. Ghostty's internal archive pin remains in [Scripts/build-metadata.env](Scripts/build-metadata.env). Setup preserves an existing framework that does not match the pin and explains the mismatch instead of overwriting it. Setup does not launch Pomni or change privacy permissions, login items, or CLI links.

### 4. Optionally Create a Signing Certificate

For repeated development, [create the local signing certificate below](#optional-signing-certificate). A stable signing identity helps macOS retain the Dev app's permissions across rebuilds. It needs no paid Apple Developer membership.

You can skip this and run Dev immediately. Without the certificate, the build uses ad-hoc signing and warns that you may need to grant permissions again after rebuilding.

### 5. Build and Run Dev

```bash
make run
```

This builds your checked-out code, packages and signs **Pomni Dev.app**, installs it at `~/Applications/Pomni Dev.app`, and opens it. It builds before quitting the running Pomni copy; if that copy cannot quit, installation stops with an error. Your normal Pomni app remains installed. Only one copy runs at a time.

On first launch, grant **Accessibility** and **Input Monitoring** to **Pomni Dev** in the permissions window. **Screen Recording** is optional for capture-derived visuals such as Overview thumbnails. Dev has its own permissions, separate from your normal app. Follow any restart prompt after granting permissions, then return to the permissions window and click **Start Pomni** or **Continue Without Screen Recording**.

Edit code in your preferred editor, then run `make run` again to rebuild. You can also launch the installed Dev app from Finder.

### 6. Verify and Open a Pull Request

After `make setup`, run these checks from the repository root for app code changes.

```bash
make verify
ghostty_library_dir="$(./Scripts/ghostty-preflight.sh print-library-dir)" &&
  PATH="$PWD/.cache/flake-tools/bin:$PATH" \
  LIBRARY_PATH="$ghostty_library_dir${LIBRARY_PATH:+:$LIBRARY_PATH}" \
  "${SWIFTLY_HOME_DIR:-$HOME/.swiftly}/bin/swift" test --arch arm64
```

`make verify` checks formatting, lint, and the build. The second command runs the serial Swift tests with the pinned toolchain, Fish, Nushell and the Ghostty library path. See [Verification](#verification) for concurrency, tooling and website checks.

Commit your change, push your branch to your fork, and open a draft pull request targeting **`dappermint/pomni:pomni`**. Explain the problem, the resulting behavior, and what you verified. Say what you could not check and why.

If you open a PR as ready, GitHub Actions converts it to a draft shortly after you open it. When your changes are complete, click **Ready for review**.

Please pause pushes during review. Add requested fixes as new commits so reviewers can see what changed. Avoid force-pushing or rebasing while a review is in progress. If you need to keep working, convert the PR back to a draft and mark it ready again when you finish.

## Everyday Commands

| Command | Result |
| --- | --- |
| `make setup` | Check prerequisites and obtain the pinned dependencies. |
| `make doctor` | Diagnose tools, dependencies, signing, and app paths without changing them. |
| `make hooks` | Enable staged checks for whitespace errors, conflict markers, Swift formatting and lint, and stale IPC encoders. Unpublished pinned downloads produce a warning. |
| `make build` | Build the app without installing or launching it. |
| `make run` | Build, sign, install, and switch to Dev; alias for `make dev-install`. |
| `make use-dev` | Switch to the installed Dev app without rebuilding. |
| `make use-release` | Switch back to the normal app at `/Applications/Pomni.app`. |

If your normal app is elsewhere, set its path when switching:

```bash
POMNI_RELEASE_APP="$HOME/Applications/Pomni.app" make use-release
```

The development commands do not install the normal release. If you need it, follow the [installation guide](website/src/content/docs/guides/install.md).

## Separate Settings and State

The installed Dev app has the fixed identity `io.github.dappermint.Pomni.dev`, which selects its own storage directories even when launched from Finder:

| Data | Normal app | Dev app |
| --- | --- | --- |
| Settings | `~/.config/pomni/settings.yaml` | `~/.config/pomni-dev/settings.yaml` |
| Saved state | `~/.local/state/pomni/` | `~/.local/state/pomni-dev/` |
| Pomni diagnostics | `~/.local/state/pomni/diagnostics/` | `~/.local/state/pomni-dev/diagnostics/` |

On first installation, the helper copies your normal `settings.yaml` into an independent Dev file. Existing Dev settings are preserved, and later edits are never synchronized. If no normal settings file exists, Dev uses its defaults. Saved state and clipboard history start fresh; they are not copied.

Absolute `XDG_CONFIG_HOME` and `XDG_STATE_HOME` values replace the corresponding base directories, with `pomni` or `pomni-dev` appended. Relative values are ignored. These variables must be available to the app process: a variable set only in a Terminal session is not automatically available to a Finder launch.

Keep **Start at Login** disabled in Dev. The helper does not change login registration. Dev can still display normal release-update notifications; installing a stable update does not rebuild your development code. Use `make run` to rebuild Dev.

### Testing the CLI

Both copies use the same IPC socket, so an existing `pomnictl` command talks to whichever copy is running. Enable IPC in that copy's settings when testing CLI commands.

To test the CLI built from your changes, invoke it directly:

```bash
"$HOME/Applications/Pomni Dev.app/Contents/MacOS/pomnictl" --help
```

Setup and switching do not change CLI links. Dev's **Install CLI** setting can create a link to its bundled CLI when no conflicting link exists; use the embedded path above to leave your normal CLI setup alone.

## Optional Signing Certificate

Create one certificate and reuse it for future builds:

1. Open **Keychain Access** using Spotlight and select the **login** keychain.
2. Choose **Keychain Access → Certificate Assistant → Create a Certificate**.
3. Set **Name** to `Pomni Dev`, **Identity Type** to **Self Signed Root**, and **Certificate Type** to **Code Signing**.
4. Click **Create**, accept the self-signed certificate prompt, and click **Done**. Keep the certificate and its private key in your login keychain.
5. Double-click the certificate, expand **Trust**, and set **Code Signing** to **Always Trust**. Close the window and confirm the change if prompted.
6. Run `make doctor`, then rebuild with `make run`.

See Apple's [certificate creation guide](https://support.apple.com/guide/keychain-access/create-self-signed-certificates-kyca8916/mac) and [code-signing instructions](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/Procedures/Procedures.html) for background. If macOS asks whether `codesign` may access this certificate's private key while building, allow that access.

To use an existing local code-signing identity with another name:

```bash
POMNI_SIGNING_IDENTITY="Your Certificate Name" make run
```

## Verification

Run `make format` to apply formatting and the required license headers. Run `make verify` afterward to check formatting, lint, and an arm64 debug build. The commands use the versions installed by `make setup`.

Every Swift source and test file starts with the two-line GPL-2.0 header enforced by SwiftFormat. Preserve that header. `Package.swift` keeps its `swift-tools-version` directive on line one. Keep contributions in Swift, and avoid additional source comments; use clear names and structure.

Use a focused regression test for changed behavior. Wait for the event or state transition the test needs. Avoid sleeps and fixed delays. For visible changes, describe what you tried by hand in the running app and what you observed.

During development, run `make test-bars` for workspace bar, PomniShell, menu and system stats changes. Use `swift test --filter` for a single class or method with the tool paths above. These filters select tests by name and can miss dependencies.

Run `make test-ui` in a logged-in Mac session with Screen Recording access for the Settings, Welcome, display picker, status panel, app rule and launcher fixtures. Set `POMNI_SETTINGS_SNAPSHOTS` and `POMNI_STATUS_MENU_SNAPSHOTS` to local directories to save reference images. CI compiles the live checks without presenting these windows.

Runtime changes require the [full serial suite](#6-verify-and-open-a-pull-request). For concurrency changes, also run `make test-shards`. This runs several serial XCTest processes concurrently. Avoid `swift test --parallel` on your everyday Mac. It starts a process for each test and can leave behind CursorUIViewService windows that slow down window switching.

Live tests that depend on the machine compile only when `POMNI_LIVE_CHECKS` is set. They run separately from the default suite.

For changes to setup, packaging, development installation, or related tooling, also run `make test-dev-tools`. This runs the Python development-tooling tests and is included in CI's **Tooling** job.

Use the [Mac interface checklist](docs/interface-checks.md) for interactions that need a real display, keyboard or assistive technology.

Run `make release-check` to check the tree for references to removed extensions.

CI also checks that the generated IPC wire encoders match their models. After changing IPC models, shared wire values in `PomniAutomation`, or the generator, run `python3 Scripts/generate_ipc_wire.py --check`. If it reports stale files, run `python3 Scripts/generate_ipc_wire.py`, review the generated diff, and rerun the check.

For website changes, follow the [website development guide](website/README.md). From `website/`, run `npm ci`, `npm run check`, `npm test` and `npm run build`. Documentation-only changes need no app build or Swift tests.

### What runs on GitHub

**Pomni CI** runs on pull requests and pushes to `pomni`, `main` or a branch ending in `-release`. Changes confined to `docs/`, `website/` and root Markdown files skip this workflow. On a first contribution from a fork, a maintainer may need to [approve the workflow run](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/approve-runs-from-forks). This is separate from reviewing the change.

**Website** runs on pull requests and pushes to `main` that touch `website/`, `.do/app.yaml` or `.github/workflows/website.yml`. It installs dependencies, type-checks the site and builds it. Run `npm test` locally for the demo and documentation tests.

In **Pomni CI**, **Changes** selects the Swift test groups. **Tooling** checks pinned downloads, the flake, formatting, lint, generated IPC files, the native configuration check and development tools. **Verify** builds the app.

| Change | Swift test coverage |
| --- | --- |
| PR limited to Python files directly under `Scripts/`, files under `Tests/DevToolingTests/` and optional documentation | The Swift groups are skipped. The aggregate **Tests** check still runs and verifies the skip. |
| PR whose remaining changes after those exclusions are Swift files directly in `Tests/PomniTests/` | **Tests (selected N)** runs the affected suites. The planner falls back to the full suite if it cannot safely determine coverage or selects more than half the suites. |
| Other PRs, pushes that trigger CI and manual runs | Four shards run the full suite on macOS 27. |

When Swift tests are selected, **Verify** builds and uploads one shared test bundle and separately compiles the opt-in live checks. The shards reuse that bundle with `swift test --skip-build`. The aggregate **Tests** check requires **Changes**, **Verify** and all selected groups to pass.

#### Maintaining the test plan

- `Scripts/ci_test_plan.py` uses timings in `Scripts/ci-suite-seconds.json`. When shard times drift, run `gh run view <run-id> --log | python3 Scripts/ci_test_plan.py seconds`. This updates measured suites and preserves timings for suites the run did not reach.
- In the full plan, the last shard runs every suite the other shards did not select. Add suites that require Fish or Nushell to `SHELL_SUITES` so their shard installs both shells. See the [architecture notes](website/src/content/docs/developers/architecture.md) for the reduced glass-rendering grid.
- **Cache dependencies** saves `.build/ci` on `pomni` and `main`. PRs only read that cache. `Scripts/restore-mtimes.py` restores source timestamps from Git and marks files changed since the cached commit for rebuilding. If Clang hits the precompiled-module write assertion after a restore, CI discards the restored Swift Build scratch directory and retries once.

## Troubleshooting

Start with `make doctor` and the first error reported by the failing command.

- **Wrong Swift version:** from the repository directory, run `swiftly install` and check `swift --version` against `.swift-version`. Ensure swiftly's `bin` directory is on `PATH`. Use `make doctor` to check the Swift toolchain and selected Xcode installation separately.
- **Missing dependencies:** run `make setup`. If an existing GhosttyKit fails its checksum, move your custom framework aside before running setup again; the helper will not replace it for you.
- **Permissions requested again:** check the signing identity with `make doctor`, rebuild with the same valid certificate, and grant Dev's permissions again when prompted. Stable and Dev permissions are separate.
- **Switching stops because Pomni is still running:** quit that copy from its menu, then retry. The helper does not force-kill it or install over a running copy.
- **Normal app not found:** install the release or supply `POMNI_RELEASE_APP` as shown above.

## Pull Request Expectations

- Start with a draft. Click **Ready for review** after your last planned push. During review, push only requested fixes or return the PR to draft first.
- Keep changes focused. Explain the current problem and why your approach solves it; refactors need a concrete reason.
- Separate manual observations from automated results. List any checks you could not run and why. Add screenshots, recordings, or CLI examples when useful.
- Update documentation when behavior, configuration, workflows, or interfaces change.
- Create your change branch from `pomni` and target `pomni`. There is no permanent `develop` branch.
- Contributor PRs are normally integrated with merge commits so their commit history and authorship remain intact. You do not need to squash or perfect your history before asking for review.

The default branch is `pomni`. The original `main` branch is kept separately for upstream work.

### Releases

Build the Dev app with `nix run .#package`. The inherited signed-release workflows refer to upstream signing identities, reviewers and branch policies. They are not set up for Pomni releases.

## Trace Files

For bug reports, open **Settings → Troubleshooting**, click **Start Recording**, reproduce the bug, then click **Stop & Save Recording**. In **Saved Diagnostics**, choose **Review Summary…** next to the recording. Check the text before choosing **Copy Summary** or **Save Summary…**.

Keep the original `.log` private. It can include window titles, app names, paths, settings, launcher commands and arguments. A problem summary shows versions, counts and health information from the start of the recording. Starting a new problem recording replaces the previous one.

With IPC enabled, captures can also be scripted using the CLI: `capture start trace`, `capture stop`, and `capture status`.

If you are unsure about something, open an issue or ask in your pull request. Questions and early feedback are welcome.
