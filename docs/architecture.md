# Architecture

Afterimage uses a ports-and-adapters pattern. `lib/domain/recorder_contracts.dart`
is the seam: the batch engine talks only to `ReplayMonitorPort`, `MenuInputPort`,
`ObsRecorderPort`, `OutputOrganizerPort`, `SummaryWriterPort`, `FrameCapturePort`,
`ScreenGuardPort`, and `ReplayClock`.
Nothing in `lib/domain` or `lib/services/replay_batch_engine.dart` touches
`dart:ffi`, process memory, or a socket. Add a capability by extending a
contract, not by reaching into an adapter from the engine.

## Domain

The Domain (`lib/domain/`) is pure data and one algorithm.
`lib/domain/replay_batch.dart` holds immutable snapshots, timing, progress, event,
and batch result types, plus `ReplayCompletionDetector`.

The detector decides whether a replay is over from noisy snapshots. It requires
observed frame movement before a battle counts as started, then ends on
match-result event `15`, on `absentPollsRequired` consecutive missing reads, or
when a player holds the match-win action (`107`, `CmnActMatchWin`) for
`matchWinHoldWindow` (20 s) of consecutive battle samples. Event `15` lasts
about one frame and some replays never raise it, while the battle stays in
memory under the post-replay menu and its frame can keep advancing. In 126
completed replays the win pose never dropped once it appeared and the replay
always ended within 14.7 s of it, so the 20 s hold only ends replays the event
missed. A frozen frame without the win pose is a pause, not an ending. This mirrors the separate
`ggst-replay-recorder` reference and is deliberately conservative; loosening it
silently truncates recordings.

## Engine

`lib/services/replay_batch_engine.dart` owns the batch state machine over
`ReplayBatchState`. It drives per-replay recording (`VideoMode.separate`) or one
recording per batch (`VideoMode.combined`). The interface offers combined video
or `VideoMode.none`; the separate path remains a supported engine capability
with its own tests, but nothing in the UI selects it. `SummaryWriterPort` is its checkpoint
sink.

In `VideoMode.none`, the engine captures frame data without using OBS or the
output organizer. The controller supplies a throwing OBS port so accidental
OBS calls are visible errors, and screen checks are off in this mode.

The engine injects a monotonic `ReplayClock`, so timeout, polling, failure, and
stop behavior can be tested without waiting in real time. It explicitly connects
and closes OBS in its lifecycle and does not let close errors replace the
primary `ReplayBatchResult`. Optional frame capture begins after `battleStarted`
and ends before the result delay; capture failures are diagnostic-only and never
change replay or recording outcomes.

When screen checks are enabled, `ScreenGuardPort` verifies the replay-list
header before the first confirm and the View Replay highlight after opening the
replay menu, before the second confirm. Checks poll through `ReplayClock`; OBS
screenshots and user-taught BMP references stay in the adapter layer. A failed
or unavailable screen check never sends the next key.

## Platform adapters

The platform adapters implement the contracts twice, once per operating system.
`createPlatformNativeRecorderBackend` in
`lib/services/platform_native_backend.dart` selects the runtime backend. Each
set includes `*_process_memory.dart`, `*_replay_monitor.dart`,
`*_menu_input.dart`, and `*_native_backend.dart`.

The process-memory adapters use a read-only pattern scan for the `GWorld`
pointer, then a fixed offset chain to frame and event data.

The Linux adapter lives in `lib/services/linux_process_memory.dart`,
`linux_replay_monitor.dart`, `linux_menu_input.dart`,
`linux_evdev_controller.dart`, `linux_frame_capture.dart`, and
`linux_native_backend.dart`. Frame capture owns a separate read-only memory
session in a background isolate and writes raw frame rows to per-replay JSONL
sidecars. It also locates the replay manager, records each seat's replay
stream position on every row, and writes both seats' raw replay input words
once before the footer; a missing manager only leaves those fields empty. It uses
read-only process memory, targeted gamescope XTest input, and an existing
controller evdev node selected from the processes in GGST's Wine prefix. See
[`linux-runtime.md`](linux-runtime.md) and
[`linux-controller.md`](linux-controller.md) for runtime packages, safe
process-memory permission troubleshooting, and controller setup.
The live capture watcher runs in its own read-only isolate, detects games from
the replay-manager write head, and uses throwing input and OBS ports. It writes
frame-only session summaries and starts the finder once after a nonempty session.
When a read fails it waits up to five seconds for the game process to disappear;
a closed game then ends the set normally instead of as an error.

