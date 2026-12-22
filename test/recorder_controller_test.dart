import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:afterimage/domain/recorder_contracts.dart';
import 'package:afterimage/domain/replay_batch.dart';
import 'package:afterimage/domain/setup_models.dart';
import 'package:afterimage/presentation/recorder_blocker.dart';
import 'package:afterimage/presentation/recorder_controller.dart';
import 'package:afterimage/services/output_directory_preflight.dart';
import 'package:afterimage/services/replay_batch_engine.dart';
import 'package:afterimage/services/bmp_image.dart';
import 'package:afterimage/services/obs_screen_guard.dart';
import 'support/screen_test_support.dart';

void main() {
  test('data-only ignores OBS but requires capability and replay owner',
      () async {
    final capable = RecorderController(
        backend: _CaptureAwareBackend(_RecordingCapture()),
        options: const RecordingOptions(
            outputDirectory: '/tmp/afterimage', videoMode: VideoMode.none))
      ..setSetupReport(SetupReport(checkedAt: DateTime.now(), checks: const [
        SetupCheck(
            id: SetupCheckId.obsWebSocket,
            title: 'OBS',
            detail: 'Disconnected',
            status: SetupCheckStatus.blocked,
            required: true)
      ]));
    addTearDown(capable.dispose);
    await capable.refreshReadiness();
    expect(capable.phase, RecorderPhase.ready);
    expect(capable.blockers.map((b) => b.id),
        isNot(contains(RecorderBlockerId.obsConnection)));
    expect(capable.blockers.map((b) => b.id),
        contains(RecorderBlockerId.replayOwner));
    capable
        .updateOptions(capable.options.copyWith(replayOwner: ReplayOwner.own));
    expect(capable.canStart, isTrue);
    capable.updateOptions(capable.options.copyWith(
        videoMode: VideoMode.combined,
        replayOwner: null,
        captureFrameData: true));
    expect(capable.blockers.map((b) => b.id),
        contains(RecorderBlockerId.replayOwner));
    capable.updateOptions(capable.options.copyWith(captureFrameData: false));
    expect(capable.blockers.map((b) => b.id),
        isNot(contains(RecorderBlockerId.replayOwner)));

    final incapable = RecorderController(
        backend: _FakeBackend(),
        options: const RecordingOptions(
            outputDirectory: '/tmp/afterimage',
            videoMode: VideoMode.none,
            replayOwner: ReplayOwner.own))
      ..setSetupReport(_readyReport());
    addTearDown(incapable.dispose);
    await incapable.refreshReadiness();
    expect(incapable.phase, RecorderPhase.ready);
    expect(incapable.blockers.map((b) => b.id),
        contains(RecorderBlockerId.frameCaptureUnavailable));
    expect(incapable.canStart, isFalse);
  });

  test('data-only batch does not open OBS and clears owner after finish',
      () async {
    for (final outcome in ReplayBatchOutcome.values) {
      final backend = _CaptureAwareBackend(_RecordingCapture());
      final engine = _FakeEngine();
      final controller = RecorderController(
          backend: backend,
          options: const RecordingOptions(
              outputDirectory: '/tmp/afterimage',
              videoMode: VideoMode.none,
              replayOwner: ReplayOwner.reference),
          engineFactory: (
                  {required monitor,
                  required menuInput,
                  required obs,
                  required organizer,
                  required onEvent}) =>
              engine..onEvent = onEvent)
        ..setSetupReport(_readyReport());
      addTearDown(controller.dispose);
      await controller.refreshReadiness();
      final run = controller.startBatch();
      await _waitUntil(() => engine.startCalls == 1);
      expect(backend.obsOpens, 0);
      engine.complete(ReplayBatchResult(outcome: outcome, replays: const []));
      await run;
      expect(controller.options.replayOwner, isNull);
    }
  });
  test('readiness checks each input mode and does not claim unsupported input',
      () async {
    final backend = _FakeBackend(
      inputReadiness: {
        InputMode.keyboard: const NativeBackendReadiness(
          available: true,
          detail: 'Keyboard input is ready.',
        ),
        InputMode.controller: const NativeBackendReadiness(
          available: false,
          detail: 'No virtual controller driver is installed.',
        ),
      },
    );
    final controller = RecorderController(backend: backend);

    await controller.refreshReadiness();

    expect(controller.isInputModeAvailable(InputMode.keyboard), isTrue);
    expect(
      controller.isInputModeAvailable(InputMode.controller),
      isFalse,
    );
    expect(backend.inspectedModes, containsAll(InputMode.values));
    expect(
      controller.blockers.map((blocker) => blocker.id),
      contains(RecorderBlockerId.outputFolder),
    );
    controller.dispose();
  });

  test('a second start is rejected before opening another native session',
      () async {
    final backend = _FakeBackend();
    final engine = _FakeEngine();
    final controller = RecorderController(
      backend: backend,
      options: const RecordingOptions(outputDirectory: '/tmp/afterimage'),
      engineFactory: ({
        required monitor,
        required menuInput,
        required obs,
        required organizer,
        required onEvent,
      }) {
        return engine..onEvent = onEvent;
      },
    )..setSetupReport(_readyReport());
    await controller.refreshReadiness();

    final first = controller.startBatch();
    await _waitUntil(() => engine.startCalls == 1);
    final second = await controller.startBatch();

    expect(second, isNull);
    expect(controller.error.toString(), contains('already running'));
    expect(backend.monitorOpens, 1);
    expect(backend.menuInputOpens, 1);
    expect(backend.obsOpens, 1);

    engine.complete(const ReplayBatchResult(
      outcome: ReplayBatchOutcome.completed,
      replays: <ReplayResult>[],
    ));
    final result = await first;
    expect(result?.outcome, ReplayBatchOutcome.completed);
    expect(controller.isBusy, isFalse);
    controller.dispose();
  });

  test('stop is forwarded to the active engine and terminal result is exposed',
      () async {
    final backend = _FakeBackend();
    final engine = _FakeEngine();
    final controller = RecorderController(
      backend: backend,
      options: const RecordingOptions(outputDirectory: '/tmp/afterimage'),
      engineFactory: ({
        required monitor,
        required menuInput,
        required obs,
        required organizer,
        required onEvent,
      }) {
        return engine..onEvent = onEvent;
      },
    )..setSetupReport(_readyReport());
    await controller.refreshReadiness();

    final run = controller.startBatch();
    await _waitUntil(() => engine.startCalls == 1);
    await controller.requestStop();

    expect(engine.stopCalls, 1);
    expect(controller.isStopping, isTrue);
    engine.complete(const ReplayBatchResult(
      outcome: ReplayBatchOutcome.stopped,
      replays: <ReplayResult>[],
    ));
    await run;

    expect(controller.result?.outcome, ReplayBatchOutcome.stopped);
    expect(controller.isBusy, isFalse);
    controller.dispose();
  });

  test('stop during preparation prevents opening recorder ports', () async {
    final backend = _FakeBackend();
    final preflight = _PendingPreflight();
    final controller = RecorderController(
      backend: backend,
      outputPreflight: preflight,
      engineFactory: (
              {required monitor,
              required menuInput,
              required obs,
              required organizer,
              required onEvent}) =>
          _ImmediateEngine(),
      options: const RecordingOptions(outputDirectory: '/tmp/afterimage'),
    )..setSetupReport(_readyReport());
    await controller.refreshReadiness();
    final run = controller.startBatch();
    await preflight.started.future;
    await controller.requestStop();
    preflight.completion.complete(const OutputDirectoryReadiness.ready());
    await run;
    expect(backend.monitorOpens, 0,
        reason:
            'Stop during preparation must prevent opening the game monitor');
    expect(backend.obsOpens, 0);
    expect(controller.result?.outcome, ReplayBatchOutcome.stopped);
    controller.dispose();
  });

  test('folder picker updates the editable output path', () async {
    final controller = RecorderController(
      backend: _FakeBackend(),
      directoryPicker: () async => '/home/tester/recordings',
    );

    await controller.browseOutputDirectory();

    expect(controller.options.outputDirectory, '/home/tester/recordings');
    expect(controller.isPickingDirectory, isFalse);
    controller.dispose();
  });

  test('batch size is capped to the saved replays that actually exist', () {
    final controller = RecorderController(
      backend: _FakeBackend(),
      options: const RecordingOptions(
        replayCount: ReplayCountOption.twenty,
      ),
    )..setSetupReport(
        SetupReport(
          checkedAt: DateTime(2026, 8, 29),
          replayCount: 3,
          checks: const <SetupCheck>[],
        ),
      );

    expect(controller.replayCountFromReport(), 3);
    controller.dispose();
  });

  test('output preflight blocks before any OBS connection opens', () async {
    final backend = _FakeBackend();
    final controller = RecorderController(
      backend: backend,
      outputPreflight: const _BlockingOutputPreflight(),
      options: const RecordingOptions(outputDirectory: '/tmp/not-writable'),
    )..setSetupReport(_readyReport());
    await controller.refreshReadiness();

    final result = await controller.startBatch();

    expect(result, isNull);
    expect(controller.error.toString(), contains('not writable'));
    expect(backend.monitorOpens, 0);
    expect(backend.obsOpens, 0);
    controller.dispose();
  });

  test('enabled frame capture is opened and configured on the engine',
      () async {
    final capture = _RecordingCapture();
    final backend = _CaptureAwareBackend(capture);
    final engine = _FakeEngine();
    final controller = RecorderController(
      backend: backend,
      options: const RecordingOptions(
        outputDirectory: '/tmp/afterimage',
        captureFrameData: true,
        replayOwner: ReplayOwner.own,
      ),
      engineFactory: ({
        required monitor,
        required menuInput,
        required obs,
        required organizer,
        required onEvent,
      }) {
        engine.onEvent = onEvent;
        return engine;
      },
    )..setSetupReport(_readyReport());
    await controller.refreshReadiness();

    final run = controller.startBatch();
    await _waitUntil(() => engine.startCalls == 1);

    expect(backend.frameCaptureOpens, 1);
    expect(engine.configuredCapture, same(capture));
    engine.complete(const ReplayBatchResult(
      outcome: ReplayBatchOutcome.completed,
      replays: <ReplayResult>[],
    ));
    await run;
    controller.dispose();
  });

  test('disabled frame capture does not open or configure a capture port',
      () async {
    final capture = _RecordingCapture();
    final backend = _CaptureAwareBackend(capture);
    final engine = _FakeEngine();
    final controller = RecorderController(
      backend: backend,
      options: const RecordingOptions(outputDirectory: '/tmp/afterimage'),
      engineFactory: ({
        required monitor,
        required menuInput,
        required obs,
        required organizer,
        required onEvent,
      }) {
        engine.onEvent = onEvent;
        return engine;
      },
    )..setSetupReport(_readyReport());
    await controller.refreshReadiness();

    final run = controller.startBatch();
    await _waitUntil(() => engine.startCalls == 1);

    expect(backend.frameCaptureOpens, 0);
    expect(engine.configuredCapture, isNull);
    engine.complete(const ReplayBatchResult(
      outcome: ReplayBatchOutcome.completed,
      replays: <ReplayResult>[],
    ));
    await run;
    controller.dispose();
  });

  test('disabled screen checks configure a no-op guard', () async {
    final output = await Directory.systemTemp.createTemp(
      'afterimage-controller-screen-noop-test-',
    );
    addTearDown(() => output.delete(recursive: true));
    final engine = _FakeEngine();
    final controller = RecorderController(
      backend: _FakeBackend(),
      options: RecordingOptions(outputDirectory: output.path),
      engineFactory: ({
        required monitor,
        required menuInput,
        required obs,
        required organizer,
        required onEvent,
      }) {
        engine.onEvent = onEvent;
        return engine;
      },
    )..setSetupReport(_readyReport());
    await controller.refreshReadiness();

    final run = controller.startBatch();
    await _waitUntil(() => engine.startCalls == 1);
    expect(engine.configuredScreenGuard, isA<NoopScreenGuard>());
    engine.complete(const ReplayBatchResult(
      outcome: ReplayBatchOutcome.completed,
      replays: <ReplayResult>[],
    ));
    await run;
    controller.dispose();
  });

  test('enabled screen checks configure the OBS guard after references load',
      () async {
    final output = await Directory.systemTemp.createTemp(
      'afterimage-controller-screen-guard-test-',
    );
    addTearDown(() => output.delete(recursive: true));
    final bytes = makeTestBmp(width: 192, height: 108);
    final references = _FakeScreenReferenceStore()
      ..values[ScreenCheck.replayList] = bytes
      ..values[ScreenCheck.replayMenuViewHighlighted] = bytes;
    final engine = _FakeEngine();
    final controller = RecorderController(
      backend: _FakeBackend(),
      options: RecordingOptions(
        outputDirectory: output.path,
        screenGuardEnabled: true,
      ),
      screenReferenceStore: references,
      engineFactory: ({
        required monitor,
        required menuInput,
        required obs,
        required organizer,
        required onEvent,
      }) {
        engine.onEvent = onEvent;
        return engine;
      },
    )..setSetupReport(_readyReport());
    await controller.initialize();
    await controller.refreshReadiness();
    expect(controller.screenReferencesTaught, isTrue);

    final run = controller.startBatch();
    await _waitUntil(() => engine.startCalls == 1);
    expect(engine.configuredScreenGuard, isA<ObsScreenGuard>());
    engine.complete(const ReplayBatchResult(
      outcome: ReplayBatchOutcome.completed,
      replays: <ReplayResult>[],
    ));
    await run;
    controller.dispose();
  });

  test('capture setup failure reaches the engine as a failed port', () async {
    final capture = _RecordingCapture();
    final backend = _CaptureAwareBackend(capture)
      ..throwOnFrameCaptureOpen = true;
    final engine = _FakeEngine();
    final controller = RecorderController(
      backend: backend,
      options: const RecordingOptions(
        outputDirectory: '/tmp/afterimage',
        captureFrameData: true,
        replayOwner: ReplayOwner.own,
      ),
      engineFactory: ({
        required monitor,
        required menuInput,
        required obs,
        required organizer,
        required onEvent,
      }) {
        engine.onEvent = onEvent;
        return engine;
      },
    )..setSetupReport(_readyReport());
    await controller.refreshReadiness();

    final run = controller.startBatch();
    await _waitUntil(() => engine.startCalls == 1);

    expect(engine.configuredCapture, isA<FailedFrameCapturePort>());
    engine.complete(const ReplayBatchResult(
      outcome: ReplayBatchOutcome.completed,
      replays: <ReplayResult>[],
    ));
    await run;
    controller.dispose();
  });

  test(
      'capture diagnostics stay warnings instead of replacing the primary error',
      () async {
    final backend = _FakeBackend();
    final engine = _FakeEngine();
    final controller = RecorderController(
      backend: backend,
      options: const RecordingOptions(outputDirectory: '/tmp/afterimage'),
      engineFactory: ({
        required monitor,
        required menuInput,
        required obs,
        required organizer,
        required onEvent,
      }) {
        engine.onEvent = onEvent;
        return engine;
      },
    )..setSetupReport(_readyReport());
    await controller.refreshReadiness();

    final run = controller.startBatch();
    await _waitUntil(() => engine.startCalls == 1);
    engine.onEvent?.call(
      ReplayBatchEvent(
        type: ReplayBatchEventType.diagnostic,
        replayIndex: 1,
        error: StateError('synthetic capture warning'),
        message: 'Frame capture warning.',
        progress: const ReplayBatchProgress(
          state: ReplayBatchState.recordingReplay,
          totalReplays: 1,
          currentReplay: 1,
          completedReplays: 0,
        ),
      ),
    );

    expect(controller.error, isNull);
    expect(
      controller.events
          .where((event) => event.type == ReplayBatchEventType.diagnostic),
      hasLength(1),
    );

    engine.complete(const ReplayBatchResult(
      outcome: ReplayBatchOutcome.completed,
      replays: <ReplayResult>[],
    ));
    await run;
    controller.dispose();
  });

  test('folder picker does not overwrite a path edited while it is open',
      () async {
    final pickerResult = Completer<String?>();
    final controller = RecorderController(
      backend: _FakeBackend(),
      directoryPicker: () => pickerResult.future,
      options: const RecordingOptions(outputDirectory: '/tmp/original'),
    );

    final browse = controller.browseOutputDirectory();
    controller.updateOptions(
      controller.options.copyWith(outputDirectory: '/tmp/typed-by-user'),
    );
    pickerResult.complete('/tmp/picked-later');
    await browse;

    expect(controller.options.outputDirectory, '/tmp/typed-by-user');
    controller.dispose();
  });

  test('a closed game is one problem, not two', () {
    final controller = RecorderController(backend: _FakeBackend());
    addTearDown(controller.dispose);
    Iterable<RecorderBlockerId> ids(Set<SetupCheckId> blocked) {
      controller.setSetupReport(_reportBlockedBy(blocked));
      return controller.environmentBlockers.map((blocker) => blocker.id);
    }

    expect(ids({SetupCheckId.gameRunning, SetupCheckId.nativeRecorderBackend}),
        [RecorderBlockerId.gameRunning]);
    expect(ids({SetupCheckId.nativeRecorderBackend}),
        [RecorderBlockerId.recorderBackend]);
  });
}

