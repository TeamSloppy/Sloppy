# Sloppy Desktop Companion

A separate macOS 26 app for requesting agent help at the mouse pointer. It has its own bundle identifier and does not enable computer control inside the sandboxed App Store client.

## Run locally

Build Sloppy Core with the `/v1/desktop-computer` endpoints and run it as usual. Then run:

```sh
./script/run_desktop_companion.sh
```

Use `--preview` to inspect the sphere and chat without connecting to Core. A normal launch automatically connects to the local instance configured in the Sloppy desktop app. Companion reads the desktop app's persisted connection preferences and reuses its Keychain-backed sign-in, including the exact host name and TLS fingerprint. There is no separate URL, username, password, or token form. If the desktop currently uses a remote server, Companion uses a saved local server or asks you to select one in Sloppy. Reconnect reloads credentials saved since the last attempt. Companion does not launch another Core process.

The menu-bar item opens settings, shows/hides the panel, and stops the agent. The persistent **Desktop Companion** chat appears in Sloppy's regular session list. Use **Open Sloppy** to sign in there, then **Reconnect** in Companion if necessary.

## Interaction

The orb uses a native Metal translation of the generated Aura WebGL shader: 20 volume samples, flowing cyan/blue/pearl ribbons, soft bloom, and grain. `MTKView` renders a transparent surface at 24–30 fps. It stops its display loop when hidden and shows a static frame with Reduce Motion. Voice amplitude comes from Companion's existing native recorder; the current recorder provides a volume level, so the shader's three frequency inputs use that same level. No browser or separate microphone capture is involved.

- Press **Option + Space** to open the action ring at the pointer. Click an action, press Escape to close, or press Option + Space again to dismiss it. Either Option key works; the Space is consumed instead of inserted into another app. This shortcut remains active when additional modifier gestures are enabled.
- The **Actions** button (four dots) below the orb, the orb's context menu, and the menu-bar item also open the ring. Use the Write button to open the composer directly.
- Enable **Modifier key gestures** in settings for additional controls: tap right Option or right Command to write, quickly double-tap the same modifier to hide, or hold it for 250 ms to open the action wheel. Move toward an action and release to select; release in the center to cancel. Ordinary keyboard/mouse combinations cancel these modifier gestures and continue normally.
- Select an area, capture a window, type a prompt, or record voice. Voice is transcribed into an editable draft before sending.
- The composer has one action button: Voice for an empty draft, Finish during recording, and Send when text is ready. Opening Sloppy hides the companion panel without interrupting the agent. Settings remain available from the menu-bar item and the orb's context menu.
- The orb sits in the center above a compact composer capsule. The + button selects a screen area; the circular primary action becomes a blue send arrow when text is ready. After a successful submission, the input folds into a small Write / Voice / Actions toolbar and a separate response bubble appears above the orb. History, Open in Sloppy, Settings, and Hide are available from the orb's context menu.
- Click the orb to expand/collapse, drag the orb or chat header to move its native window, or hide it from its menu. The chat uses system Liquid Glass and measures its content height. Hiding never interrupts an agent run. Stop revokes local commands immediately and interrupts the Core session.
- The settings allow choosing the shortcut mode and target agent. In modifier gesture mode, select left or right Option and enable/disable the additional right Command trigger.

Screen capture and microphone permissions are requested only when used. Option + Space uses a system global hotkey. Accessibility enables modifier key monitoring, semantic context, and computer input. Companion panels are excluded from captures. Rectangles use screen points; screenshot dimensions and per-axis scales describe the pixel mapping. Region selection stays on one monitor.

## Computer routing

The companion initiates authenticated requests to Core, polls for commands, and submits results. It does not expose a local control server. Every binding includes a random connection ID, stable device ID, agent ID, and session ID. Core durably remembers session/device assignments; expired or disconnected connections fail rather than execute on Core's host. Commands are serialized, expire, and are never automatically replayed after uncertain delivery.

The bridge accepts `computer.click`, `computer.type`, `computer.key`, `computer.screenshot` and `computer.open_app`. The latter accepts an exact installed app name or bundle identifier in Applications or Utilities on the bound Mac. It cannot run commands, open documents or fall back to the Core host. An agent's normal tool policy and approval flow still apply. Screenshots returned to tools describe display coordinates and scale; clients must not interpret cropped image pixels as absolute screen coordinates.

