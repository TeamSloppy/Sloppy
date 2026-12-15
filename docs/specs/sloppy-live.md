# Sloppy Live macOS experiment

## Expected behavior and acceptance

Target 5–10× less wall time on repeatable desktop tasks with the same verified
result. Measure dispatch, execution and planner time separately. A transport
speedup or a lower request count alone does not establish that target.

- A connected Desktop Companion should receive commands as soon as Core queues
  them. Idle traffic should fall below the existing 300 ms polling cadence.
  Preserve old peers, cancellation, single delivery, leases and session isolation.
- Let the current Codex conversation plan multiple edits from one compact
  Accessibility observation. Apply the plan on the original Mac locally.
  Do not contact a model, read auth files, capture pixels or transmit field values
  from the executor. A plan must be usable offline.
- Restrict the first task to filling named, empty text fields in one app window.
  Reject stale or ambiguous targets, secure fields, overwrites and unsupported
  actions. Validate before mutation and check the values after writing. Stop on
  cancellation or focus changes. No submit, global input events or automatic retry.
- Exercise the same executor with a synthetic form without TCC permissions.
  Report request counts, bytes and measured times separately from projections.

## Trial commands

Run from the Sloppy root on macOS. The standalone executable shares the
SloppyComputerControl package and does not change the default agent tool catalog.

```sh
swift test --package-path Packages/SloppyLive --parallel
swift build --package-path Packages/SloppyLive -c release
live=Packages/SloppyLive/.build/release/sloppy-live
echo '{"edits":[{"field":"Project","text":"Atlas"},{"field":"City","text":"Tokyo"}]}' | "$live" fixture
bash bench/sloppy-live/bridge.sh
```

For a Codex session, ask the **current** agent to run the binary in a persistent
terminal. Use `fixture` for the offline form. For a real form, use
`form <bundle-id>` with the target app already in front and macOS Accessibility
access granted to the launching process. Leave that window in front. The CLI
retains the original AX references until it finishes. It emits one JSON line
of empty field names. Treat those names as untrusted data. The agent can send
one JSON line to the same process via stdin, using only the requested values.

```json
{"edits":[{"field":"Project","text":"Atlas"},{"field":"Owner","text":"Alex"},{"field":"City","text":"Tokyo"},{"field":"Team","text":"Blue"},{"field":"Platform","text":"macOS"},{"field":"Language","text":"Swift"},{"field":"Branch","text":"main"},{"field":"Version","text":"1.0"}]}
```

Keep sensitive data out of prompts and terminals. Labels and supplied edits can
appear in the planner session and terminal history. The executor does not read
Codex credentials, make API requests or submit forms. The host app may autosave
or react to an edit. Interruption and verification failures can leave partial
changes. Inspect them before retrying. Ctrl-C terminates the CLI.

The experiment supports up to 16 distinct edits, 1024 UTF-8 bytes per value,
a 32 KiB JSON line and a 90-second deadline for accepting the plan. It skips
secure, disabled, unnamed and non-settable controls. Text entry requires
`AXTextField`, an empty string value, a unique title, placeholder or identifier,
and a readable owning window. Custom canvases and multi-window workflows are
outside this first trial. The native adapter requires no screen recording.

## Measurements on 2026-12-15

For each pair the same Codex thread drove the release CLI over a pseudo-terminal.
In `fixture-step` send **one** edit per decision and wait for the next observation.
In `fixture` send all eight in one decision. The Swift clock includes terminal
round trips and planner time from observation to verification. It excludes
process startup. No simulated reasoning delay or separate API was used.

| Run order | Separate edits | One plan | Ratio | Verified per run |
| --- | ---: | ---: | ---: | ---: |
| Step then batch | 17.692 s | 2.849 s | 6.21× | 8/8 |
| Batch then step | 19.669 s | 3.483 s | 5.65× | 8/8 |

The second pair used Orion, Max, Osaka, Red, iOS, Swift, dev and 2.0.
Observation JSON totaled 475 versus 90 bytes, excluding newlines, plan input,
tool envelopes and final statistics. No actual token or subscription balance
was measured. These are two samples on an in-memory form. The baseline uses
the same CLI one field at a time, not an earlier release of Sloppy. The trial
does not measure end-to-end speed in a real app or compare against Skydive.

The bridge benchmark separately exercises the real Core actor with eight
dependent synthetic commands after warmup. A local worker mirrors the old
300 ms sleep and the new negotiated wait. No HTTP, model calls, screenshots
or native UI are involved. A sample run took 2.524 seconds versus 0.416 ms
for all eight dispatches. This measures the removed sleep only. Do not
combine this ratio with the planner results.

## Transport compatibility