SetupReport _reportBlockedBy(Set<SetupCheckId> blocked) => SetupReport(
      checkedAt: DateTime(2026, 12, 22),
      checks: [
        for (final check in _readyReport().checks)
          SetupCheck(
            id: check.id,
            title: check.title,
            detail: check.detail,
            status: blocked.contains(check.id)
                ? SetupCheckStatus.blocked
                : SetupCheckStatus.ready,
            required: true,
          ),
      ],
    );

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('Condition did not become true in time.');
}

SetupReport _readyReport() {
  return SetupReport(
    checkedAt: DateTime(2026, 8, 29),
    checks: [
      for (final id in [
        SetupCheckId.supportedPlatform,
        SetupCheckId.gameInstall,
        SetupCheckId.gameRunning,
        SetupCheckId.obsWebSocket,
        SetupCheckId.replayLibrary,
        SetupCheckId.nativeRecorderBackend,
      ])
        SetupCheck(
          id: id,
          title: id.name,
          detail: 'Ready.',
          status: SetupCheckStatus.ready,
          required: true,
        ),
    ],
  );
}

class _FakeBackend
    implements NativeRecorderBackend, InputModeAwareNativeRecorderBackend {
  _FakeBackend({
    Map<InputMode, NativeBackendReadiness>? inputReadiness,
  }) : inputReadiness = inputReadiness ??
            {
              for (final mode in InputMode.values)
                mode: const NativeBackendReadiness(
                  available: true,
                  detail: 'Input is ready.',
                ),
            };

  final Map<InputMode, NativeBackendReadiness> inputReadiness;
  final List<InputMode> inspectedModes = [];
  int monitorOpens = 0;
  int menuInputOpens = 0;
  int obsOpens = 0;

  @override
  Future<NativeBackendReadiness> inspect() async {
    return const NativeBackendReadiness(
      available: true,
      detail: 'Backend is ready.',
    );
  }

  @override
  Future<NativeBackendReadiness> inspectForInput(InputMode inputMode) async {
    inspectedModes.add(inputMode);
    return inputReadiness[inputMode]!;
  }

  @override
  Future<ReplayMonitorPort> openReplayMonitor() async {
    monitorOpens++;
    return _FakeMonitor();
  }

  @override
  Future<MenuInputPort> openMenuInput(InputMode mode) async {
    menuInputOpens++;
    return _FakeInput();
  }

  @override
  Future<ObsRecorderPort> openObsRecorder() async {
    obsOpens++;
    return _FakeObs();
  }

  @override
  Future<OutputOrganizerPort> openOutputOrganizer() async => _FakeOrganizer();
}