The Windows adapter lives in `lib/services/windows_process_memory.dart`,
`windows_replay_monitor.dart`, `windows_menu_input.dart`, and
`windows_native_backend.dart`. Windows keyboard input uses `SendInput` behind
the activation step in `windows_game_focus.dart`, plus an optional
Xbox-compatible virtual controller in `windows_virtual_controller.dart` over the
FFI shim built from `windows/runner/afterimage_controller.cpp`. See
[`windows-runtime.md`](windows-runtime.md). Native Windows builds are compiled
by GitHub Actions because this Linux development machine cannot perform a real
Windows build locally.

Before every key, `WindowsGameActivator` checks that the foreground window
belongs to the GGST process and otherwise asks Windows to bring the single
visible unowned GGST window to the front. A press that cannot confirm this sends
no key. `SendInput` then rechecks the foreground process at key-down. The port
is not an `InputSafetyPort`, so focus is required only at a key press and not
while a replay plays. The `PostMessageW` adapter in
`windows_window_message_input.dart` stays in the source for its tests and for
finding the game window, but it is not the production keyboard route: on a live
Windows run GGST did not act on posted keys. Key delivery is not game
acceptance; the engine's frame-progress checks remain the recording acceptance
signal.

## Pure-Dart services

Platform-neutral services live in `lib/services/` and are directly testable:

- `lib/services/obs_websocket_recorder.dart` is a small OBS WebSocket v5 client.
  It subscribes to output events and keeps StopRecord serialized until both
  its response and the matching RecordStateChanged stopped event arrive, in
  either order. A bounded timeout closes the connection without releasing a
  possibly unfinished recording to the output organizer.
- `lib/services/obs_screen_guard.dart` captures read-only OBS thumbnails,
  compares the required RGB regions with user-taught references, and stores the
  original BMP bytes beside `preferences.json`. `lib/services/bmp_image.dart`
  decodes supported BMP variants without a package dependency.
- `lib/services/obs_config_discovery.dart` reads native Linux, Flatpak Linux, and
  Windows config locations without writing credentials to disk or logs.
- `lib/services/setup_service.dart` searches Steam manifests and configured library folders,
  including Flatpak Steam on Linux, then scans the matching Proton save
  locations. User-selected game and replay folders take precedence and setup
  checks do not modify them.
- `lib/services/output_organizer.dart` performs collision-checked moves.
- `lib/services/summary_writer.dart` writes durable JSON checkpoints.
- `lib/services/batch_output_directory.dart`,
  `lib/services/output_directory_preflight.dart`, and
  `lib/services/recorder_preferences.dart` provide platform-neutral output and
  preference services.

The optional sequence finder is another process boundary. `FinderPort` in
`lib/domain/finder_contracts.dart` exposes only the detached batch-start action;
`LinuxFinder` owns the Linux command (`scripts/lab_sequences.py` in the finder
checkout), finder path, minimal `PATH` addition, and `run.log` redirection.
`NotesRepository` reads the finder's `sequences.json` files and performs the only
writes: the StriveLabs recordings Suji saves. `RecorderController` starts the
finder only after a completed Linux batch has produced at least one frame-capture
sidecar, so finder failures cannot change the recording result. Windows keeps the
sequence entry points hidden because this adapter is Linux-only. Code names still
say "notes" from the page the sequence list replaced.

The coach is a second, optional boundary, `CoachPort`, which `LinuxFinder` also
implements. The shell offers the Coach tab only when `scripts/coach_refresh.py`
exists. That script runs detached after every own batch, after a verdict, and on
request; it queues on its own lock. `CoachRepository` only reads
`out/coach/coach.json`, `refresh.json` and the clips. Verdicts go through
`scripts/coach.py feedback` and are kept in the repository object until the
document carries them. `CoachPage` polls while it is on screen.

