# Macaw guide

Everything beyond the [README](../README.md): using it, settings, questions and
troubleshooting.

- [Using it](#using-it)
- [Settings](#settings)
- [Keeping permissions across updates](#keeping-permissions-across-updates)
- [FAQ](#faq)
- [Troubleshooting](#troubleshooting)

## Using it

| Do this | What happens |
| --- | --- |
| <kbd>control</kbd> <kbd>.</kbd> or double-tap <kbd>fn</kbd> | Start dictating. A window at the bottom of the screen shows your words as you speak; your cursor stays where it is. |
| The same again | Stop and paste where your cursor is. |
| <kbd>esc</kbd> | Cancel; nothing is pasted. The Esc goes to the dictation only, not to your app. |

- **Live text:** settled words are white; the last few, still being worked out, are
  dimmer and may change. Updates come about once a second.
- **Your clipboard is preserved.** The text is pasted, then whatever you had copied comes
  back. If nothing could take the paste (no text field), the dictation stays on the
  clipboard so you can paste it yourself.
- **Long dictations** are fine (up to 15 minutes by default). They're split at
  pauses while you speak, so the final text still arrives a moment after you stop.
- **Menu-bar icon:** a little parrot. It turns scarlet while you dictate, fades while
  the model loads or transcribes, and gets a **!** when something needs attention (a
  slash means a permission is missing). Its menu has your **Recent** dictations (click
  to copy), **Change Shortcut…**, the engine in use, **Reload Speech Engine**, the
  settings file and the log. (The orange microphone that appears next to it while you
  dictate is macOS's own privacy indicator; every app that records gets one.)
- **One line:** line breaks become spaces when pasting, so a dictation can't press
  Return in a terminal or chat app.

## Settings

**Open Settings File** in the menu creates
`~/Library/Application Support/macaw/config.json`. Every key is optional, and bad values
fall back to the default (the log says which).

| Key | Default | Meaning |
| --- | --- | --- |
| `language` | `"en"` | `"auto"` to detect, or one of `ar de el en es fr it ja ko nl pl pt vi zh` |
| `mode` | `"clean"` | `"clean"`: punctuated, without "um"s. `"verbatim"`: every word as spoken |
| `previewInterval` | `1.0` | seconds between live-text updates (0 = no live text; minimum 0.3) |
| `shortcut` | `{"key": 47, "modifiers": ["control"]}` | the shortcut that starts and stops dictation (Control+period); `false` for none. Easiest to set from the menu: **Change Shortcut…** |
| `fnDoubleTap` | `true` | double-tapping fn also starts and stops dictation |
| `doubleTapWindow` | `0.35` | max seconds between the two fn taps |
| `maxTapHold` | `0.5` | max seconds one fn press may be held and still count as a tap |
| `recentClips` | `5` | how many recent dictations the menu keeps (0–20, in memory only) |
| `recentRetention` | `3600` | seconds they're kept (0 = until Macaw quits) |
| `keepOnClipboard` | `false` | leave the dictation on the clipboard instead of restoring it |
| `maxRecording` | `900` | a recording this long (seconds) is stopped and transcribed |
| `transcriptTimeout` | `60` | give up on the final transcription after this long |
| `engine` | `"auto"` | `"auto"`, `"metal"` (macOS 26+) or `"python"` |
| `model` | `"standard"` | `"compact"` runs cohere-metal's 132 MB model on the Metal engine (macOS 26+; see below) |
| `prestart` | `true` | load the speech model at login (and reload it if it stops), so dictation is instant |
| `hud` | `{"width": 720, "height": 200, "fontSize": 15, "opacity": 1.0, "screen": "main"}` | the window; `screen` is `main` (where you're working), `mouse` or `macos-menu-bar` |

Changes apply from your next dictation. Changing `engine` or `model` reloads the model.

## Keeping permissions across updates

macOS ties Accessibility, Input Monitoring and Microphone to the app's code signature.
By default each build is signed ad hoc, so after each update macOS treats Macaw as a new
app and asks for the permissions again (`install.sh` clears the old grants so nothing
silently stops working).

To keep them, create a private signing identity once:

```bash
scripts/signing-identity.sh
```

From then on `./install.sh` signs with it, and the permissions carry over. Each build
shows a keychain prompt: enter your login password and click **Allow**, never **Always
Allow**. Needing your approval is what stops other software from signing code as Macaw.
Remove the identity with `scripts/signing-identity.sh --remove`.

## FAQ

**Does anything leave my Mac?**
No. Setup downloads the engine and the model (pinned versions, checked hashes), and
from then on Macaw doesn't use the network. The Python engine runs in a sandbox with no
network access at all. See [SECURITY.md](../SECURITY.md).

**How accurate is it?**
That depends on the model, Cohere Transcribe 2.0 Nano. It's good for clear speech in
its 14 languages. Names and jargon are its weak spots, like most speech models.

**Which engine am I using?**
The menu shows it. On macOS 26 and later it's cohere-metal (native Metal kernels); on
macOS 15 it's the same model in PyTorch, in a helper process. Both use the GPU. If
cohere-metal fails on your Mac, Macaw uses PyTorch instead.

**Can it use less memory?**
On macOS 26 and later, yes, optionally. cohere-metal has a 132 MB build of the model
that uses about a quarter of the GPU memory (about 225 MB instead of 965 MB) at about the
same speed. It makes about 1 more error in 1,000 words on clean speech and about 3 more on
noisy speech, and it was tuned on English. Nobody publishes it ready-made, so build it
once (it downloads 650 MB of LibriSpeech recordings to calibrate on, then takes about
5 minutes):

```bash
scripts/build-compact-model.sh            # --clean deletes the 2 GB of build files after
```

Then add `"model": "compact"` to your settings and choose **Restart Macaw**. The menu
shows "Metal, 132 MB model". If it can't load or gets the self-test sentence wrong, Macaw
uses the standard model and logs why. We haven't tested it ourselves yet (our test Mac is
on macOS 15): reports welcome. On macOS 15 the setting does nothing.

**Why is the download so big?**
PyTorch (about 1 GB) plus the model twice: the original checkpoint (1.7 GB) and an
export for cohere-metal (0.9 GB). On macOS 15 the PyTorch engine needs the first two. On
macOS 26+ the Metal engine only needs the export, but the export is made with PyTorch,
and PyTorch stays as the fallback.

**Does it work in terminals?**
Yes. It pastes into whatever app has focus. Control characters are stripped and line
breaks become spaces, so a pasted dictation can't run anything by itself.

**Why these permissions?**
- **Microphone:** to record, only between start and stop; macOS shows its orange dot.
- **Accessibility:** to paste (⌘V), to skip password fields, and, only while you
  dictate, to keep Esc from reaching your app.
- **Input Monitoring:** only for the fn double tap. The listener can't block or change
  your typing. The keyboard shortcut doesn't need it.

**Can I change the shortcut?**
Yes: menu-bar parrot › **Change Shortcut…**, then press the keys you want (for example
⌃⌥Space or F5). It needs ⌃, ⌥ or ⌘ unless it's an F-key, and can't be Esc (which
cancels) or ⌘ with a single key (those belong to your apps). The same window turns the fn
double tap on or off.

## Troubleshooting

Start with:

```bash
~/Applications/Macaw.app/Contents/MacOS/macaw doctor
~/Applications/Macaw.app/Contents/MacOS/macaw selftest
```

- **Nothing happens when I press the shortcut.** Another app may have taken it: pick
  another with **Change Shortcut…**. Is Macaw in the menu bar? If not, run
  `./install.sh` again. If it is, open its menu: it lists missing permissions, with
  **Grant…** items that open the right settings. If Macaw isn't in a permission list,
  click **+** and pick it from the Applications folder *in your home folder*
  (⌘⇧G, then `~/Applications`).
- **fn double tap does nothing, the shortcut works.** Set System Settings › Keyboard ›
  *Press 🌐 key to* › **Do Nothing**, and allow Input Monitoring.
- **"Loading the speech model" for a long time.** The first load after login takes a few
  seconds (up to a minute on a busy Mac). If it fails, the menu says why. Try **Reload
  Speech Engine**, then `macaw selftest`.
- **`install.sh` says the SDK is too old.** Update Apple's Command Line Tools (System
  Settings › General › Software Update) or install Xcode 26+.
- **The engine setup failed halfway.** Run `scripts/setup-engine.sh` again: it picks up
  where it stopped. `scripts/setup-engine.sh --force` redoes the model export.
- **Wrong language.** Set `language` in the settings (or `"auto"`).
- **The log:** menu › **Open Log** (`~/Library/Logs/macaw/agent.log`). The Python
  engine's own messages are in `engine.log` next to it. Neither holds what you said.