class _BlockingOutputPreflight implements OutputDirectoryPreflight {
  const _BlockingOutputPreflight();

  @override
  Future<OutputDirectoryReadiness> check(String outputDirectory) async {
    return const OutputDirectoryReadiness.blocked(
      detail: 'The selected output folder is not writable.',
    );
  }
}

class _FakeEngine
    implements
        FrameCaptureAwareRecordingEngine,
        ScreenGuardAwareRecordingEngine {
  final Completer<ReplayBatchResult> _completion =
      Completer<ReplayBatchResult>();
  ReplayBatchEventSink? onEvent;
  FrameCapturePort? configuredCapture;
  ScreenGuardPort? configuredScreenGuard;
  int startCalls = 0;
  int stopCalls = 0;
  bool _running = false;

  @override
  bool get isRunning => _running;

  @override
  void configureFrameCapture(FrameCapturePort port) {
    configuredCapture = port;
  }

  @override
  void configureScreenGuard(ScreenGuardPort port) {
    configuredScreenGuard = port;
  }

  @override
  Future<ReplayBatchResult> startBatch(ReplayBatchRequest request) async {
    startCalls++;
    _running = true;
    onEvent?.call(
      ReplayBatchEvent(
        type: ReplayBatchEventType.started,
        progress: ReplayBatchProgress(
          state: ReplayBatchState.preparing,
          totalReplays: request.replayCount,
          currentReplay: 0,
          completedReplays: 0,
          detail: 'Preparing.',
        ),
        message: 'Started.',
      ),
    );
    final result = await _completion.future;
    _running = false;
    return result;
  }

  @override
  Future<void> requestStop() async {
    stopCalls++;
  }

  void complete(ReplayBatchResult result) {
    if (!_completion.isCompleted) {
      _completion.complete(result);
    }
  }
}

