![Earshot](docs/cover.png)

# Earshot

Earshot records calls from your Mac’s menu bar and writes a searchable transcript on your Mac. No bot joins the call. You can also get a summary, decisions and a list of who agreed to do what. [See a sample call](docs/sample-notes.md).

## What you need

- A Mac running **macOS 26 or later**. Check Apple menu > About This Mac.
- Apple’s **Command Line Tools with Swift 6.2 or later**. The steps below install them. You don’t need Xcode or an Apple developer account.
- A **GitHub account invited to this private repository**. Accept the invitation and sign in on the Mac where you’ll install Earshot.
- For notes, **one provider**. Choose Claude Code, Codex or an OpenAI-compatible API. Earshot is free. Your provider may charge for use or count it against your plan.

**Without a notes provider**, call detection, reminders, recording, transcription, echo removal, vocabulary replacements and speaker separation still work. You’ll see speaker labels instead of model-matched names. Summaries, automatic text corrections from the model, action items and new Claude Docs need notes.

## Install

### 1. Accept your invitation

Sign in at [GitHub](https://github.com/) with the invited account. Open the invitation email or your [GitHub notifications](https://github.com/notifications) and choose **Accept invitation**. Check that you can open [the Earshot repository](https://github.com/graymade/earshot). If you see a 404, check the account and invitation before going further.

### 2. Get Apple’s tools

Press **Command + Space**, type **Terminal** and press Return. Paste each command block into Terminal and press Return. Start with this one.

```bash
xcode-select --install
```

Click **Install** and wait for it to finish. If the tools are already installed, go straight to this check.

```bash
swift --version
```

Look for **Swift version 6.2** or higher. For an older version, update Command Line Tools under System Settings > General > Software Update and check again.

### 3. Sign in to GitHub in Terminal

Your browser sign-in alone won’t let Terminal download a private repository. If you already use GitHub CLI, skip to the sign-in commands. Otherwise, install [Homebrew](https://brew.sh/) using its Mac installer, follow its **Next steps** to make the `brew` command available, then install [GitHub CLI](https://github.com/cli/cli/blob/trunk/docs/install_macos.md).

```bash
brew install gh
```

[Sign in](https://cli.github.com/manual/gh_auth_login) with the invited account. Follow the browser instructions, then return to Terminal.

```bash
gh auth login --hostname github.com --git-protocol https --web
```

[Let Git use that sign-in](https://cli.github.com/manual/gh_auth_setup-git) for GitHub on this Mac and check that the active username is yours.

```bash
gh auth setup-git --hostname github.com
gh auth status --hostname github.com
```

### 4. Install Earshot

Do this between calls. Earshot starts with **Auto-Record and notes on**, using Claude Code for notes by default. Review [Privacy](#privacy) before your first call.

```bash
cd ~ && git clone https://github.com/graymade/earshot.git && cd earshot && scripts/install.sh
```

The first build downloads software and can take several minutes. It creates a local signing certificate in your login keychain so permissions can survive updates. Earshot opens from **Applications** and starts at login. If your Mac doesn’t let you install there, the installer tells you and uses the Applications folder in your home folder. Look for the wave icon in the menu bar.

### 5. Set up your first call

1. Allow **Documents**, **Microphone**, **System Audio Recording** and **Speech Recognition** when asked. Allow **Notifications** for reminders and notes. Automation lets Earshot find web call titles in Chrome. Accessibility helps it find participant names. Open the wave icon > **Settings… > General > Check Permissions** to check recording access and download speech and speaker models.
2. Open **Settings > Notes**. For [Claude Code](https://docs.anthropic.com/claude-code) or [Codex CLI](https://github.com/openai/codex), install the command line tool and sign in, then choose it in Earshot. For **OpenAI-Compatible API**, enter the server address, save a key if needed and choose a model. For local notes, choose **Ollama on this Mac** with a local model you already have running.
3. For transcripts alone, turn off **Write notes after each call**. If you turn notes back on later, Earshot can pick up earlier calls that still have their session files.
4. Under **You**, check your name and add optional context. **Vocabulary** accepts names, terms and replacements like `sun rise -> Sunrise`. If others share your mic, try **Speakers > Learn My Voice**.

## During and after a call

Earshot checks for a known call app or browser using the mic every two seconds. After about six seconds it starts recording. The icon turns red. After about 45 seconds without a caller it stops. Zoom, Teams, Google Meet, Slack huddles, FaceTime and Webex are examples. Dictation apps are ignored. A browser using the mic for another reason can also trigger recording. Use **Start Recording Now** or **Stop and Save** for manual control.

**Recording is off** appears once per detected call if you quit Earshot or switched off **Auto-Record Calls**. Choose **Turn On Auto-Record** on the notification to open Earshot and enable automatic recording for this and future calls. Expand the notification to see actions. Dismissing it leaves recording off. **Pause for 1 Hour** silences reminders during the pause. The background helper only checks which apps use the mic. Turn it off independently in **Settings > General > Remind me when recording is off**. Allow Earshot alerts in System Settings > Notifications and check Focus if none appear.

Open a recent call from the menu, or choose **All Transcripts**. Each Markdown file has notes above the transcript. **Action Items** collects your tasks. Review names and wording before relying on them. **Notes > Redo Notes for Last Call** can change names and correct words in the transcript.

**Make a private Claude Doc** for one call from **Claude Docs > Make Claude Doc** beside its title, or choose **Make Claude Doc** on the notes notification. This needs Claude Code signed in to claude.ai with the Claude Docs connector, even if another provider wrote the notes. The same menu and the new notification offer **Copy Notes Link** when it’s ready. Grant access in Claude separately. Redo keeps the link and leaves the existing Doc unchanged. If creation fails, check Claude for a Doc before trying again.

## Privacy

Tell everyone before recording and get permission. Here’s what happens to the call.

- **Recording and transcription.** Earshot records the mic and Mac system audio separately. Other apps’ sounds can end up on the call track. Earshot processes audio and separates speakers on the Mac. It downloads models as needed from Hugging Face and Apple. Parakeet handles English by default. Apple’s speech engine handles other supported languages and serves as a fallback. Earshot tries to reduce echo and keeps the original tracks.
- **Call details.** With permission, Earshot checks Chrome tab URLs and titles to name browser calls. It looks for names in the call app’s windows during recording. These guesses can include interface text. Learn My Voice uses a temporary recording and keeps a numeric voice signature in `.voiceprint.json`. Choose **Speakers > Forget** to remove it.
- **Notes.** After transcription, on retries and when you redo notes, Earshot gives the selected provider the transcript text with its file header (including call details and any existing Doc link), your profile, vocabulary terms and up to 40 names or labels from the call window. This goes to Claude through Claude Code, to OpenAI through Codex, or to the API server you chose. A fully local server and model can process it on your Mac. Earshot also contacts a configured API server for its model list at startup and when you choose **Find Models**. API keys are kept in the login keychain.
- **Claude Docs.** Only **Make Claude Doc** sends a separate request through Claude Code to create a Doc on its signed-in claude.ai account. It includes the call title, app, date and times, names, summary, topics, next steps, decisions and questions. Earshot leaves out the transcript, audio and separate personal task list. This request goes to Claude even with local notes. The Doc is private until you share it. Copying the link alone doesn’t grant access.
- **Updates.** Once a day while Earshot is open, and whenever you choose **Check for Updates…**, Earshot asks GitHub for the latest source on the main branch. GitHub sees your network address and the repository request. Earshot tries without signing in first, then uses existing Git or GitHub CLI sign-ins if access is restricted. These checks send no call audio, transcripts or notes. Turn off daily checks in **Settings > General**.
- **Files.** Recordings, session details, transcripts, notes, profile and vocabulary live in `~/Documents/Earshot`. Check whether iCloud or another service syncs your Documents folder. Short or silent automatic recordings can go to Trash. By default, completed calls’ audio folders go to Trash after 30 days, along with the saved notes data needed to make a new Doc. Change this under **General > Keep call audio**. Transcript files, their notes and existing links stay. Notifications can show titles, logs may contain names, links or error text, and Earshot caches the most recent Claude Docs response, which can contain notes.

## Update or uninstall

Choose **Check for Updates…** from the wave menu or **Settings > General**. You’ll see your version, what changed and an **Install Update** button if a newer build is available. Automatic checks are on by default. They never install an update for you.

Click **Install Update** when you’re ready. Earshot waits for calls and notes to finish. It builds the update on this Mac using your existing signing certificate, then restarts. This can take several minutes. You can see progress in General. The updater keeps its own copy of the source, separate from your downloaded folder.

If your version doesn’t have this button or the update fails, wait until recording and processing finish and run this in Terminal. The installer restarts Earshot from Applications, or your home Applications folder if needed.

```bash
cd ~/earshot && git pull --ff-only && scripts/build.sh --install
```

To uninstall, open **Settings > General**. Turn off **Remind me when recording is off**, then **Open Earshot at login**. Earshot may restart. Choose **Quit Earshot** from its menu. These switches unload and remove the reminder and login agents.

In Finder, press **Command + Shift + G** to go to each location. The `~` means your home folder.

1. Move Earshot from **Applications** (or the Applications folder in your home folder) and the downloaded `~/earshot` folder to Trash. If a switch failed, check `~/Library/LaunchAgents` for files ending in `.earshot.reminder.plist` or `.earshot.keepalive.plist`. Move those files to Trash and sign out of the Mac and back in.
2. To remove settings and diagnostics, move the file ending in `.earshot.plist` in `~/Library/Preferences`, plus `~/Library/Application Support/Earshot/Updates`, `~/Library/Logs/Earshot` and `~/Library/Caches/Earshot`, to Trash. Remove `~/Library/Application Support/FluidAudio` only if no other app uses it. In Keychain Access, remove **Earshot notes API** entries and the **Earshot Local Signing** certificate and associated private key if no longer needed.
3. **Keep `~/Documents/Earshot` unless you want to remove your calls and notes too.** Back it up before removing it. Removing local files leaves online Docs in Claude. Manage those separately in claude.ai.

## Build and check

From the downloaded folder, `scripts/build.sh` builds and signs `build/Earshot.app` without installing it. Run `swift test -c release --disable-xctest --no-parallel` for the recorder, reminder, Doc and update checks using fictional data. The app log is `~/Library/Logs/Earshot/earshot.log`.

## Credits

[FluidAudio](https://github.com/FluidInference/FluidAudio) by Fluid Inference (Apache License 2.0) runs speech and speaker models, including its Core ML conversions of pyannote segmentation and WeSpeaker embeddings. Parakeet TDT v2 is by NVIDIA (CC BY 4.0). Echo removal uses WebRTC’s echo canceller from webrtc-audio-processing 0.3.1 (BSD-3, see [COPYING](Sources/CEarshotAEC/webrtc/COPYING) and [PATENTS](Sources/CEarshotAEC/webrtc/PATENTS)).

## License

[MIT](LICENSE).
