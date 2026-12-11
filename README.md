![Earshot](docs/cover.png)

# Earshot

A free meeting recorder for macOS that runs on your own Mac. It sits in the menu bar, notices when a call starts (Zoom, Teams, Google Meet, Slack huddles, FaceTime, Webex or any call in a browser), records both sides and writes a transcript when the call ends. Then a model you pick writes clear notes: a short gist, each topic as bullets, next steps with owners, and decisions. No bot joins the call.

- **Speakers told apart.** Everyone is separated by voice into Speaker 1, 2, 3 on this Mac, even when several people share one laptop or room on the call, or (once you save your voice) sit beside you on your own mic.
- **Names when the call makes it clear.** If someone says "Theo, does that work?" and Speaker 3 answers, the notes call Speaker 3 Theo. Names shown in the call window help with spelling. Nobody gets named on a guess.
- **Your model for notes.** Claude Code, Codex, or any OpenAI-compatible API, including Ollama running locally. Transcription never leaves your Mac. Only the transcript text goes to the notes model you choose, and with Ollama nothing leaves at all.
- **Plain files.** One Markdown file per call in `~/Documents/Earshot/Transcripts/`, notes at the top, transcript below. `Action Items.md` collects your to-dos from every call.

See [docs/sample-notes.md](docs/sample-notes.md) for what a finished file looks like.

## Install

You need a Mac on macOS 26 or later and Apple's Command Line Tools (the installer offers them if they're missing). No Xcode, no Apple developer account.

```bash
git clone https://github.com/graymade/earshot.git
cd earshot
scripts/install.sh
```

The first build downloads dependencies and takes a few minutes. Earshot then installs to `~/Applications`, starts, and starts again at login.

Then:

1. **Allow the permissions macOS asks for:** Microphone, System Audio Recording (the other side of the call), Speech Recognition, Automation (reads browser tab titles to name web calls) and Accessibility (reads participant names from the call window). Settings > General > Check Permissions lists anything missing.
2. **Pick who writes your notes:** Settings > Notes (each provider lists its recommended models; switch any time from the menu's Notes item).
   - **Claude Code:** install [Claude Code](https://docs.anthropic.com/claude-code) and sign in. Uses your Claude plan. Recommended: Sonnet. Haiku is cheaper, Opus more thorough.
   - **Codex:** install the [Codex CLI](https://github.com/openai/codex) and sign in. Uses your ChatGPT plan. Recommended: the current Sol model; Luna is lighter.
   - **OpenAI-Compatible API:** a base URL, model and key. OpenAI (`https://api.openai.com/v1`), OpenRouter (`https://openrouter.ai/api/v1`), Groq, LM Studio, or Ollama on this Mac (`http://localhost:11434/v1`, no key). The key is stored in your login keychain.
3. **Settings > You:** your name and a line or two about your work, so the notes know who they're for.
4. **Settings > Speakers > Learn My Voice:** read one paragraph so Earshot can pick you out when others share your mic.
5. **Optional, Settings > Vocabulary:** names and terms your calls use, plus fixes for words the speech engine keeps mishearing.

Open Settings from the menu bar icon (Settings…, or Cmd+,), or by opening Earshot again from Finder or the Dock.

To update later: `git pull && scripts/build.sh --install`.

## How it works

- **Detection.** Every 2 seconds Earshot checks which apps are using the microphone. A known call app or browser holding it for 6 seconds starts a recording; 45 seconds without one ends it. Dictation apps are ignored. Start and stop by hand from the menu any time.
- **Two tracks.** Your mic and the call audio are recorded separately (16 kHz mono, about 11 MB an hour once compressed), so you are always labelled correctly.
- **Transcription.** Apple's on-device speech engine (SpeechAnalyzer), after the call. A 25-minute call takes under a minute.
- **Speakers.** The call track is split by voice with [FluidAudio](https://github.com/FluidInference/FluidAudio) (pyannote segmentation and WeSpeaker embeddings on Core ML). The models, about 30 MB, download once on first use. Each word is matched to the voice speaking at that moment. Your mic is split too: it is first silenced wherever someone on the call is talking (their voice from your speakers), then, if your saved voice is recognised, what is left is split into you and anyone in the room. Without a clear match the whole mic stays yours.
- **Names.** During the call Earshot reads the names shown in the call window every 45 seconds (Accessibility). After the call the notes model maps a Speaker label to a name only on clear evidence, such as an introduction or someone answering to their name. Names are applied to the transcript from a stored map, so Redo Notes can take a wrong one back.
- **Notes.** JSON with a fixed schema, rendered to Markdown between `<!-- notes:start -->` and `<!-- notes:end -->`. Failed notes retry with backoff.
- **Housekeeping.** Short accidental recordings are discarded. Audio goes to the Trash after 30 days; transcripts are kept.

## Settings

Everyday settings are in the Settings window. A few more, with `defaults write com.samgray.earshot <key> <value>`:

| Key | Default | What it does |
|---|---|---|
| `extraCallApps` | none | More apps to treat as calls (array of bundle id prefixes) |
| `keepAudioDays` | 30 | Days to keep audio (0 keeps it forever) |
| `locale` | en-US | Speech recognition language |
| `confirmQuit` | true | Ask before Cmd+Q |

## Privacy

Audio, transcripts and notes stay in `~/Documents/Earshot` on your Mac. Learn My Voice keeps a voice signature there (256 numbers, not audio) in `.voiceprint.json`; Forget in Settings deletes it. The transcript text, your profile and vocabulary, and the names read from the call window go to the notes model you pick (none of it with a local model). Earshot sends nothing anywhere else. Recording laws differ by place: tell people when you record.

## Build from source

`scripts/build.sh` builds with SwiftPM and signs the app with a self-signed certificate it creates in your login keychain on the first build (`scripts/setup-signing.sh`). A stable signature keeps macOS permissions across rebuilds. `scripts/build.sh --install` also installs and restarts it. Self-test: `open -g -n ~/Applications/Earshot.app --args --selftest`, report in `~/Library/Logs/Earshot/selftest.txt`. Log: `~/Library/Logs/Earshot/earshot.log`.

## Credits

Speaker separation uses [FluidAudio](https://github.com/FluidInference/FluidAudio) by Fluid Inference (Apache License 2.0) and its Core ML conversions of the pyannote segmentation and WeSpeaker models.

## License

[MIT](LICENSE). Copyright (c) 2026 Samuel Gray.