Full display captures use one pixel per macOS screen point. Add the
display origin when translating a display-local target to a global click.
Window and region captures carry their own scale and origin.

`computer.type` requires focus in an editable field in the foreground
application. The Companion verifies the inserted range locally and returns
`textVerified` and the character count. If the editor hides its selection
or the result cannot be confirmed, inspect the destination before trying
again. The command does not overwrite the clipboard.

Delegated/forked sessions inherit the original-device restriction. In this first version, computer actions run in the connected parent chat; a delegated session without its own companion connection fails instead of controlling Core's computer.

## Distribution

Release this app independently with Developer ID signing, Hardened Runtime, notarization, and a stapled ticket, packaged in a DMG or ZIP. The local run script builds an unsigned development app. It does not publish or produce a notarized release. Do not add an executable downloader/installer to the App Store client. The companion integration must be disclosed to App Review; App Store acceptance is not guaranteed by this architecture.

## Sloppy Live

Use the full macOS installer (.pkg) to install **Sloppy.app**, **Sloppy
Desktop Companion.app** and **Sloppy Live.app** together. If you already have
the client, you can instead put both apps from the SloppyLive ZIP in
Applications. The client-only Sparkle ZIP does not include Companion.
Drag Sloppy Live to the Dock for quick access.

The Dock app reuses the running Companion or starts it when needed. It has
no microphone or screen recording permissions of its own. Quitting the Dock
app closes the Live panel it opened. The menu bar Companion stays available.

The full Sloppy window can stay closed. Set up a local instance and sign in
once before using Live. Keep Core running on the selected local address.

Open **Sloppy Live** from Applications or use **File → Open Sloppy Live** in
the Mac client. Once Companion is running, **Control-Shift-L** opens Live.
On first use, pick a **Live model** from the connected Core. If your
ChatGPT connection offers GPT-6.1 Terra, Live suggests it with **Low**
reasoning when supported. Otherwise choose a model from a connected
provider or select **Use agent settings** to keep automatic routing.
Only models that advertise reasoning show the effort picker.
The selection applies to voice and typed requests in the Live panel.
Ordinary chats and Magic Pointer retain their own settings.

Click **Continue** if local models are missing. Select **Set up Live**
to download them or **Skip** to keep your existing speech engine.
Click **Start listening** or the microphone and allow microphone access
when prompted. Setup never starts recording by itself. Subsequent
invocations from the shortcut start listening once the choice is validated.

Click the mascot in Live or use **Settings… → Sloppy Live** in the
Companion menu bar to change the model. Mute before changing it, then
click **Save for Live**. Choices are separate per local instance, account
and agent. Refresh the list after connecting a new provider. If a saved
model is missing when Live reopens, choose another before sending.

Repeat the global
shortcut in Companion to close Live. You can also use its menu or the orb's
context menu, the cursor button in the Mac sidebar or **File → Open Sloppy Live**.
Both apps must include Live support. Opening an ordinary external
`sloppy-live://open` link shows the panel muted. If macOS cannot identify a
warm launch as coming from Sloppy, press the microphone once.

Live uses the agent and local session selected in Companion. Allow Microphone
for **Sloppy Desktop Companion** on first use. macOS remembers that decision.
If you previously denied it, use **Microphone settings** in the panel and
select **Try again** after changing access. While the white mic is active, every
detected phrase, including ambient speech, can become a command. Live waits for
1.4 seconds of silence before sending. The ring in the microphone button
resets when you resume speaking. To change the delay, mute Live and open
**Settings… → Sloppy Live → Pause before sending**. Choose **Quick** for
0.55 seconds or **Long pauses** for 2.5 seconds. You can keep talking while the agent works. A second
phrase goes to the same session and can steer the run. The panel shows the
recognized text, a level meter and selectable replies. There is no spoken
reply. You can still type and press Return.

- Click the microphone to mute or resume. Muting discards unsent audio.
  Already submitted work can continue. **Stop** interrupts work and mutes.
  **Escape** closes the panel. Closing a running Live turn revokes local control.
- Tool approvals and requests for input pause listening. Resolve these in the
  panel. Voice never substitutes for explicit approval.
