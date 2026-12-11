# Typeflux Usage Guide

This document explains how to install, launch, configure, and use Typeflux in daily work.

For development and release commands, see [MAKE_COMMANDS.md](./MAKE_COMMANDS.md).

## What Typeflux Does

Typeflux is a macOS menu bar app for voice-first text input.

The normal interaction loop is:

1. Press and hold a hotkey.
2. Speak naturally.
3. Release the hotkey.
4. Wait for transcription or rewrite processing.
5. Let Typeflux insert the result into the focused app.

Typeflux supports both plain dictation and voice-driven rewriting of selected text.

## Requirements

- macOS 13 or later
- Microphone permission
- Accessibility permission for text insertion
- Speech Recognition permission when using Apple Speech or Apple fallback

Depending on your provider setup, you may also need:

- API keys for remote STT providers
- API keys or endpoint URLs for LLM providers
- local model files for local speech or local LLM backends

## Installation

### Install from a release build

1. Download the latest build from [Typeflux releases](https://github.com/mylxsw/typeflux/releases/latest).
2. Unzip `Typeflux.zip` or open `Typeflux.dmg`.
3. Drag `Typeflux.app` into `/Applications`.
4. Launch the app.

These steps install the full Typeflux app. If you only want voice input, use [Typeflux Classic releases](https://github.com/mylxsw/typeflux-classic/releases/latest) instead. Both editions install as `Typeflux.app`, so installing one replaces the other rather than adding a second app. Your local history and settings are kept.

### Run from source during development

Use one of the development launch commands:

```bash
make run
```

or

```bash
make dev
```

`make run` launches the packaged development app.

`make dev` does the same, but keeps logs attached to the terminal, which is more convenient for debugging.

## First Launch Checklist

When Typeflux starts for the first time, make sure the following are configured:

1. Grant Microphone permission.
2. Grant Accessibility permission.
3. Grant Speech Recognition permission if your selected backend needs it.
4. Open Typeflux settings from the menu bar.
5. Choose your speech provider.
6. Configure your LLM provider if you want voice-based rewriting.
7. Set a hotkey that is comfortable to hold and release frequently.

## Core Usage Patterns

### Dictation Mode

Use this mode when you want to insert new text into the current app.

1. Put the cursor where text should be inserted.
2. Press and hold the Typeflux hotkey.
3. Speak your text.
4. Release the hotkey.
5. Wait for Typeflux to transcribe and insert the result.

If direct insertion fails, Typeflux also copies the result to the clipboard as a fallback.

### Voice Editing Mode

Use this mode when you want to transform existing text with speech.

1. Select text in the current app.
2. Press and hold the hotkey.
3. Speak an instruction such as "make this shorter" or "rewrite this in a more friendly tone".
4. Release the hotkey.
5. Wait for the rewritten result to be inserted.

This mode depends on an available LLM provider.

### Long Recording Mode

Typeflux also supports longer sessions through a locked recording flow. This is useful when holding a hotkey is inconvenient for extended speech input.

If you use longer recordings often, verify the selected speech backend can handle the expected audio length and latency.

## Translation Panel

Open the panel from **Settings → Launcher → Translation** by recording a Translate or Screenshot Translation shortcut. Both shortcuts are unset by default. The launcher also accepts `fy`, `tr`, or `翻译`; press **⌘P** there to move the current text and results into a pinned panel.

Enter text and press **Return** to translate with all checked services. **Translate** immediately translates selected text. With nothing selected, it opens the input panel, restoring content according to “Keep last content”; when already open, it focuses the panel. Existing selection shortcuts take precedence during migration, followed by input shortcuts. The discarded binding is released. Screenshot Translation recognizes text on this Mac and opens an editable original; correct recognition errors and press Return to translate again. Only the on-device translator and saved word cards run while typing in `fy`; AI and providers wait for explicit submission.

The default services are **On-device Translation + the first AI service**. Enable providers, add AI services, choose models and reorder results in Settings → Launcher → Translation. Each result offers speech, insertion, and a copy menu containing **translation**, **original + translation**, and, for a word card, **the whole card**. Collapse choices are remembered per service across the panel and launcher. Word cards appear first, show two examples initially, and offer “More examples”; UK and US pronunciation buttons read the word in their respective accents.

All entry points follow **Open position**: center of the screen containing the selection or pointer, near the pointer, or the last position. Pinned panels keep their position. The default width matches the launcher; drag the edges to resize (minimum 520 × 300 points). Width and viewport height are remembered, short content fits naturally, and long results scroll within **Maximum height**. The panel follows **Appearance → Interface style**, glass intensity and light/dark appearance immediately, using the launcher’s materials, corners, borders and typography.

If on-device languages are supported but missing, **Download** opens the system language-pack download flow and retries that result after installation. If unavailable, it opens **System Settings → General → Language & Region → Translation Languages**. Unsupported pairs keep a separate message.

A failed service leaves the other results available. **Retry** only retries that result; **Use another service** skips an exhausted service until a new session; **Configure** opens that provider's key form. Credentials stay in the macOS Keychain. The panel's history menu can clear locally saved inputs.

| Shortcut | Action |
| --- | --- |
| Return / Shift Return | Translate edited input, or copy the first completed result / insert a newline |
| ⌘1–9 | Copy result n |
| ⌥Return | Insert the selected result into the original app; replace the selection when translating selected text |
| ⌘↑ / ⌘↓ | Select the previous / next result |
| Tab / Shift Tab | Cycle target languages |
| ⌘⇧S | Swap languages and use the first translation as the original |
| ⌘P | Pin / unpin the panel; move from the launcher into a pinned panel |
| ⌘R | Regenerate the selected AI result |
| ⌘S / ⇧⌘C / ⌘B | Star a word card / copy the whole card / open the word book |
| ⌘Delete | Clear the original |
| Escape | Close an unpinned panel; in a pinned panel, clear first, then close |

A pinned panel stays visible when you switch apps. Settings also control placement, maximum screen height, automatic copying, how long the last input is retained, and the second language. Results scroll inside the height limit.

## Common Settings

The most important settings for day-to-day use are:

- Hotkey
- Speech provider
- LLM provider
- Selected model
- Persona or rewrite behavior
- Clipboard fallback behavior
- History and retry preferences

Provider-related settings usually need to be configured only once unless you change vendors or rotate credentials.

## Permissions and macOS Behavior

Typeflux depends on macOS system permissions and app identity.

If something appears broken, check these first:

- Microphone access is enabled
- Accessibility access is enabled
- Speech Recognition access is enabled when needed
- the app is running as a bundled `.app`, not just as a bare binary

The development scripts in this repository intentionally wrap the app in a stable bundle so macOS permissions are less likely to reset between launches.

## Common Troubleshooting

### No text is inserted

Check:

- whether Accessibility permission is granted
- whether the target app allows accessibility-based input
- whether the text was copied to the clipboard as fallback

### Recording starts but no transcription appears

Check:

- whether the microphone is available
- whether the selected STT provider is configured correctly
- whether the provider credentials or endpoint are valid

### Voice editing does not work

Check:

- whether text is selected before you start speaking
- whether an LLM provider is configured
- whether the selected model and endpoint are reachable

### Permissions keep reappearing during development

Use `make run` or `make dev` instead of launching raw build output directly. Those commands package the app into a stable development bundle before launch.

## Release Usage

For notarized distribution builds, use the one-step release command:

```bash
make release-notarize
```

Before running it, export the required environment variables:

```bash
export TYPEFLUX_APPLE_DISTRIBUTION="Developer ID Application: Your Name (TEAMID)"
export TYPEFLUX_NOTARY_PROFILE="your-notarytool-profile"
make release-notarize
```

This command builds, signs, packages, notarizes, and staples the release artifacts automatically.

## Related Documentation

- [README.md](../README.md)
- [MAKE_COMMANDS.md](./MAKE_COMMANDS.md)
- [RELEASE.md](./RELEASE.md)
