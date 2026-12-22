# Contributing

Thanks for looking! Macaw is a side project: issues and pull requests are welcome,
and reviewed when there's time. Small, focused PRs land fastest.

Good first contributions:
- **Test reports** from Macs we haven't tried (macOS 26+, M2–M5). Open an issue with
  the output of `scripts/smoke-test.sh --installed`.
- **Fixes** for anything a macOS update broke (see the fragility list in
  [docs/architecture.md](docs/architecture.md#what-an-update-could-break)).
- **Features** that fit a small dictation tool: more languages in the menu, a
  push-to-talk mode, a better window. For anything bigger, open an issue first.

## Building

You need Apple Silicon, macOS 15+, and Xcode 26+ or the Command Line Tools 26+ (the
macOS 26 SDK: cohere-metal uses Metal 4).

```bash
scripts/setup-engine.sh      # once: the Python engine and the model (~2.5 GB download)
swift build                  # debug build: .build/debug/macaw
swift test                   # unit and property tests (no model needed, a few seconds)
./install.sh                 # build, install to ~/Applications and start the real app
```

Quick loops that don't need the menu-bar app or a microphone:

```bash
say -o /tmp/hi.wav --data-format=LEI16@16000 "Hello from my Mac"
.build/debug/macaw transcribe /tmp/hi.wav            # one file through the engine
.build/debug/macaw transcribe /tmp/hi.wav --live     # the live-text path, in real time
.build/debug/macaw hud-preview /tmp/hud.png          # render the dictation window (debug builds)
```

## Testing

| Command | What it covers | Time |
| --- | --- | --- |
| `swift test` | the state machine, Fn detection, segmenting, settings, sanitizing, the helper protocol; property tests on all of them | seconds |
| `…/engine/venv/bin/python -I Tests/engine/test_engine_protocol.py` | the Python helper's request parsing, with random and malformed input | seconds |
| `scripts/smoke-test.sh` | everything above, plus: build and signature, engine self-tests, helper isolation, transcription accuracy and live text on spoken clips, no dictated text in the logs | a few minutes |
| `scripts/smoke-test.sh --installed` | the same against your installed app, plus its running agent (helper isolation, recovery after the helper is killed) | a few minutes |

Property tests run 300 random cases per property (500 in Python) from a fixed seed, so
they're repeatable. A failure names its case. `MACAW_PROPERTY_SEED=<n>` tries another
seed, `MACAW_PROPERTY_RUNS=<n>` runs more cases.

**By hand, after anything that touches the app** (the smoke test can't press keys for
you): install, then dictate into a text field with the shortcut and with the fn double
tap, cancel one with Esc, copy one from Recent, dictate into a terminal, and change the
shortcut (menu › Change Shortcut…) and use the new one.

## Ground rules

These keep Macaw safe to run with its permissions. PRs that break them won't be merged:

1. **Never log, print or store dictated text.** Log states, lengths and reasons.
2. **Nothing new on the network.** After setup, Macaw is offline. New downloads in
   `setup-engine.sh` must be pinned to a version and a checksum.
3. **Pinned dependencies.** Moving cohere-metal's commit, the model revision, uv, or
   `scripts/engine-requirements.lock` (`setup-engine.sh --relock`) is its own PR, with a
   note on what you reviewed.
4. **Pure logic in `DictateCore`**, with tests. Parsers and state machines get property
   tests.
5. Read [SECURITY.md](SECURITY.md) before changing permissions, the helper process,
   pasting or signing.

## Where things are

- `Sources/DictateCore/`: pure logic, no AppKit, fully tested.
- `Sources/macaw/`: the app: agent, engines, recorder, dictation window, menu, CLI roles.
- `Resources/macaw-engine.py`: the Python helper.
- `scripts/`: build, setup, smoke test, signing identity.
- [docs/architecture.md](docs/architecture.md): how it fits together.

## Pull requests

- Describe what changed and how you tested it (paste the smoke test summary).
- Keep the style of the surrounding code; comments say *why*.
- By contributing you agree your work is released under the [MIT License](LICENSE).
