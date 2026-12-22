# Architecture

How Macaw works, where things are, and what a macOS or upstream update could break.

```
control+. / fn fn ─► agent ─► microphone (AVAudioEngine, 16 kHz mono, in memory)
                        │
                        ├─► live text: re-transcribe the unsettled tail about once a second ─► window
                        │
                        └─► on stop: transcribe what's left ─► sanitize ─► paste (⌘V), restore clipboard
                                         │
                 engine: cohere-metal in process (macOS 26+)
                      or the Python helper: PyTorch on the GPU, sandboxed (macOS 15, fallback)
```

One binary, `Macaw.app/Contents/MacOS/macaw`, with several roles: the menu-bar agent
(no arguments, started at login by a LaunchAgent), `doctor`, `selftest`, `transcribe`
and `version`.

## Source map

`Sources/DictateCore/`: pure logic, no AppKit, unit- and property-tested.

| File | What |
| --- | --- |
| `DictationMachine.swift` | the dictation state machine: events in, commands out (idle → recording → finishing → delivering) |
| `FnTapDetector.swift` | recognizes a clean double tap of fn |
| `Segmenter.swift` | where to cut a long recording (at pauses), and joining the pieces |
| `TextSanitizer.swift` | what may be pasted: no controls, bidi tricks or line breaks |
| `SidecarWire.swift` | the Python helper's protocol |
| `HelperSandbox.swift` | the helper's sandbox profile |
| `EngineChoice.swift` | which engine to use on this Mac |
| `SelfTest.swift` | scoring an engine on the known test sentence |
| `RecentClips.swift` | the menu's recent dictations (memory only) |
| `Config.swift` | settings: parsed, validated, clamped |
| `Paths.swift`, `Product.swift` | file locations (from the password database, not `$HOME`), name and version |

`Sources/macaw/`: the app.

| File | What |
| --- | --- |
| `Agent/Agent.swift` | the menu-bar agent: wires everything, runs the machine's commands |
| `Agent/LiveTranscriber.swift` | live text and the final transcription |
| `Agent/Recorder.swift` | the microphone, converted to 16 kHz mono |
| `Agent/HUD.swift`, `Agent/StatusMenu.swift`, `Agent/ParrotGlyph.swift` | the dictation window, the menu and its parrot icon |
| `Agent/EventTap.swift`, `Agent/HotKey.swift`, `Agent/EscapeGuard.swift` | fn, the shortcut, Esc |
| `Agent/ShortcutWindow.swift`, `DictateCore/Shortcut.swift` | Change Shortcut…: picking, checking and saving the shortcut |
| `Agent/Paster.swift`, `Agent/Keyboard.swift`, `Agent/Focus.swift` | pasting without losing the clipboard |
| `Engine/SpeechEngine.swift` | the engines, choosing and self-testing them, `EngineHost` (one serial queue) |
| `Engine/HelperProcess.swift` | starting the Python helper isolated (sandbox, own privacy identity, no inherited files) |
| `Doctor.swift`, `SelfTest.swift`, `Transcribe.swift` | the CLI roles |

`Resources/macaw-engine.py` is the Python helper. `scripts/` has `build.sh`,
`setup-engine.sh`, `build-compact-model.sh` (optional), `smoke-test.sh` and `signing-identity.sh`.

## Engines

| Engine | When | How |
| --- | --- | --- |
| `compact` | `"model": "compact"`, macOS 26+, 132 MB model built | cohere-metal's `CompactEngine`, in process: the same kernels, 2- and 3-bit trellis-coded weights |
| `metal` | macOS 26+, model exported | cohere-metal's `Engine`, in process: hand-written Metal 4 kernels |
| `python` | macOS 15+, or if Metal fails | `transformers`' implementation on MPS (bf16), in a helper process |

`engine: "auto"` tries Metal, then Python. `"model": "compact"` only ever adds the
compact engine in front of that list (never with `engine: "python"`), so when it can't
load or fails its self-test the fallback is exactly what the standard model would use; a
property test checks this. Each engine transcribes a known sentence when
it loads (`Resources/selftest.wav`, made by `say` at build time). An engine that gets it
badly wrong is passed over if another works. On M1/M2 with macOS 26, where cohere-metal
is untested, this means Macaw falls back to Python instead of pasting garbage.

**Where things come from.** `scripts/setup-engine.sh` builds a Python 3.12 environment
from `scripts/engine-requirements.lock` (hash-pinned) with a pinned uv. It downloads
the model at a pinned revision into the Hugging Face cache, and runs cohere-metal's
`export.py`, which writes `~/.cache/cohere-metal/nano`. The Python engine reads the
original checkpoint; the Metal engine reads the export.

