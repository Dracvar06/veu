<p align="center"><img src="docs/icon.png" width="128" alt="Veu icon: four red bars on gold, like a sound wave"></p>

<h1 align="center">Veu</h1>

<p align="center"><b>Private, fast dictation for the Mac.</b> Hold a key, speak, and your words appear wherever you're typing.<br>
Everything runs on your Mac. No account, no subscription, nothing sent anywhere (unless you turn on the one optional <a href="#privacy">online model for Ask Veu</a>).</p>

<p align="center"><img src="docs/notch-handsfree.png" width="420" alt="Veu growing out of the MacBook notch while listening, with pause and stop buttons"></p>

*Veu* is Catalan for "voice". The icon is the four red stripes of the Catalan flag on gold, turned into a sound wave.

## What it does

- **Hold to dictate.** Hold <kbd>Fn</kbd> + <kbd>Control</kbd>, speak, let go. The text is typed where your cursor is, in any app.
- **See it as you speak.** The words appear in the notch while you talk (refreshed about twice a second). When you stop, Veu does one careful final pass and types that, so the live text never has to be undone in your app.
- **Doesn't write down your videos.** While you dictate, the Mac's own speakers are muted, so a video or song playing isn't transcribed too; sound comes back the moment you stop. Or choose **Keep playing** (experimental): Apple's echo cancellation, the one FaceTime uses, takes the video's sound out of what the microphone hears, and the video never stops. It has limits: when something starts playing the sound may cut out for a moment and your first words may be lost if you start talking right then, and while it plays other apps' microphones are very quiet, so Veu mutes instead if another app is using the microphone. Headphones are never touched (their sound doesn't reach the mic).
- **Hands-free.** Press <kbd>Fn</kbd> + <kbd>Shift</kbd> once to start and once to stop. Pause and Stop buttons appear in the notch.
- **Ask Veu.** One shortcut for everything with AI: hold <kbd>Fn</kbd> + <kbd>Command</kbd> and talk, or tap it and write. The microphone key (F5) can do it too, instead of Siri: Settings › Keys.
  - **Ask anything** ("quina diferència hi ha entre un condensador i una resistència?"). The answer appears in the notch, to copy or insert.
  - **Select text and ask for a change** ("fes-ho més formal", "make it shorter", "tradueix-ho al català"): it changes right there, and <kbd>⌘</kbd><kbd>Z</kbd> undoes it. If it can't be edited (a web page, a PDF) or you've moved on, the new text waits in the notch. In terminals Veu never pastes by itself. Prefer to see it first? Turn off *Change selected text right away* in Settings › AI.
  - **Select text and ask about it** ("what does this mean?"): the answer appears in the notch and your text isn't touched.
  - **Ask about what you see** ("what's this error?"). Only with *Online*, and only if you turn it on in Settings › AI: when a question can't be answered without it, Veu sends one picture of the screen you're on. The card says so.
  - **Follow-ups:** while the card is open, talk or write again to go on ("i la de Suècia?"). Past conversations are in Settings › Conversations, where you can search, continue, copy or delete them.
  - **Two ways to answer:** *On this Mac* (the default) or *Online*, where `GLM-5.3-Flash` answers from your own Hetzner account and uses no memory. **Online sends your question, any selected text and the earlier messages of that conversation to Hetzner.** The card always says where the answer came from, and without internet or a key the model on your Mac answers instead.
  - **Alarms, timers and opening apps** (optional, off by default, only with *Online*): "alarm at 1:45 to start walking", "timer for 20 minutes", "open Calendar". Alarms ring on your Mac with *Stop* and *5 more minutes*, and you can see and remove them in the menu-bar icon. The Mac has to be awake with the lid open: Veu stops it from falling asleep by itself for the last three hours before an alarm. They don't repeat.
    - **On your phone:** with the [Android app](#optional-record-with-your-phone) connected, alarms ring there instead, also with the Mac closed and the phone on silent. Say "on the computer" to have one on the Mac. If the phone can't be reached, the alarm is set on the Mac and Veu tells you.
  - **Connect your own assistant** (optional, off by default, only with *Online*). If you run a personal assistant on your own machine, Ask Veu can pass it the questions about your life ("what do I have tomorrow?") and show what it says. See [Connect your own assistant](#optional-connect-your-own-assistant).
- **Lecture mode.** Record a whole class from the menu-bar icon. Veu transcribes it in five-minute pieces *while* it records, so a timestamped Markdown transcript (and, if you want, a small audio file) is ready seconds after you stop. Nothing is uploaded, unlike cloud note-takers. Built so a class is never lost:
  - **who is speaking** (optional, off by default): for meetings and classes with questions, the transcript says *Speaker 1*, *Speaker 2*… Voices are told apart on your Mac after you stop. Veu doesn't know whose they are: you put the names in,
  - **transcribe again**: run a saved recording through Veu once more, for example to add the speakers later,
  - **from your phone** (optional, off by default): a small Android app records when your Mac isn't with you, and your Mac transcribes it later. See [Record with your phone](#optional-record-with-your-phone),
  - closing the lid pauses the lecture (what was said so far is transcribed first); when you open it, Veu asks *Resume* or *Stop & save* instead of recording somewhere else by itself,
  - the audio is saved to disk as it's recorded, in a format that survives even a crash, and an unfinished lecture is finished from it the next time Veu opens,
  - stopped by mistake? Start again within a few minutes (2, 5 or 8, your choice) and the new part is added to the end of the same lecture, text and audio, with a note where recording stopped,
  - the microphone is restarted if macOS stops it (waking up, AirPods connecting),
  - a stray Esc can't throw the recording away, and the Mac doesn't fall asleep by itself while recording.
- **Lives in the notch.** Like boringNotch, Veu grows out of the MacBook notch while it works, then disappears. On screens without a notch it's a small pill. When it isn't working it has no windows at all, so nothing shows up in Mission Control.
- **A style per app.** Casual in WhatsApp, Telegram and Messages; proper sentences in Mail, Pages and Gmail or Outlook in a browser; what you said, without the ums and stutters, in Terminal and code editors. You can change any of them.
- **Line breaks by voice.** Say "new line" or "new paragraph" ("nova línia", "punt i a part", "nueva línea", "punto y aparte"). In emails, the greeting ("Estimada Esther,", "Dear John,") and the sign-off ("Salutacions, Eloi") go on their own lines by themselves.
- **Learns from your corrections.** If you fix a name in what Veu just typed ("Clàudia" → "Claude"), the notch offers to add it to your words. It only offers name-like fixes (capitals, acronyms, similar spelling), never grammar changes, and never adds anything by itself.
- **Your words, spelled your way.** Add names and words ("Claude", "Raspberry Pi", your friends' names) and the wrong spellings Whisper sometimes uses, and Veu fixes them, but only when Whisper wasn't sure what it heard, so if you really say "Clàudia" it stays Clàudia (tick *Always* to swap a spelling every time).
- **Speaks your languages.** Whisper understands about 100 languages. In auto mode Veu chooses only between the languages *you* tick, so it never mistakes your Catalan for Spanish.
- **Never loses what you said.** If no text box takes the text (say you were on the desktop), it waits in the notch with a **Copy** button until you copy it (or close it with ✕ or Esc). Your clipboard is always put back as it was.
- **Recent.** Your last 10 dictations are in the menu-bar icon › Recent; click one to copy it. Kept only on your Mac, and you can turn it off.
- **In English or Catalan.** The menus and settings come in both; Veu follows your Mac, or you pick in Settings › General.
- **Light.** About 60 MB of memory while resting. The speech model loads while you start talking, and frees its memory after a while (you choose how long).

<p align="center"><img src="docs/notch-copy.png" width="420" alt="Text that had nowhere to go, shown in the notch with a Copy button"></p>

## Settings

Everything can be changed in **Settings** (menu-bar icon › Settings…, or <kbd>⌘</kbd><kbd>,</kbd>). No config files.

| Tab | What you can change |
|---|---|
| Setup | Download the speech model; allow Accessibility and the microphone |
| General | Veu's language (English or Català), open at login, sounds, live text, what happens to videos playing on the speakers (mute, keep playing, nothing), notch or pill, recent dictations on/off, when to free memory, reset everything |
| Keys | The key combination for each action (with a warning if two clash) |
| Languages | One fixed language, or which languages auto-detect chooses between |
| Writing | Remove "um/uh", automatic spaces, email line layout, the default style, a style for each app |
| Words | Your word list, their wrong spellings, *Always* or only-when-unsure, learning from corrections on/off |
| Lectures | Where transcripts are saved (any folder, e.g. inside your notes app), keep the audio or not, continue the last lecture if you start again soon, mark who is speaking, receive recordings from your phone |
| AI | Which local model tidies text (or off); whether Ask Veu answers on this Mac or online, its model, and whether it changes selected text right away, sees the screen, or sets alarms and opens apps |
| Conversations | Past Ask Veu conversations: search, continue, copy, delete; keep them or not |

<p align="center"><img src="docs/settings-setup.png" width="420" alt="Setup tab"> <img src="docs/settings-keys.png" width="420" alt="Keys tab"></p>

## Install

**Requirements:** a Mac with Apple silicon (M1 or newer), macOS 14 or later.

1. Download `Veu.zip` from [Releases](../../releases), unzip it, and move **Veu** to your Applications folder.
2. The app isn't notarized by Apple (that costs $99 a year), so the first time, **right-click Veu › Open › Open**. If macOS still refuses: System Settings › Privacy & Security › "Open Anyway".
3. Veu opens its Setup page: download the speech model (1.6 GB, once) and allow Accessibility and the microphone. Veu also sets itself to open when you log in (macOS shows a notice); you can turn that off in Settings › General.
4. Click in any text box, hold <kbd>Fn</kbd> + <kbd>Control</kbd>, and talk.

> If you already use VoiceInk, MacWhisper or Vowen with the large-v3-turbo model, Veu reuses that file instead of downloading it again.

### Optional: AI cleanup and Ask Veu

Install [Ollama](https://ollama.com) (free, local), then in Terminal:

```bash
ollama pull qwen3.5:2b
```

and choose it in Settings › AI. We tested small models on Catalan, Spanish and English dictation:

| Model | Memory while in use | Speed | Result |
|---|---|---|---|
| gemma3:1b | 0.9 GB | ~0.3 s | Left fillers, no punctuation, failed half the commands |
| qwen3:1.7b | 1.1 GB | ~0.4 s | No punctuation in Catalan, made up words |
| **qwen3.5:2b** | 3.6 GB | ~0.5–1 s | Good punctuation, never translated by mistake, all commands worked |

Veu starts loading the model the moment you press the keys (while you're still talking) and frees its memory as soon as it has answered, so it uses memory only for the few seconds you're dictating. If it's slow or changes too much, Veu pastes what you said instead. Apple's built-in on-device model was also tested and isn't used: it doesn't support Catalan and translated text into Spanish.

### Optional: Connect your own assistant

Skip this unless you already run a personal assistant, such as a bot on a home server. Veu doesn't include one.

Ask Veu can pass it questions about your life and show the answer. In Settings › AI choose *Online*, turn on *Let it ask your own assistant*, and give it a name and an address. Store its key once:

```
security add-generic-password -U -a "$USER" -s veu-assistant -w
```

Your assistant needs to answer one kind of request:

```
POST <address>
Authorization: Bearer <key>
{"text": "a complete question", "said": "your exact words",
 "earlier": [{"user": "…", "veu": "…"}]}

200  {"reply": "plain text"}
```

`earlier` (only in a follow-up) is the last few turns of the conversation, so "write that draft" can be understood.

If the reply has a line with ✏️ (a list of what it changed), Veu shows the reply exactly as it is. It waits up to 90 seconds.

Optionally, your assistant can ask for your yes before doing something. Add a list to the reply, and Veu shows each one under the answer with *Accept*, *Change* and *Deny*:

```
200  {"reply": "…", "approvals": [{"id": 7, "what": "one line", "detail": "the exact change or draft", "why": "why it asks",
                                   "after": "how to undo it (optional)", "can_always": false, "always_label": "optional"}]}

POST <address without its last part>/approve
{"id": 7, "answer": "yes" | "no" | "edit" | "always", "yes": true}
200  {"reply": "what happened"}
```

`edit` means "change it first": show your question, and Veu opens the text box for the answer. With `can_always`, a fourth button (`always_label`) says yes and asks you not to ask again for that kind. `yes` is only sent with yes and no, for older assistants.

**Alarms from your assistant** (optional, Settings › AI › *Let … set alarms on this Mac*, off by default): your assistant can queue alarms, and they ring on the Mac as if you had asked Veu. Veu asks for them; the assistant never connects to the Mac. One request waits at the assistant for up to 240 seconds and comes back as soon as there's something:

```
GET  <address without its last part>/acts?device=mac&wait=240
200  {"acts": [{"id": 12, "kind": "alarm" | "timer" | "cancel", "device": "mac", "created": "…",
                "at": "2026-12-15T09:00:00+01:00", "label": "plain text, 80 characters at most"}], "server_now": "…"}
POST …/acts/claim  {"id": 12, "device": "mac"}                        200 = yours, 409 = taken
POST …/acts/done   {"id": 12, "device": "mac", "result": "set" | "failed", "note": "why"}
POST …/acts/note   {"kind": "alarm", "at": "…", "label": "…", "device": "mac" | "phone"}  →  {"id": 31}
POST …/acts/note   {"id": 31, "cancelled": true}
```

`at` must have a time zone and be in the future (up to 10 years); a label with a link or a line break is refused. A `cancel` names the alarm with `ref` (an act's id) or `ref_note` (a note's id). Veu reports a clock more than 2 minutes off from `server_now` as failed. `acts/note` tells the assistant about alarms you set with Veu, so it knows which you have; Veu crosses them out when you cancel them.

## Optional: a model server on this Mac when GLM fails

If GLM online can't answer (no internet, a timeout, an error), Ask Veu says so on the answer and uses a model on your Mac. That's your Ask model in Ollama, or a server that speaks the OpenAI API (llama.cpp's `llama-server`, LM Studio) if you set one. It must be on this Mac:

```
defaults write local.veu.app askServer http://127.0.0.1:8080
defaults write local.veu.app askServerModel your-model
```

It is used only after GLM failed, with no tools: just a plain answer. If it doesn't answer either, Ollama does.

Test runs (`Veu --ask`) add `"test": true`, so your assistant can avoid saving anything. `http://` works only inside private networks (home or Tailscale); anywhere else use `https://`. On a home network, plain `http://` isn't encrypted, so Tailscale or `https://` is better.

## Optional: record with your phone

`android/` is a small recorder for Android 12 or newer. It only records: big button, pause, works with the screen off, and a recording survives even if the phone dies in the middle. Your Mac does the transcribing, with your languages and your words. There is no account and no server in between.

You need [Tailscale](https://tailscale.com) (free) on the Mac and the phone, with the same account.

1. On the Mac: Settings › Lectures › *Receive recordings from your phone*. It shows an address and a code.
2. Build the app and install it with the phone connected by USB (you need [Android Studio](https://developer.android.com/studio), and *USB debugging* turned on in the phone):

   ```sh
   cd android
   export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
   export ANDROID_HOME="$HOME/Library/Android/sdk"
   ./gradlew assembleDebug
   "$ANDROID_HOME/platform-tools/adb" install -r app/build/outputs/apk/debug/app-debug.apk
   ```

3. On the phone: Veu › *My Mac*, and type the address and the code.

After that, recordings are sent by themselves on Wi-Fi (you can turn that off), or when you tap *Send to Mac*. If the Mac is asleep, the phone tries again later. The phone keeps its copy until you delete it.

**Alarms on the phone** (optional): tick *Ring the alarms I ask Veu for on my Mac* in the phone's *My Mac* screen and allow what Android asks (notifications, and running in the background so your Mac can reach it). On the Mac, turn on *Let it set alarms and open apps* in Settings › AI.

**Ask your own assistant from the phone** (optional): in the phone's *My Mac* screen, fill in *Your own assistant* with the same name, address and key as on the Mac. The app then opens on *Ask* (your lectures are one tap away, and it opens on them while one is recording). Hold the button and talk, or tap to start and tap to send; it never stops by itself. The answer comes straight from your assistant (not through the Mac, so the Mac can be closed), with *Accept*, *Change* and *Deny* when it waits for your yes. Each visit starts a new conversation.

Speech is turned into text by the phone's own speech recognition (for languages it has no offline pack for, such as Catalan, that means Google's servers), or, if you tap *Whisper on this phone* under the button, by Whisper on the phone itself: the same model as on the Mac (large-v3-turbo, 575 MB download, checked against its SHA-256), nothing leaves the phone, and it takes about as long as you talked (8 s for 10 s on a Pixel 10). Optional: a `words.txt` (one word or name per line) in the app's `files/whisper/` folder helps it spell your names.

## Privacy

- Audio is recorded only while you hold the keys (or while hands-free or a lecture is on). The macOS orange microphone dot shows exactly when.
- Lecture transcripts and audio are saved only in the folder you choose. Ask before you record other people: many schools and countries require permission.
- Speech is turned into text on your Mac by [whisper.cpp](https://github.com/ggml-org/whisper.cpp). The optional AI runs in Ollama, also on your Mac, with one exception you have to turn on yourself:
- **Ask Veu set to *Online*** (Settings › AI, off by default) sends the text of your question, any text you had selected and the earlier messages of that conversation to Hetzner's inference API (`inference.hetzner.com`) with your own key. If you also turn on *Let it look at the screen*, questions that need it send one picture of the screen you're on, **with everything visible on it**; the picture is never saved on your Mac. If you also connect your own assistant, Veu sends your question to the address you gave, and what it answers may go to Hetzner as part of that conversation. If you let it set alarms, the ones that are set go along too. If you let your assistant set alarms, Veu asks it for them and tells it the time and label of alarms you set with Veu. It never sends audio, dictations or lectures. The key is read from your Mac's Keychain and is never written to a file or the log. Store it with `security add-generic-password -U -a "$USER" -s veu-glm -w`, which asks for the key so it stays out of your shell history.
- **Receive recordings from your phone** (Settings › Lectures, off by default) makes your Mac listen on port 7464. It answers only devices on your own Tailscale network that know the code. The Android app sends recordings only to a Tailscale address, and to nobody else. If you set your own assistant on the phone, it sends your questions only to that address (Tailscale or `https://`), and the phone's speech recognition hears what you say to it (on the phone, or at Google for languages without an offline pack), unless you downloaded Whisper, which runs on the phone. The Whisper model is downloaded once from Hugging Face. If you turn on alarms, the phone listens on port 7465 and answers only your Mac's address with the same code.
- Apart from that, the only network connection Veu ever makes is the one-time model download from Hugging Face (and another 22 MB, once, if you turn on *Mark who is speaking*). Telling voices apart happens on your Mac, and nothing about anyone's voice is stored.
- Veu keeps a small log of timings (`~/Library/Logs/Veu.log`), never what you said. The Recent list (last 10 dictations) is stored in `~/Library/Application Support/Veu/history.json`; turn it off in Settings › General and it's deleted. Ask Veu's last 200 conversations (with any text you had selected) are in `conversations.json` in the same folder; turn saving off or delete them in Settings › Conversations.

## Build from source

```bash
brew install whisper-cpp
git clone https://github.com/Dracvar06/veu.git
cd veu
./build.sh
```

`build.sh` compiles the app, copies whisper.cpp and ggml inside it (so the app itself doesn't need Homebrew), signs it, and installs it in `~/Applications`. `./build.sh --zip` also makes a release zip. The icon is `Resources/Veu.icon` (open it in Apple's Icon Composer); with Xcode installed the build turns it into the macOS 26 glass icon, otherwise it uses the flat `Resources/AppIcon.icns`.

**Translations:** English is written in the code; Catalan is in `Resources/ca.lproj/Localizable.strings` (each line is `"English" = "Català";`). To add a language, copy that folder as e.g. `fr.lproj`, translate the right-hand sides, add the code to `CFBundleLocalizations` in `Resources/Info.plist` and to `AppLanguage.options`.

Handy test modes (no microphone needed):

```bash
.build/release/Veu --transcribe some-recording.wav     # speech to text
.build/release/Veu --preview some-recording.wav     # what the live text shows every 0.6 s
.build/release/Veu --speakers                          # can Veu mute this Mac's speakers? (0.3 s test)
open -n -W ~/Applications/Veu.app --args --echo-test /tmp/echo.txt   # with a video playing: normal vs echo-cancelled
.build/release/Veu --lecture long-recording.wav           # lecture mode: 5-minute pieces, timestamps
.build/release/Veu --join previous.md part.md             # add a lecture part to another (changes the files!)
.build/release/Veu --ask "question" ["selected text"] [--then "follow-up"] [--screen picture.jpg]   # what Ask Veu answers, with your settings
.build/release/Veu --render-pane ai out.png [--online]     # a settings tab as a picture (ai or conversations)
.build/release/Veu --clean "um so I I think we should go"
.build/release/Veu --clean "Dear John, new line thanks. Best, Eloi" --email   # line breaks
.build/release/Veu --correction "Estimada Clàudia" "Estimada Claude"   # would Veu offer to learn a word?
.build/release/Veu --confidence some-recording.wav --fix "Claude=Clàudia"  # how sure Whisper was of each word
tools/check-strings.sh                                    # every text has a Catalan translation
.build/release/Veu --ai qwen3.5:2b casual "hey are you coming tonight"
defaults write local.veu.app testHooks -bool true    # developers only: allow the test links below
open -g "veu://transcribe?file=/full/path/to.wav"     # full path, pastes where the cursor is
```

## Credits

- [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and ggml by Georgi Gerganov and contributors (MIT), and OpenAI's Whisper model (MIT).
- [FluidAudio](https://github.com/FluidInference/FluidAudio) by Fluid Inference (Apache 2.0) tells voices apart, with models by pyannote, WeSpeaker and BUT Speech@FIT (CC BY 4.0). Veu includes a cut-down copy, see `Vendor/FluidAudio`.
- Ideas from [VoiceInk](https://github.com/Beingpax/VoiceInk), [boringNotch](https://github.com/TheBoredTeam/boring.notch) and Wispr Flow. No code was copied from these.
- See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for the bundled libraries.

## License

[MIT](LICENSE)
