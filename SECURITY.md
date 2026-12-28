# Security policy

hexwerk is built to open untrusted and malicious files. Bugs that let a crafted
input file, Kaitai Struct schema (`.ksy`), YARA
rule or script crash the app, hang it, exhaust memory, corrupt the edited file,
escape the scripting sandbox or attack the terminal are security issues.

## Reporting a vulnerability

Please **do not open a public issue.** Report privately via GitHub:
**Security → Report a vulnerability** in this repository
(private vulnerability reporting).

Include the affected version or commit, a minimal reproducer (input file or
schema), and the observed behavior. You will get an answer within 14 days.
Fixes are developed in a private advisory and published together with the
advisory once a release is available. Reporters are credited unless they
prefer otherwise.

## Supported versions

Only the latest release and `main` receive security fixes.

## Sandboxing

Everything that interprets file content with a large or C/Rust attack surface
runs in a separate, sandboxed process: Kaitai Struct parsing (including
loading `.ksy` files), YARA-X compiling and scanning, JavaScript scripts and
libmagic's file type detection. A crash or hang there ends that process
only; the request fails with a message and the time limits of the request
plus a grace period apply.

- **App:** an XPC service inside the app bundle
  (`Contents/XPCServices/de.schreck-thomas.hexwerk.Parser.xpc`, entitlements
  `Resources/Parser.entitlements`) runs in the App Sandbox with no network
  and no file access. The app passes the document as an open descriptor,
  `magic.mgc` as another one, rule files and scripts as text, and answers the
  helper's requests for `.ksy` files itself (regular `.ksy` files only).
  The App Sandbox alone still lets a process fork and start system
  programs, read other processes' paths, BSD info and arguments
  (`proc_pidpath`, `proc_pidinfo`, `KERN_PROCARGS2`), list all processes
  through `kern.proc` sysctls, read IOKit properties such as the serial
  number, look up mach services (pasteboard, window server, preferences,
  ...), connect to the syslog socket and read `/Applications`, `/Volumes`,
  the network configuration and `/etc/hosts`; the entitlements deny all of
  that on top (`temporary-exception.sbpl`). The pid list
  (`proc_listallpids`) and other processes' resource usage are denied by
  the App Sandbox itself. Since `com.apple.logd` cannot be looked up
  either, `os_log` output of the helper is probably lost (it logs nothing
  of its own). `XPCSandboxTests` probe the signed service from inside: no
  files outside its container, no sockets, no fork or exec, no signals to
  the app, none of the process information above, no IOKit properties, no
  mach services, and parsing, YARA-X, scripts and libmagic still work. They need `make sandbox-probes`, which
  builds a test-only twin of the service (the same code and entitlements
  with the probes exported, `Sources/HexwerkParserProbes`) below `.build`;
  the service in the app does not export the probes
  (`HelperProbeExportTests`), and without the bundle the tests are skipped.
- **CLI:** `parse`, `yara`, `type` and `script` start the `hexwerk`
  executable again as a child process. Before it reads anything, the child
  enters a sandbox profile of its own (`sandbox_init`, see
  `Sources/HexwerkHelper/Sandbox.swift`) with `(deny default)`. Allowed are
  reading sysctl values (wasmtime needs the page size), except the
  `kern.proc*` names (process lists, other processes' arguments and
  environment), and reading ICU's Unicode data (JavaScriptCore). Because
  `deny default` leaves some process and hardware information readable,
  `process-info*` (e.g. `proc_pidpath`/`proc_pidinfo` of other processes)
  and `iokit-get-properties` (e.g. the serial number) are denied
  explicitly. The child inherits only the document and `magic.mgc` as open
  descriptors and two pipes; it has no environment, no network, no mach
  services, cannot fork, start programs or signal other processes, and
  cannot open, create or list files. For `yara` only, it may read and write
  one fresh folder that the parent creates in the temp folder and deletes
  afterwards (the rule files are written there so `include` works, absolute
  includes included); it may read the metadata of the folders above it.
  Rule files and scripts are read by the parent, `.ksy` files are answered
  over the pipe as in the app, and the results come back in the same binary
  formats the app's helper uses, so the output is unchanged. Edits made by a
  script are applied and saved (`--write`) by the parent. Bookmarks and
  highlights a script sets (`hw.bookmark`, `hw.highlight`) are checked by the
  app and the CLI alike: at most 10,000 per run, names of at most 256 bytes,
  known colors only, non-empty ranges inside the document as it is after the
  run; anything else rejects the whole reply. The parent bounds
  every read and write on the pipes by the time limit (a child that floods
  requests or stops reading is killed), accepts at most 1 GiB per answer
  (64 KiB for a file request) and allocates as data arrives; the child exits
  when the parent goes away, so a killed CLI leaves no script or scan
  running. YARA rules get a compile budget of 10 minutes before the scan's
  own limit starts (compiling had no limit in-process). `SandboxTests` probe
  all of this from inside the child, with stand-in hostile children for the
  parent's side.