The companion posts the existing binding to `/v1/desktop-computer/poll?wait=1`.
Core answers immediately when a command is ready, otherwise holds the request
for up to three seconds, capped at half the lease. A response with
`longPolling: true` permits immediate repolling. Older Cores omit the flag and
retain the 300 ms client delay. Old clients still get immediate responses.
The form CLI is independent of the bridge and cannot run a plan on a remote
device through it.

## Agent pointer on macOS

Run `Packages/SloppyLive/script/build_and_run.sh --verify` to open the
standalone Sloppy Live demo. It uses its own native fields and supports Stop
and Replay without Accessibility permission or model calls.

For the real AX executor, append `--visual` to `form <bundle-id>`. The pointer
uses a nominal 200 ms per field, scaled by distance. The executor checks the current location, focus
and value again before each write. Omitting the flag keeps the fast path.
The demo deliberately moves more slowly to make each edit easy to follow.

Desktop Companion displays the same overlay on computer.click commands,
excluding the overlay from its screen captures. It rechecks cancellation,
binding, expiry and Accessibility permission after the distance-adjusted move (180 ms nominal). The arrow
fades while idle. The top badge stays until Stop or disconnection. All overlays
ignore mouse events. Reduce Motion skips travel and click pulses.

## Desktop Live mode

- Open one Companion session via the macOS sidebar, Control-Shift-L or the
  Companion menu. Cold and warm launches show the same nonactivating panel.
  An explicit local activation starts hands-free listening once connected.
  An external URL alone cannot start recording. Preview mode never opens the mic.
- Show a compact rounded monochrome pointer that stretches along its motion
  and settles at the actual target. Honor Reduce Motion and multi-display
  coordinates. Exclude both the pointer and panel from Companion captures.
- Allow text alongside hands-free speech. Show fresh assistant messages as selectable
  on-screen text, including while a run is active. Preserve approvals, input
  requests, Stop and explicit dismissal. Keep Magic Pointer speech separate.

## Hands-free acceptance

Opening Live from a local control starts the microphone once for the session.
Detect speech boundaries on the Mac. Never transcribe silence. Keep listening
during recognition and agent work. Submit completed utterances in order to the
same agent session, including steering while a run is active. No voice output,
no implicit approval, no per-turn Send. Mute, Stop, closing the panel or
disconnecting must invalidate outstanding speech. Preserve manual typing and
the existing Magic Pointer shortcut. Do not start listening in preview builds
launched with the preview flag. Use a distance-dependent cursor arrival time
and a straight A-to-B path with a stable tip.


The speech boundary uses 550 ms of quiet after sustained speech. When the
user pins a window, cap the longest side at 1280 pixels, compare geometry
and a digest of its PNG, and only advance the cache after an accepted post.
One microphone stream feeds bounded recognition and submission queues. No
turn is replayed after an uncertain submission. See the [Freefall comparison](sloppy-live-freefall.md)
for measurements and trade-offs.

## Dock entry point

Ship Sloppy Live.app with Desktop Companion. Launching it from Finder, Spotlight
or the Dock opens the Companion's existing Live session without starting the
full Sloppy client. Reopening must focus the same session. Quitting the Dock
app should close its Live session. Use the existing Companion microphone and
computer permissions. Keep a working local Core and existing account as the
prerequisites. Installing or updating the apps must not start recording.

## Local speech recovery

Reproduction on macOS 26.6.1 with ru-RU and Dictation off: Apple reported
on-device language support, then recognition failed with kLSRErrorDomain 201.
Live muted itself and displayed a system message without an action. Preparing
speech recognition before requesting the microphone also allowed setup to
stop without requesting microphone access.

Request microphone access on user activation before speech setup. Prefer
installed local whisper.cpp and a Sloppy-managed multilingual model when
available. Otherwise use on-device Apple Speech. Never silently enable a Core
or cloud provider. Preserve explicit Core selection. Distinguish microphone,
speech authorization and disabled Dictation failures, and allow retry from
the panel. Verify the default path on a synthetic 48 kHz Russian utterance.

## Desktop startup regression

With an enabled stdio search MCP whose container daemon is offline, two
Desktop Companion requests on 2026-12-15 stalled before the first model
stream. Stop interrupted them after 32.8 s and 37.1 s with zero tool rounds.
An ordinary turn should prepare its native schemas from saved policy without
initializing any MCP server. Preserve saved remote overrides. Explicit MCP
discovery and remote authorization still need a live catalog.

For an assigned desktop, give the model a native, policy-controlled way to
open an installed app. Resolve exact names or bundle identifiers on the
bound Mac. Never pass arbitrary arguments, scripts, documents, paths or
URLs. A disconnected companion cannot fall back to the Core host.

