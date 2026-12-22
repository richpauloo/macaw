<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Macaw icon">
</p>

<h1 align="center">Macaw</h1>

<p align="center">
  <b>Private dictation for any app on your Mac. Speech recognition runs on your Mac; nothing is sent anywhere.</b><br>
  Press <kbd>control</kbd> <kbd>.</kbd> (or double-tap <kbd>fn</kbd>), speak, press it again. Your words appear where your cursor is.
</p>

https://github.com/user-attachments/assets/21c2ee4d-a06a-422f-964b-71cf1abdf50d

> [!IMPORTANT]
> **A side project, provided as is, without warranty of any kind** (see [LICENSE](LICENSE)).
> It might break on your Mac or after a macOS update, and support is best effort.
> Pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md).

## What it does

- **Works anywhere you can type:** mail, Slack, docs, the browser, a terminal.
- **On-device:** transcription uses [Cohere Transcribe 2.0 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano),
  an open-weights speech model (Apache-2.0), on your Mac's GPU. No account, no cloud,
  no network after setup.
- **Live text:** a small window shows your words about once a second as you speak.
- **Recent dictations:** the menu-bar menu keeps your last few (in memory only, for up
  to an hour). Click one to copy it again.
- **Careful with your stuff:** your clipboard is put back after pasting, nothing is
  pasted into password fields, and dictations are never written to disk or logs.

## Install

You need a Mac with **Apple Silicon** (M1 or later), **macOS 15 or later**, about
**5 GB of free disk**, and Apple's **Command Line Tools 26** or **Xcode 26** (if they're
missing or too old, `install.sh` tells you how to get them). Then, in Terminal:

```bash
git clone https://github.com/richpauloo/macaw.git
cd macaw
./install.sh
```

That's it. `install.sh` checks your Mac, downloads the speech engine (about 2.5 GB, once),
builds the app into `~/Applications`, starts it, and runs a self-test. The first run
takes 5 to 15 minutes. If it asks you to install Apple's Command Line Tools, click
**Install**, wait for it to finish, and run `./install.sh` again.

Then allow two things when macOS asks:

1. **Accessibility**, right after installing, so Macaw can paste: System Settings ›
   Privacy & Security › Accessibility › turn on **Macaw**.
2. **Microphone**, at your first dictation.

macOS may also ask about **Input Monitoring**. That's only for the fn double tap (below).

Now click in any text field, press <kbd>control</kbd> <kbd>.</kbd>, talk, and press it again.

<details>
<summary><b>Want the fn double tap too?</b></summary>

Allow **Input Monitoring** for Macaw (System Settings › Privacy & Security), and set
System Settings › Keyboard › **Press 🌐 key to** › **Do Nothing** (otherwise macOS's own
dictation or emoji picker takes the key).
</details>

| Do this | What happens |
| --- | --- |
| <kbd>control</kbd> <kbd>.</kbd> or <kbd>fn</kbd> <kbd>fn</kbd> | Start talking. The window shows what you say. |
| The same again | Stop. The text is pasted where your cursor is. |
| <kbd>esc</kbd> | Cancel. Nothing is pasted. |
| Menu-bar parrot › Recent | Copy one of your last few dictations. |
| Menu-bar parrot › Change Shortcut… | Pick your own shortcut instead of <kbd>control</kbd> <kbd>.</kbd>, or turn the fn double tap off. |

## If something's wrong

```bash
~/Applications/Macaw.app/Contents/MacOS/macaw doctor     # checks setup and permissions
~/Applications/Macaw.app/Contents/MacOS/macaw selftest   # loads the engine and tests it on a known sentence
```

The menu-bar menu also has **Open Log** (it records what happened, never what you said).
More help is in the [guide](docs/guide.md#troubleshooting). Still stuck? Open an issue
with the output of `macaw doctor` and `macaw selftest`.

## Update or remove

```bash
git pull && ./install.sh     # update (keeps your settings)
./uninstall.sh               # remove the app and everything it set up
```

`uninstall.sh` leaves the downloaded model in `~/.cache` (other tools can share it) and
tells you where it is.

## Will it work on my Mac?

| Your Mac | Status |
| --- | --- |
| Apple Silicon, macOS 15 | **Tested** (M1 Max, macOS 15.6). Runs the model with PyTorch on the GPU. |
| Apple Silicon, macOS 26 or later | **Should work, not yet tested by us.** Uses [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal), a faster native engine that its author tests on M3, M4 and M5 chips with macOS 27. On M1 and M2 it's untested. If it fails or gets the self-test sentence wrong, Macaw falls back to the PyTorch engine on its own. |
| Apple Silicon, macOS 26+, with the 132 MB model | **Optional, not yet tested by us.** cohere-metal's smaller build of the model uses about a quarter of the GPU memory at about the same speed, with about 1 more error in 1,000 words (English-tuned). Build it once with `scripts/build-compact-model.sh`, then set `"model": "compact"` ([guide](docs/guide.md#can-it-use-less-memory)). If it can't load or fails the self-test, Macaw uses the standard model. |
| Intel Mac | No. The engines need Apple Silicon. |
| Windows, Linux | No. Macaw is built on macOS-only parts (the menu bar, Accessibility, keyboard events). The model itself runs elsewhere, but that would be a different app. |

Reports from other Macs are very welcome. Run `scripts/smoke-test.sh --installed` and
open an issue with the result.

## Privacy and security

Speech never leaves your Mac. The PyTorch engine runs in a separate process that macOS
sandboxes with **no network access** and **none of Macaw's permissions**. All
downloads at setup are pinned to exact versions and checksums. Dictations are never
logged or written to disk. Details, and what Macaw can't protect against, are in
[SECURITY.md](SECURITY.md).

## Learn more

- [Guide](docs/guide.md): settings, FAQ, troubleshooting
- [Architecture](docs/architecture.md): how it works, and what a macOS update could break
- [Contributing](CONTRIBUTING.md): building, testing, pull requests
- [Security](SECURITY.md)

## Credits and licenses

Macaw is MIT-licensed. It builds on:
- [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) by Bradley Farquharson (MIT), compiled in;
- [Cohere Transcribe 2.0 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) by Cohere Labs (Apache-2.0), downloaded at setup;
- [PyTorch](https://pytorch.org), [Hugging Face transformers](https://github.com/huggingface/transformers) and [uv](https://github.com/astral-sh/uv), installed at setup.

Macaw is an independent project, not affiliated with Cohere, Apple or the authors above.