class _CaptureAwareBackend extends _FakeBackend
    implements FrameCaptureAwareNativeRecorderBackend {
  _CaptureAwareBackend(this.capture);

  final FrameCapturePort capture;
  int frameCaptureOpens = 0;
  bool throwOnFrameCaptureOpen = false;

  @override
  bool get supportsFrameCapture => true;

  @override
  String? get frameCaptureUnsupportedReason => null;

  @override
  Future<FrameCapturePort> openFrameCapture() async {
    frameCaptureOpens++;
    if (throwOnFrameCaptureOpen) {
      throw StateError('synthetic frame capture setup failure');
    }
    return capture;
  }
}

class _RecordingCapture implements FrameCapturePort {
  @override
  Future<void> start({
    required int replayIndex,
    required String outputPath,
    int? gWorldPointerAddress,
  }) async {}

  @override
  Future<FrameCaptureResult> stop({
    required FrameCaptureEndReason reason,
  }) async =>
      const FrameCaptureResult();

  @override
  Future<void> close() async {}
}

class _FakeMonitor implements ReplayMonitorPort {
  @override
  Future<void> attach() async {}

  @override
  Future<BattleSnapshot> snapshot() async => const BattleSnapshot.empty();

  @override
  Future<void> close() async {}
}

class _FakeInput implements MenuInputPort {
  @override
  Future<void> perform(ReplayMenuAction action) async {}
}