`NotesRepository.list` parses the set lists in an isolate and reuses entries
whose modification time is unchanged.

Afterimage never writes the finder's documents under `out/`; the detached
commands only redirect their logs there. Save writes a recording
atomically (hidden temporary file, then rename) to `<batch>/recordings/` and, when
the finder found StriveLabs and its `ue4ss` folder still exists, to StriveLabs'
`recordings/` folder. A recording file name must be a plain `.txt` name; anything
with a path separator or a leading dot is refused. The game itself is never
written. Clip playback is behind `NotesClipPlayerSession`, which keeps media_kit
and libmpv out of widget tests and disposes a session when its player leaves the
scroll viewport or its page closes. The page keeps at most one player open, under
the sequence row that opened it; opening another row disposes the previous one.

## Presentation

The Presentation layer (`lib/presentation/`) is a `ChangeNotifier` view model
plus widgets. `RecorderController` is where the start and stop lifecycle guards
live.

There is one screen. `WorkspaceScreen` switches on `RecorderController.phase`,
which is `checking`, `blocked`, `ready`, `running`, or `done`, and renders the
matching view from `lib/presentation/views/`. Readiness is stated in exactly one
place, `PhaseIndicator`. It used to be derived independently in eight, which is
how the same fact came to be displayed three different ways.

`RecorderController.blockers` returns typed `RecorderBlocker` values, not
strings. Each one carries an id, a short label, a sentence, and the single
action that resolves it, and `RecorderBlockerId` declaration order is the
priority order that decides which blocker leads. Adding a new precondition means
adding a blocker there, never disabling a button in a widget. The recording
support check needs the running game, so it is left out while the game is
missing or closed.

`lib/presentation/replay_timeline.dart` turns the engine events the controller
already collects into a row per replay, and collapses the twelve
`ReplayBatchState` values into the four phases a person needs to see.

## Invariants that the code enforces on purpose

Several of these look like defensive noise until you change them and a test
turns red. They come from `AGENTS.md`'s safety boundaries.

- **Start stays locked** until every required `SetupCheck`, the OBS connection for video modes,
  the readiness of the selected input mode, and the output folder all pass.
  There is deliberately no default output folder, so an empty one keeps
  recording locked rather than Afterimage choosing where to write video.
- **The interface never records a promise as a fact.** Confirmation checkboxes
  that only stored what the user claimed, about picture and sound and about the
  highlighted replay, were removed. Afterimage cannot read the game's menu
  cursor and does not measure OBS audio, so it states what the Start action will
  do and lets the engine's `startTimeout` catch a wrong cursor on the first
  replay.
- **Setup checks are read-only.** They locate the game, replays, and OBS without
  creating, editing, or deleting anything, and every blocked check must explain
  how to resolve it.
- **Process memory is read-only.** `process_vm_readv` first, then
  `/proc/<pid>/mem` opened read-only as fallback; no write descriptor or write
  API is exposed.
- **Frame capture is optional and off by default in video modes, and required in frame-data-only mode.** It reads raw values only,
  runs away from the UI and replay-monitor loop, and a capture error is recorded
  as a diagnostic without failing or truncating the replay or its OBS recording.
- **A failed or unavailable screen check never sends the next key.** The
  optional screen guard is off by default and needs both user-taught screen
  references before it can be enabled for a batch.
- **No silent input fallback.** An unavailable controller reports itself and
  keeps recording locked. It never degrades to keyboard.
- **Nothing is overwritten.** The organizer moves with collision-checked names
  and leaves the source in place when a move cannot complete. A failure or a
  stop preserves whatever OBS already produced as a partial output. A batch
  never starts while OBS is already recording.
- **Each batch gets a fresh directory** reserved atomically by
  `BatchOutputDirectory`, so fixed `replay_NNN` names cannot collide across
  runs. `summary.json` is checkpointed by temp-file rename, guarded by an
  exclusive `summary.json.afterimage.lock` so two Afterimage batches cannot
  checkpoint into one folder.
- **Credentials never reach disk or logs.** `recorderPreferenceKeys` is an
  allowlist and excludes the OBS password; `ObsConnectionService` keeps it in
  memory only.