**cohere-metal's kernels.** cohere-metal compiles its kernels at runtime from `.metal`
source files. It finds them through SwiftPM's `Bundle.module`, which looks next to the
app (code signing forbids that) or in the folder the build ran in. So `build.sh` builds
in `~/Library/Application Support/macaw/build`, which outlives the checkout, and
records the files' SHA-256 in Info.plist. `MetalSpeechEngine.kernelProblem()` checks
them before every load, because `Bundle.module` calls `fatalError` if they're missing.

**The Python helper** speaks a small protocol over pipes (`SidecarWire`): a
length-prefixed JSON header plus float32 samples in, one JSON line out. A malformed
request gets an error and the helper exits. It runs:
- offline (`HF_HUB_OFFLINE`), with `python -I` and a minimal environment;
- under `sandbox-exec` (no network, writes only to its temp folders);
- spawned with responsibility disclaimed, so it holds none of Macaw's TCC permissions;
- with only stdin, stdout and stderr open.

A watchdog kills it if a request takes far too long. `EngineHost` reloads it if it dies
(at most 3 times in 10 minutes). It exits on EOF, so it can't outlive Macaw.

## Live text

The model transcribes whole clips (up to ~35 s); it has no streaming mode.
`LiveTranscriber`:

- **Each tick** (`previewInterval`, 1 s): re-transcribes the unsettled tail of the
  recording and shows it dimmed.
- **Settling:** once the tail passes 18 s, `Segmenter` finds the quietest 100 ms
  between 18 and 28 s. The piece before it is transcribed once and settled (white).
  After that, only the audio after it is redone, so every update stays short.
- **On stop:** only the last piece (≤ 28 s) is left, so the final text comes a moment
  after you stop (about 0.3–0.7 s on an M1 Max with the Python engine).

Every dictation has a number, and results carry it. A late result from a cancelled
dictation is dropped.

## Files at runtime

| Path | What |
| --- | --- |
| `~/Applications/Macaw.app` | the app (signed, hardened runtime) |
| `~/Library/LaunchAgents/com.github.richpauloo.macaw.plist` | starts it at login |
| `~/Library/Application Support/macaw/` (`0700`) | `config.json`, the lock file, `engine/` (uv, venv), `build/` (release build, Metal kernels) |
| `~/Library/Logs/macaw/` (`0600` files) | `agent.log`, `engine.log`, `transcribe.log`, `selftest.log`: no dictated text |
| `~/.cache/huggingface/hub/models--CohereLabs--cohere-transcribe-2.0-nano` | the original model (Python engine) |
| `~/.cache/cohere-metal/nano` | the exported model (Metal engine) |
| `~/.cache/cohere-metal/nano-compact`, `nano-tiny` | optional: the 200 MB and 132 MB models (`scripts/build-compact-model.sh`; `nano-tiny` is the one used) |
| `~/.cache/librispeech` | optional: the calibration speech that script downloads (`--clean` deletes it) |

## What an update could break

The parts most likely to need fixing after a macOS, chip or upstream change, roughly
most likely first:

1. **cohere-metal on new chips or macOS versions.** It's tuned and tested on M3–M5
   and macOS 26/27 by its author, not by us. Failures should fall back to Python (load
   error or a failed self-test). Check with `macaw selftest --engine metal`.
2. **The fn key.** Apple has changed what the Globe key does before; the double tap
   needs "Press 🌐 key to: Do Nothing". Control+period doesn't depend on it.
3. **Private interfaces used for the helper's isolation:** `sandbox-exec` (deprecated
   for years, still shipped) and `responsibility_spawnattrs_setdisclaim`. If one
   disappears, the helper still runs without it; `selftest` reports it.
4. **Permissions (TCC).** New macOS versions sometimes re-ask or change how event taps
   are allowed. `doctor` shows what's granted.
5. **Carbon hotkeys** (`RegisterEventHotKey`, for the shortcut): deprecated, but used
   by most hotkey apps and still working.
6. **Python packages.** Pinned, so nothing changes until someone relocks. PyTorch wheels
   for macOS on Apple Silicon have been reliable. A future macOS could need a newer
   PyTorch: `setup-engine.sh --relock` after editing `engine-requirements.in`.
7. **Building.** cohere-metal needs the macOS 26 SDK (Xcode 26 or CLT 26) to compile.

## Release process

1. `scripts/smoke-test.sh`, then `./install.sh` and `scripts/smoke-test.sh --installed`,
   then the manual checks in [CONTRIBUTING.md](../CONTRIBUTING.md#testing).
2. Bump `Product.version` in `Sources/DictateCore/Product.swift`.
3. Commit, tag `vX.Y.Z`, push with the tag.

## Regenerating the icon and the screenshot

```bash
swift scripts/make-icon.swift /tmp/icon
iconutil -c icns /tmp/icon/AppIcon.iconset -o Resources/AppIcon.icns
cp /tmp/icon/AppIcon.iconset/icon_256x256.png docs/icon.png

swift build && .build/debug/macaw hud-preview /tmp/hud.png         # the dictation window
.build/debug/macaw shortcut-preview /tmp/shortcut.png    # the Change Shortcut… window
```