class _FakeObs implements ObsRecorderPort, ObsThumbnailSource {
  @override
  Future<void> connect() async {}

  @override
  Future<void> assertIdle() async {}

  @override
  Future<void> startRecording() async {}

  @override
  Future<RecordedOutput> stopRecording() async =>
      const RecordedOutput('/tmp/afterimage.mp4');

  @override
  Future<void> close() async {}

  @override
  Future<RgbImage> captureThumbnail() async => decodeBmpImage(
        makeTestBmp(width: 192, height: 108),
      );
}

class _FakeScreenReferenceStore implements ScreenReferenceStore {
  final Map<ScreenCheck, List<int>> values = {};

  @override
  Future<List<int>?> readBmp(ScreenCheck check) async => values[check];

  @override
  Future<void> writeBmp(ScreenCheck check, List<int> bytes) async {
    values[check] = bytes;
  }
}

class _FakeOrganizer implements OutputOrganizerPort {
  @override
  Future<OrganizedOutput> organizeReplay({
    required RecordedOutput source,
    required String outputDirectory,
    required int replayIndex,
    required bool partial,
  }) async {
    return OrganizedOutput(
      path: '$outputDirectory/replay-$replayIndex.mp4',
      partial: partial,
      replayIndex: replayIndex,
    );
  }

  @override
  Future<OrganizedOutput> organizeCombined({
    required RecordedOutput source,
    required String outputDirectory,
    required bool partial,
  }) async {
    return OrganizedOutput(
      path: '$outputDirectory/combined.mp4',
      partial: partial,
    );
  }
}

class _PendingPreflight implements OutputDirectoryPreflight {
  final started = Completer<void>();
  final completion = Completer<OutputDirectoryReadiness>();
  @override
  Future<OutputDirectoryReadiness> check(String outputDirectory) {
    started.complete();
    return completion.future;
  }
}

class _ImmediateEngine implements RecordingEngine {
  @override
  bool get isRunning => false;
  @override
  Future<void> requestStop() async {}
  @override
  Future<ReplayBatchResult> startBatch(ReplayBatchRequest request) async =>
      const ReplayBatchResult(
          outcome: ReplayBatchOutcome.completed, replays: []);
}