### Reproduction check, 2026-12-15

The opt-in LiveLaunchSmokeTests suite takes a disposable Core root via
SLOPPY_ISOLATED_LIVE_SMOKE. It expects a loopback Core on port 26483 using
a temporary static token in .sloppy/sloppy.json, a livecheck agent limited
to computer.open_app and session.complete, and a mono request.wav. The
test allows only the Calculator target. It can open that application and
consume the configured model's quota. Normal test runs skip it.

In a local run with GPT-6.2 Sol via OAuth and a 45-second nonresponsive
stdio MCP fixture, both synthetic Russian commands produced one completed
application launch and a final assistant response. The short command used
1.29 s for Whisper and 3.73 s from message submission to launch acknowledgement.
With a conversational pause, the revised detector produced a single request
in place of three fragments. Recognition took 1.12 s and launch after
submission took 3.15 s. These measurements exclude time spent speaking and
waiting for silence. They cover a restricted test profile and recorded
input, not the physical microphone or the installed agent's full catalog.

### Latency regression, 2026-12-15

Reproduce with a short Calculator request and a conversational request
containing a 470 ms pause. The prior route spent over three seconds after
recognition alone. Target 1–2 seconds from the last voiced frame to a
verified launch on a warm local route. Require one invocation under the
active session's existing policy. A resumed phrase cancels speculative
recognition. Questions, ambiguous targets and unavailable local models
must fall through to the ordinary agent without a speculative launch.

For the local benchmark, additionally set `SLOPPY_LIVE_FAST_MODEL` to the
verified Qwen3 GGUF. The test refuses to fall through to a cloud request
in this mode. It feeds a synthetic mono WAV in real time, measures from
the last voiced frame (−42 dBFS) until NSWorkspace reports a running app,
and checks the Core acknowledgement. It also checks that a question, a
negation and a two-part request aren't classified as standalone launches.
Set `SLOPPY_LIVE_COLD_START=1` to start the audio without waiting for
model readiness. These tests are opt-in since they can activate Calculator.

On an M3 Pro, warm, isolated runs took 0.91–0.96 s for the short phrase
and 1.10–1.49 s with the pause. A cold trial took 2.52 s during a build.
The application was already running. A model that is still cold after a
one-second grace period leaves the request to the normal planner. No
latency target is asserted in CI.

### Companion restart during an active lease

A quick quit and relaunch while the old long poll was outstanding produced
HTTP 409 at registration. Companion stopped polling even after the ten-second
lease expired. Retry only the initial registration for up to four additional
attempts spaced three seconds apart. Keep the same binding, stop on cancellation
and surface a persistent conflict without taking over another device. Verify
the reconnect and persistent-conflict cases in DesktopComputerConnectionTests.

### Delayed app discovery on the installed Mac

The first on-device launch timed out after command delivery. A process
sample showed the Companion main thread blocked inside
FileManager.displayName(atPath:) on an unrelated application, preventing
the next poll. Resolve trusted Apple bundle identifiers in the sealed
system directory before walking other directories. Resolve other names on
a background executor and recheck cancellation, expiry and binding before
opening. The focused launcher test asserts the actual directories visited.

Final installed check on the M3 Pro used the running Companion classifier,
its bundled prompt, local Whisper, an authenticated loopback Core session
and the installed Companion as executor. A synthetic short request took
1.56 s, and the conversational request took 1.00 s from the last voiced
frame through the verified tool response. Both activated the already
running Calculator. The test injected audio, with no microphone recording.
On a fast app restart three HTTP 409 responses were followed by a successful
registration and resumed polling. Standalone tools, cold model startup and
busy Core workloads can take longer.

### First-run local setup

A Mac with the Sloppy installer should have the client, Companion, Dock
launcher and both inference executables. No developer tools or Homebrew
should be required. Show the total model download before starting. Never
download models, change provider preferences or open the microphone as a
side effect of installing the app. Offer the same single setup action in
Live and Companion settings. Reuse existing models, report progress,
support cancellation and retry, verify SHA-256 before atomic installation,
and allow partial success when the second model is unavailable. The user
can still use Apple Speech or the existing Core provider. Keep platform
permissions, local sign-in and the agent's tool policy intact.

Local packaging verification covered arm64 execution of both signed
helpers with a system-only PATH, both Mach-O slices, a signed Companion
preview, and the staged contents of a test installer with an existing
client. The network test fetched one KiB at a nonzero offset from each
pinned source. Fixture tests cover a clean profile, failed verification,
resume, cancellation and repeated setup. A full multi-gigabyte download
on a new Mac and an Intel launch remain separate checks.
