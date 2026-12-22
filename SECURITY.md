# Security and privacy

Macaw holds powerful permissions: it hears your microphone, sees keyboard events
and pastes into other apps. This page says how it keeps those safe, and what it can't
protect against. Macaw is provided as is, without warranty (see [LICENSE](LICENSE)).

## What is protected

- **Your speech.** Audio is recorded into memory, transcribed on your Mac and
  dropped when the dictation ends. It is never written to disk or sent anywhere.
- **Your dictations.** Text is pasted, kept in the menu's Recent list in memory only (by
  default the last 5, for an hour; see the settings), and never logged or written to disk.
- **Macaw's permissions.** Nothing else on your Mac should be able to use Microphone,
  Accessibility or Input Monitoring through Macaw.
- **The apps you paste into.** A transcript can't carry control characters, terminal
  escape sequences or line breaks that would make an app do something.

## How

### The app

- **One signed binary, hardened runtime.** Library injection, `DYLD_*` variables and
  debugger attachment are refused, so other code can't run inside Macaw and borrow its
  permissions. Its only entitlement is microphone input. `scripts/build.sh` checks
  both after signing.
- **Settings are data.** `config.json` holds numbers, booleans and a few words, each
  validated and clamped (property-tested with random input). Nothing in it can run code
  or turn off a check.
- **Private files.** Its folders are `0700` and its logs `0600`, created without
  following symlinks.

### The speech engine

- **Pinned downloads.** `scripts/setup-engine.sh` downloads uv at a fixed version
  and checks its SHA-256. It installs Python packages only from
  `scripts/engine-requirements.lock`, where every version and file hash is pinned
  (`--require-hashes`, wheels only, so no package code runs while installing). The
  model is downloaded at a fixed Hugging Face revision. cohere-metal is pinned to one
  commit in `Package.swift` (a test checks `Package.resolved` agrees).
- **The optional 132 MB model** (`scripts/build-compact-model.sh`) is built on your Mac
  with the pinned cohere-metal's own tools, run from a copy of its checkout. The
  LibriSpeech recordings it calibrates on are checked against pinned sizes and MD5s
  before they're unpacked. It also fetches the model's `tokenizer.json` from Hugging Face.
- **Offline at runtime.** After setup, nothing Macaw does uses the network.
- **The Python helper is isolated** (macOS 15, or as a fallback). It runs as a
  separate process:
  - **with its own privacy identity:** started with responsibility disclaimed, so macOS
    doesn't let it use Macaw's Microphone, Accessibility or Input Monitoring grants. It
    gets audio over a pipe and needs none of them.
  - **in a sandbox:** no network at all, and writes only to its temporary folders.
  - **with nothing inherited** but stdin, stdout and stderr.
  - **under a watchdog:** a helper that hangs is killed and restarted.

  Its requests are length-checked and validated, and audio is cleaned of NaN and
  out-of-range values. Both sides of the protocol are property-tested with random and
  malformed input.

  Macaw refuses to run the helper's Python if anything in its environment is writable
  by other users. `macaw selftest` checks the isolation on your Mac.
- **The Metal engine** (macOS 26+) runs inside Macaw. Its GPU kernels are compiled from
  source files in Macaw's build folder. Their SHA-256 hashes are recorded in the signed
  app at build time and checked before every load.
- **A self-test** on a known sentence runs whenever an engine loads. An engine that
  gets it badly wrong isn't used if another one works.

### Pasting

- The transcript is sanitized:
  - removed: C0/C1 control characters (including ESC, which could end a terminal's
    bracketed paste), bidirectional overrides, invisible tag characters and BOMs;
  - **line breaks become spaces**, so a dictation can never press Return in a terminal;
  - the size is capped.
- Nothing is pasted into password fields.
- The clipboard: the text is put on it **for this Mac only** (no Universal Clipboard) and
  marked *concealed* and *transient*, so clipboard managers skip it. It is served
  lazily, so Macaw knows when your app has read it, and then puts back what you had
  copied. A previous clipboard that was itself concealed (say, a password) is cleared,
  never restored.
- A recording is cancelled when the screen locks, the Mac sleeps or you switch users.

### Logs

`~/Library/Logs/macaw/` records states, timings, lengths and reasons. It never holds
dictated text or keystrokes. The one exception is the self-test: if an engine gets the
built-in test sentence wrong, what it heard is logged. `scripts/smoke-test.sh` checks
the logs for dictated words.

## What it can't protect against

- **Software already running as you.** It can read your files, replace the Python
  environment's packages, or change Macaw's build folder. The checks above catch
  careless changes, and the helper's isolation keeps tampered packages away from the
  microphone and the network. But Macaw is not a defense against malware you already
  have.
- **Interfaces Apple doesn't document for apps.** The helper's isolation uses
  `sandbox-exec` and a private process-spawning option (the ones Chromium and terminal
  apps use). If a future macOS removes either, the helper still runs, without that
  protection: availability over isolation. `macaw doctor` and `macaw selftest` show
  which protections are active.
- **The local signing identity** (`scripts/signing-identity.sh`). Code you approve the
  key for becomes "Macaw" to macOS, permissions included. If a keychain prompt asks to
  use "macaw local signing" when you aren't running `install.sh`, click **Deny**.
- **Apps with Accessibility or Screen Recording** can read the dictation window, like
  any window.
- **Clipboard pollers.** During a paste, the dictation is on the general pasteboard
  for a moment. An app that polls the clipboard and ignores the concealed and transient
  markers could read it then.
- **Unnotarized builds.** You build Macaw from source you can read; it isn't notarized
  by Apple.
- **Third parties.** cohere-metal, PyTorch, transformers and the model come from
  their authors. Pinning makes sure you get the reviewed versions; it doesn't make those
  versions correct.

## Permissions

| Permission | Why | Needed? |
| --- | --- | --- |
| Microphone | record while you dictate | yes |
| Accessibility | paste (⌘V), skip password fields, find your screen, hold back Esc while you dictate | yes |
| Input Monitoring | see the fn double tap (listen-only) | only for fn; the keyboard shortcut doesn't need it |

To take a permission away from any app, quit the app first (`uninstall.sh` does this
for Macaw). Never revoke Accessibility from an app while its keyboard listener runs.

## Verifying

```bash
swift test                     # includes property tests of every parser and state machine
scripts/smoke-test.sh          # build, signature, entitlements, kernel hashes, engine self-test,
                               # helper isolation and malformed input, accuracy, log privacy
scripts/smoke-test.sh --installed   # the same against your installed app and running agent
```

## Reporting a vulnerability

Please use GitHub's **private vulnerability reporting** (Security tab › Report a
vulnerability) rather than a public issue. This is a side project, so responses are
best effort.