- In Companion settings, **Live transcription → Automatic** uses local
  whisper.cpp with an installed Sloppy model when available. It works with
  Siri and Dictation turned off. Otherwise it uses on-device Apple Speech.
  Hover over the active microphone to check the engine.
  The local Whisper path includes [Silero VAD 6.2](https://huggingface.co/ggml-org/whisper-vad/blob/9ffd54a1e1ee413ddf265af9913beaf518d1639b/ggml-silero-v6.2.0.bin).
  It removes non-speech audio before decoding and skips turns with no speech.
  The detector runs on this Mac and needs no separate download. It cannot
  distinguish your voice from a nearby conversation or a video.
- **Apple Speech** needs Speech Recognition access and may require
  [Dictation in Keyboard settings](https://support.apple.com/guide/mac-help/mh40584/mac).
  The error panel links to the relevant system setting. **Sloppy Core** is
  opt-in and sends voiced audio to Core's configured provider, which may be
  a cloud service. Mute before switching engines.
- The window button can pin one visible window. Search by app or window
  title, or scroll through the list. Hover over a row to see the full title.
  Only changed snapshots are attached to spoken turns. Click the sharing indicator to unpin. Closing Live
  clears sharing. The separate computer tools keep their own permissions and can
  still request a screen capture. Sharing a window does not restrict tool access.

### Optional local models

The release installer and Live ZIP include universal whisper.cpp and
llama.cpp helpers. No Homebrew setup is needed on the user's Mac.
**Set up Live** fetches [Whisper large v3 turbo Q5](https://huggingface.co/ggerganov/whisper.cpp/blob/main/ggml-large-v3-turbo-q5_0.bin)
(574 MB) and [Qwen3 1.7B Q8](https://huggingface.co/Qwen/Qwen3-1.7B-GGUF)
(1.83 GB). The models are stored under `~/.sloppy/models/whisper` and
`~/.sloppy/models/live`. Completed chunks can be resumed. A file is
activated only after its full SHA-256 digest matches the pinned version.
**Verify models** checks installed files without downloading a replacement.
An explicit speech engine choice is preserved. Choose **Use local Whisper**
to switch from Apple Speech or the Core provider.

For development builds, use `SLOPPY_EMBED_LIVE_ENGINES=1` with
`ClientNative/script/build_desktop_companion.sh` (requires CMake) or install
the two CLI tools with Homebrew. To disable the local app classifier, move
the Qwen file out of its folder and restart Companion.

The local process warms up when Companion connects to a compatible Core,
uses a private Unix socket and keeps the model in memory until Companion
quits or reconnects. Muting closes the microphone and stops Whisper.
With local Whisper selected,
a successful shortcut sends only the target bundle ID to the session tool
endpoint. Core still applies its tool policy and approval settings.
The launch result is shown in Live. The agent doesn't receive a separate
chat message for this shortcut.

The shortcut covers Apple apps in `/System/Applications` and the Apple app
cryptex, including Safari. Use the exact app name in English or the
transcription locale. Launching Safari does not require the Safari extension.
Reading or controlling its tabs through the Safari bridge does.
A shared window, running task, ambiguous name, uncertain classification,
unavailable model or older Core uses the normal agent path, which can use
cloud quota. A failed launch is never retried as a second agent request.

### Cursor and window sharing

The cursor travels along the line from its previous tip to the target, with
duration based on distance. The pointer and composer are excluded from
Companion captures. Reduce Motion disables travel and pulses.

To inspect the panel without microphone, Core or a paid provider, launch the
debug Companion with `--preview --preview-hands-free`. The preview feeds
synthetic samples to the actual voice activity detector and uses scripted
transcription and reply callbacks.

## Magic Pointer

Magic Pointer is enabled by default. Double-tap **Left Option** (two short complete presses, at most 300 ms apart) to start a voice conversation across macOS apps. Move the pointer while speaking: a soft blue Metal ribbon follows it and fades over 900 ms. The overlay is nonactivating and click-through; the system cursor remains available. Normal clicks, dragging and scrolling continue in the working app.

Repeat the double tap to close the conversation and submit the current nonempty voice turn. **Escape** cancels the current unsent turn and closes the overlay. Closing the voice mode leaves accepted agent work running; **Stop Agent** also interrupts the session and revokes local computer commands. The menu bar provides **Magic Pointer**, **Finish utterance**, and the existing chat/actions/settings entries.

While enabled, Left Option is reserved for Magic Pointer: it does not also invoke the legacy single-tap composer, hold wheel or double-tap Hide action. Option+Space and the other configured modifiers remain available. Choosing another action from the action ring cancels the current voice mode. Disable Magic Pointer in settings to restore the existing modifier behavior.

The conversation uses sequential turns: recording → transcription → the selected agent → a local Apple speech reply → listening again. Recording pauses during the agent's work and speech playback. A sustained voice level followed by 800 ms of silence ends a turn; empty bounded recordings are discarded. Settings control spoken replies and the speech language. This version does not provide full-duplex voice interruption.

Each submitted turn contains the transcription, its full timestamped pointer path, up to four clean screen frames with separately annotated copies, and available AX element context. The visual tail's lifetime does not limit the archived path. Raw path metadata is uploaded as JSON; normal Core attachment context gives the agent the file paths for `files.read` or structured parsing. Screen and document content is labeled untrusted. Normal agent tool policies and approvals continue to apply.

Frames describe their screen rectangle and actual resized image dimensions/scales. Display changes create a new geometry revision and path segment; points from another revision are never painted onto a frame. Frame selection preserves the beginning and distinct recent targets, with omissions reported in the metadata. JSON is bounded to 256 KiB and the complete attachment set to 8 MiB.

The companion uses separate recorders for composer dictation and Magic Pointer so cancellation of an older voice callback cannot stop a new composer recording. Failed transcription or local validation retains the turn for an explicit retry in settings. A submission with an uncertain HTTP result is retained but never automatically replayed; inspect the chat first, then discard the pending turn before starting another conversation.

On first use macOS may request Accessibility, Screen Recording, Microphone, Speech Recognition for local fallback, and Keychain access to the existing Sloppy sign-in. The development bundle is unsigned; macOS can request Keychain access again after its executable changes.

### Native visual preview

```sh
./script/run_desktop_companion.sh --preview-pointer
```

This opens a native Metal reference window without connecting to Core, recording the microphone or capturing the desktop. The debug app also supports `--pointer-snapshot-path /absolute/path.png` together with `--preview --preview-pointer`: it saves its own reference window and a JSON report of GPU frames and actual overlay window properties. The report exercises the gesture router directly; it does not prove a physical global keyboard gesture.

## GitHub builds and updates

The `Desktop Companion` workflow tests and builds a universal macOS ZIP on relevant pushes and pull requests. Its development artifact uses build number 1; it is not a signed release feed. Tagged `v*` releases use the release workflow's build number and publish:

- `SloppyDesktopCompanion-macos-<version>.zip`
- `companion-appcast.xml`
- entries for both files in `SHA256SUMS.txt`

Companion embeds Sparkle and reads its own channel at `https://github.com/TeamSloppy/Sloppy/releases/latest/download/companion-appcast.xml`. The existing public Ed25519 key is embedded in the app; the existing `SPARKLE_PRIVATE_KEY` GitHub secret signs update archives through the appcast generator. Main Sloppy Client keeps its separate `appcast.xml`. The current release publication gate is preserved.

The menu bar includes **Check for Updates…**. Automatic checks are enabled; Sparkle manages the user's download/install preferences. Checks and relaunch are blocked while a conversation, agent task or pending interaction is active. Application shutdown stops local capture/control before an update relaunch.

Build locally with:

```sh
./script/build_desktop_companion_release.sh 0.1.0 /absolute/output/directory
```

The script verifies both architectures, bundle ID, version and embedded Sparkle before packaging. Set `COMPANION_SIGNING_IDENTITY` to a Developer ID Application identity to sign the app and nested Sparkle code. The existing GitHub repository currently supplies the Sparkle archive-signing secret; Developer ID certificate provisioning and notarization are separate distribution setup. An EdDSA-signed archive does not by itself prove Developer ID signing or notarization.

To generate the Companion feed using the same tools as the main client, set `SPARKLE_APPCAST_FILENAME=companion-appcast.xml` when running `script/generate_sparkle_appcast.sh`. Keep exported private key files outside the repository; never commit them.