- What stays in the app and CLI processes is plain, bounds-checked Swift:
  hex view, search, signatures and embedded-file search, strings, hashes,
  diff, inspector, Intel HEX/S-Record import, image view.
- JIT: YARA-X (wasmtime) and JavaScriptCore need the JIT entitlements of the
  Hardened Runtime (see below); the sandbox profiles do not widen them.

### Known gaps

- The CLI's sandbox profile is applied with `sandbox_init`, a deprecated
  (but still used, e.g. by Chromium) API; Apple documents no supported
  replacement for command line tools without a bundle.
- Reading sysctl values in general stays allowed (wasmtime needs some; the
  exact set is not documented), so the child can read system information
  such as the OS version, CPU model and boot time, but not process lists or
  other processes' arguments.
- The app's helper runs in the App Sandbox, which is wider than the CLI's
  profile in what remains: it can read other system locations such as
  `/etc` and `/Library` (not the user's files; `/Users` cannot be denied
  as a whole because the container lives there), read sysctl values and
  look up `com.apple.coreservices.launchservicesd` and
  `com.apple.lsd.mapdb`, which a `temporary-exception.sbpl` deny does not
  reach, not even by name. A second `sandbox_init`
  inside the helper on top of the App Sandbox is refused (EPERM), so the
  CLI's profile cannot be applied there. `XPCSandboxTests` run only after
  `make sandbox-probes`, not in CI.
- `yara --timeout N` limits the scan only. Compiling the rules has a
  budget of its own of 10 minutes (it had no limit in-process), so hostile
  or very large rule files can keep `yara` busy for up to about 10 minutes
  before it gives up.
- Signed builds (Hardened Runtime): JavaScriptCore's execution time limit
  does not fire for scripts that loop without calling into hexwerk, so the
  CLI kills such a script only at its time limit plus 15 s grace (exit 3,
  "did not answer in time"); before the CLI sandbox it ran forever.

## How hexwerk is tested

- **Unit and regression tests** (`swift test`, every pull request): every
  hostile-input bug that gets fixed gets a test with its reproducer.
- **Fuzz tests** (`Tests/HexwerkCoreTests/FuzzTests.swift`): seeded,
  mutation-based tests for `.ksy` loading, Kaitai expressions, Kaitai parsing
  of mutated files, Intel HEX/S-Record import, data inspector input, script
  API arguments and file signature detection. A thrown error is fine; a
  crash or hang fails and prints the seed that reproduces it. Every
  `swift test` runs a few seconds of them; the nightly `Fuzz` workflow runs
  them much longer, also under Address Sanitizer. Locally:
  `HEXWERK_FUZZ_SCALE=100 HEXWERK_FUZZ_SEED=random swift test --filter FuzzTests`.
  (Apple's toolchains ship no libFuzzer runtime, so these are plain Swift
  Testing tests rather than libFuzzer targets.)
- **Address Sanitizer** (`Sanitizers` workflow, pull requests and weekly):
  the whole test suite under `swift test --sanitize=address` (except one
  test that checks the stack budget of a 512 KiB thread, which ASan's larger
  stack frames exceed; it runs in the normal CI job).
- **CodeQL** code scanning for Swift (`CodeQL` workflow, pull requests,
  `main` and weekly).

## Known issues

Hostile-input robustness problems found before the first public release are
tracked in public issues labeled `type: security`.

## Supply chain

- **Dependencies:** Dependabot alerts and security updates are on; weekly
  update PRs for GitHub Actions and Swift packages go through CI.
- **Pinned actions:** workflows reference actions by commit SHA and check out
  without persisted credentials.
- **Statically linked code:** CI and release builds compile YARA-X from
  source at exactly the version in `THIRD_PARTY_NOTICES.md`
  (`scripts/build-yara-x.sh`), independent of the Homebrew bottle on the
  runner; `scripts/check-dependency-versions.sh` refuses a mismatch. The
  release tag must still be the commit in `security/yara-x-commit`, and the
  build and audit tools (`cargo-c`, `cargo-audit`) are installed at fixed
  versions. Dependabot does not cover these; they are updated by hand.
- **Crate overrides:** when a YARA-X release still locks a crate with a known
  vulnerability, `security/crate-overrides.txt` raises it to the fixed
  version (`scripts/yara-x-checkout.sh`, used by the build, the audit, the
  SBOM and the notices). The resulting `Cargo.lock` must match the hash in
  `security/yara-x-cargo-lock.sha256`, and builds are stamped with it, so the
  shipped library, the audit, the SBOM and the notices always describe the
  same crates. An override that YARA-X has caught up with is an error.
- **RustSec audit:** `scripts/audit-yara-x.py` checks the crates YARA-X links
  into hexwerk weekly and before every release. Accepted advisories are
  listed with their reason in `security/audit-ignore.txt`.
- **Updates** (Sparkle): the app reads the appcast of the latest release and
  installs an update only after asking. Both are signed with an EdDSA key
  whose public half is in `Info.plist`. The app never accepts an unsigned
  appcast (`SURequireSignedFeed` with `SUSignedFeedFailureExpirationInterval`
  0; the default accepts one after 20 days of failures, and then an update on
  its code signature alone), the appcast must name this app
  (`SURequireFeedBundleIdentifier`; the EdDSA key is shared with lesewerk and
  Fernwerk), and the update is checked before it is unpacked
  (`SUVerifyUpdateBeforeExtraction`). This is the only network access in
  hexwerk, and it lives in `Sparkle.framework`: hexwerk's own code uses no
  networking API (`NoNetworkTests`).
- **Signing:** releases are signed with the Developer ID of Thomas Schreck
  (team BZ2FAUGS9B) with a secure timestamp and notarized by Apple (app, CLI
  and DMG; `scripts/notarize.sh`). The certificate and the notary API key
  live only in the release workflow's secrets and a keychain it deletes
  afterwards.
- **Hardened Runtime:** release builds have no exception in the app itself.
  Local ad-hoc builds turn off library validation
  (`Resources/app.entitlements`), because ad-hoc signed code has no Team ID
  and could not load the embedded `Sparkle.framework` otherwise. The parser helper adds only its sandbox and JIT entitlements;
  the CLI, whose sandboxed child process (the same signed binary) runs YARA-X
  and JavaScriptCore, gets exactly the two JIT entitlements in
  `Resources/cli.entitlements`. Builds run on a fixed
  runner (`macos-26`) so the minimum macOS version cannot change silently.
- **Releases:** only the maintainer can create `v*` tags (repository
  ruleset). The release job runs in the GitHub environment `release`, which
  only `v*` tags may use and which the maintainer approves for every run.
  Release artifacts carry build provenance attestations, also attached to
  each release as `hexwerk-<version>.intoto.jsonl`:

  ```sh
  gh attestation verify hexwerk-<version>.dmg -R thomas-schreck/hexwerk
  ```
- **SBOM:** every release ships `hexwerk-<version>.spdx.json`, an SPDX 2.3
  SBOM generated by `scripts/sbom.py` (`make sbom VERSION=…`): the Swift
  packages, libmagic, YARA-X and every Rust crate it links, with versions,
  licenses, package URLs and Cargo.lock checksums. It is listed in
  `SHA256SUMS` and attested for the DMG, ZIP and CLI tarball:

  ```sh
  gh attestation verify hexwerk-<version>.dmg -R thomas-schreck/hexwerk \
    --predicate-type https://spdx.dev/Document/v2.3
  ```
- **OpenSSF Scorecard:** `.github/workflows/scorecard.yml` scores the
  repository's supply-chain practices weekly and on every push to `main`;
  results are on [scorecard.dev](https://scorecard.dev/viewer/?uri=github.com/thomas-schreck/hexwerk)
  and in code scanning.
