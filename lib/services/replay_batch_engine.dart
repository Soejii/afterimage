import '../domain/recorder_contracts.dart';
import '../domain/replay_batch.dart';
import '../domain/replay_summary.dart';
import '../domain/setup_models.dart';
import 'replay_clock.dart';

typedef ReplayBatchEventSink = void Function(ReplayBatchEvent event);

class ReplayBatchEngine
    implements
        RecordingEngine,
        FrameCaptureAwareRecordingEngine,
        ScreenGuardAwareRecordingEngine {
  ReplayBatchEngine({
    required this.monitor,
    required this.menuInput,
    required this.obs,
    required this.organizer,
    ReplayClock? clock,
    SummaryWriterPort? summaryWriter,
    FrameCapturePort? frameCapturePort,
    ScreenGuardPort? screenGuardPort,
    this.onEvent,
  })  : clock = clock ?? SystemReplayClock(),
        summaryWriter = summaryWriter ?? const NoopSummaryWriter(),
        _frameCapturePort = frameCapturePort ?? const NoopFrameCapturePort(),
        _screenGuardPort = screenGuardPort ?? const NoopScreenGuard();

  final ReplayMonitorPort monitor;
  final MenuInputPort menuInput;
  final ObsRecorderPort obs;
  final OutputOrganizerPort organizer;
  final ReplayClock clock;
  final SummaryWriterPort summaryWriter;
  final ReplayBatchEventSink? onEvent;
  FrameCapturePort _frameCapturePort;
  ScreenGuardPort _screenGuardPort;
  Duration? _batchRecordingStartedAt;
  Duration _frameCaptureStopTimeout = const Duration(seconds: 3);
  _CaptureAttempt? _captureAttempt;
  bool _dataOnly = false;

  bool _isRunning = false;
  bool _stopRequested = false;
  int _totalReplays = 0;
  int _currentReplay = 0;
  int _completedReplays = 0;
  ReplayBatchState _state = ReplayBatchState.idle;
  String? _detail;
  String? _currentOutputPath;

  @override
  bool get isRunning => _isRunning;

  @override
  void configureFrameCapture(FrameCapturePort port) {
    if (_isRunning) {
      throw StateError('Frame capture cannot change during a batch.');
    }
    _frameCapturePort = port;
  }

  @override
  void configureScreenGuard(ScreenGuardPort port) {
    if (_isRunning) {
      throw StateError('The screen guard cannot change during a batch.');
    }
    _screenGuardPort = port;
  }

  ReplayBatchProgress get progress => _progress;

  ReplayBatchProgress get _progress => ReplayBatchProgress(
        state: _state,
        totalReplays: _totalReplays,
        currentReplay: _currentReplay,
        completedReplays: _completedReplays,
        detail: _detail,
        outputPath: _currentOutputPath,
      );

  @override
  Future<void> requestStop() async {
    if (_isRunning) {
      _stopRequested = true;
    }
  }

  @override
  Future<ReplayBatchResult> startBatch(ReplayBatchRequest request) async {
    if (_isRunning) {
      throw StateError('A replay batch is already running.');
    }

    _isRunning = true;
    _stopRequested = false;
    _totalReplays = request.replayCount;
    _currentReplay = 0;
    _completedReplays = 0;
    _state = ReplayBatchState.idle;
    _detail = null;
    _currentOutputPath = null;
    _batchRecordingStartedAt = null;
    _frameCaptureStopTimeout = request.timing.frameCaptureStopTimeout;
    _captureAttempt = null;
    _dataOnly = request.options.videoMode == VideoMode.none;

    final replayResults = <ReplayResult>[];
    var combinedRecordingActive = false;
    OrganizedOutput? combinedOutput;
    RecordedOutput? combinedSourceOutput;

    try {
      try {
        _validateRequest(request);
      } catch (error) {
        return await _finishFailure(
          request,
          replayResults,
          error,
          detail: 'Batch configuration is invalid.',
        );
      }

      _emit(ReplayBatchEventType.started, message: 'Batch started.');
      _setState(
        ReplayBatchState.preparing,
        _dataOnly
            ? 'Checking the monitor before capturing.'
            : 'Checking the monitor and OBS before the batch starts.',
      );
      await monitor.attach();
      if (!_dataOnly) {
        await obs.connect();
        await obs.assertIdle();
      }
      if (_stopRequested) {
        return await _finishStopped(
          request,
          replayResults,
          combinedOutput: combinedOutput,
          combinedSourceOutput: combinedSourceOutput,
        );
      }

      var remaining = request.timing.startupDelay;
      while (remaining > Duration.zero && !_stopRequested) {
        final seconds = (remaining.inMilliseconds / 1000).ceil();
        _setState(
            ReplayBatchState.preparing,
            menuInput is InputSafetyPort
                ? 'Switch to GGST now. Starting in $seconds… Keep the game active while ${_dataOnly ? 'capturing' : 'recording'}.'
                : 'Starting in $seconds… Leave Saved Replays selected and do not use the game controls.');
        final step = remaining > const Duration(seconds: 1)
            ? const Duration(seconds: 1)
            : remaining;
        await clock.delay(step);
        remaining -= step;
      }
      if (_stopRequested) {
        return await _finishStopped(
          request,
          replayResults,
          combinedOutput: combinedOutput,
          combinedSourceOutput: combinedSourceOutput,
        );
      }

      _assertInputSafe();
      if (request.options.videoMode == VideoMode.combined) {
        _setState(
          ReplayBatchState.startingRecording,
          'Starting the combined OBS recording.',
        );
        await obs.startRecording();
        _batchRecordingStartedAt = clock.elapsed;
        combinedRecordingActive = true;
      }

      for (var index = 1; index <= request.replayCount; index++) {
        if (_stopRequested) {
          Object? stopError;
          if (combinedRecordingActive) {
            final stopped = await _stopCombined(
              request,
              partial: true,
            );
            combinedRecordingActive = false;
            combinedOutput = stopped.output;
            combinedSourceOutput = stopped.source;
            stopError = stopped.error;
          }
          return await _finishStopped(
            request,
            replayResults,
            combinedOutput: combinedOutput,
            combinedSourceOutput: combinedSourceOutput,
            error: stopError,
          );
        }

        _currentReplay = index;
        final result = await _runReplay(
          request,
          index,
          combinedRecordingActive: combinedRecordingActive,
        );
        replayResults.add(result);
        await _writeSummary(
          request,
          replayResults,
          outcome: ReplaySummaryOutcome.running,
          combinedOutput: combinedOutput,
          combinedSourceOutput: combinedSourceOutput,
        );

        if (result.status != ReplayResultStatus.recorded) {
          Object? stopError;
          if (combinedRecordingActive) {
            final stopped = await _stopCombined(
              request,
              partial: true,
            );
            combinedRecordingActive = false;
            combinedOutput = stopped.output;
            combinedSourceOutput = stopped.source;
            stopError = stopped.error;
          }

          if (result.status == ReplayResultStatus.stopped) {
            return await _finishStopped(
              request,
              replayResults,
              combinedOutput: combinedOutput,
              combinedSourceOutput: combinedSourceOutput,
              error: _combineOptionalErrors(result.error, stopError),
            );
          }
          return await _finishFailure(
            request,
            replayResults,
            _combineErrors(
              result.error ?? StateError('Replay $index failed.'),
              stopError,
            ),
            combinedOutput: combinedOutput,
            combinedSourceOutput: combinedSourceOutput,
            detail: 'Stopped after the first replay failure.',
          );
        }

        _completedReplays++;
        if (index < request.replayCount) {
          await clock.delay(request.timing.menuDelay);
          if (_stopRequested) {
            Object? stopError;
            if (combinedRecordingActive) {
              final stopped = await _stopCombined(
                request,
                partial: true,
              );
              combinedRecordingActive = false;
              combinedOutput = stopped.output;
              combinedSourceOutput = stopped.source;
              stopError = stopped.error;
            }
            return await _finishStopped(
              request,
              replayResults,
              combinedOutput: combinedOutput,
              combinedSourceOutput: combinedSourceOutput,
              error: stopError,
            );
          }
          await menuInput.perform(ReplayMenuAction.selectNextReplay);
          await clock.delay(request.timing.actionDelay);
        }
      }

      if (combinedRecordingActive) {
        if (_stopRequested) {
          final stopped = await _stopCombined(
            request,
            partial: true,
          );
          combinedRecordingActive = false;
          combinedOutput = stopped.output;
          combinedSourceOutput = stopped.source;
          return await _finishStopped(
            request,
            replayResults,
            combinedOutput: combinedOutput,
            combinedSourceOutput: combinedSourceOutput,
            error: stopped.error,
          );
        }
        final stopped = await _stopCombined(
          request,
          partial: false,
        );
        combinedRecordingActive = false;
        combinedOutput = stopped.output;
        combinedSourceOutput = stopped.source;
        if (stopped.error != null) {
          return await _finishFailure(
            request,
            replayResults,
            stopped.error!,
            combinedOutput: combinedOutput,
            combinedSourceOutput: combinedSourceOutput,
            detail:
                'The combined recording was stopped but could not be finalized.',
          );
        }
      }

      try {
        await _writeSummary(
          request,
          replayResults,
          outcome: ReplaySummaryOutcome.completed,
          combinedOutput: combinedOutput,
          combinedSourceOutput: combinedSourceOutput,
        );
      } catch (summaryError) {
        return await _finishFailure(
          request,
          replayResults,
          summaryError,
          combinedOutput: combinedOutput,
          combinedSourceOutput: combinedSourceOutput,
          detail: 'The batch completed but its summary could not be saved.',
        );
      }

      _setState(ReplayBatchState.completed, 'Batch completed.');
      _emit(ReplayBatchEventType.completed, message: 'Batch completed.');
      return ReplayBatchResult(
        outcome: ReplayBatchOutcome.completed,
        replays: List.unmodifiable(replayResults),
        combinedOutput: combinedOutput,
        combinedSourceOutput: combinedSourceOutput,
      );
    } catch (error) {
      var finalError = _failureWithContext(error);
      if (combinedRecordingActive) {
        final stopped = await _stopCombined(
          request,
          partial: true,
        );
        combinedRecordingActive = false;
        combinedOutput = stopped.output;
        combinedSourceOutput = stopped.source;
        finalError = _combineErrors(finalError, stopped.error);
      }
      return await _finishFailure(
        request,
        replayResults,
        finalError,
        combinedOutput: combinedOutput,
        combinedSourceOutput: combinedSourceOutput,
        detail: 'The batch stopped safely after an unexpected failure.',
      );
    } finally {
      final activeCapture = _captureAttempt;
      if (activeCapture != null && !activeCapture.stopped) {
        await _stopFrameCapture(
          activeCapture.replayIndex,
          reason: FrameCaptureEndReason.failed,
        );
      }
      try {
        await _awaitCaptureOperation<void>(
          _frameCapturePort.close(),
          _frameCaptureStopTimeout,
        );
      } catch (_) {
        // Releasing optional frame capture must not hide the batch result.
      }
      try {
        await monitor.close();
      } catch (_) {
        // Closing a monitor must not hide the batch result.
      }
      if (menuInput case final ClosableMenuInputPort closableInput) {
        try {
          await closableInput.close();
        } catch (_) {
          // Closing native input must not hide the batch result.
        }
      }
      if (!_dataOnly) {
        try {
          await obs.close();
        } catch (_) {
          // Closing OBS must not hide the batch result.
        }
      }
      if (summaryWriter case final ClosableSummaryWriterPort closableWriter) {
        try {
          await closableWriter.close();
        } catch (_) {
          // Releasing a summary lease must not hide the batch result.
        }
      }
      _isRunning = false;
    }
  }

  Future<ReplayResult> _runReplay(
    ReplayBatchRequest request,
    int index, {
    required bool combinedRecordingActive,
  }) async {
    var recordingActive = false;
    Duration? replayRecordingStartedAt;
    RecordedOutput? sourceOutput;
    OrganizedOutput? organizedOutput;

    try {
      _emit(
        ReplayBatchEventType.replayStarted,
        replayIndex: index,
        message: 'Replay $index/${request.replayCount} started.',
      );

      if (!combinedRecordingActive && !_dataOnly) {
        _setState(
          ReplayBatchState.startingRecording,
          'Starting the OBS recording for replay $index.',
        );
        await obs.startRecording();
        replayRecordingStartedAt = clock.elapsed;
        recordingActive = true;
      }

      if (_stopRequested) {
        return await _stopReplay(
          request,
          index,
          recordingActive: recordingActive,
          sourceOutput: sourceOutput,
          organizedOutput: organizedOutput,
        );
      }

      final replayListStatus = await _verifyScreen(
        ScreenCheck.replayList,
        request.timing,
        index,
      );
      if (replayListStatus == _WaitStatus.stopped) {
        return await _stopReplay(
          request,
          index,
          recordingActive: recordingActive,
          sourceOutput: sourceOutput,
          organizedOutput: organizedOutput,
        );
      }

      _setState(
        ReplayBatchState.openingReplay,
        'Opening replay $index in GGST.',
      );
      _assertInputSafe();
      await menuInput.perform(ReplayMenuAction.openReplayMenu);
      await clock.delay(request.timing.actionDelay);
      if (_stopRequested) {
        return await _stopReplay(
          request,
          index,
          recordingActive: recordingActive,
          sourceOutput: sourceOutput,
          organizedOutput: organizedOutput,
        );
      }

      final menuStatus = await _verifyScreen(
        ScreenCheck.replayMenuViewHighlighted,
        request.timing,
        index,
      );
      if (menuStatus == _WaitStatus.stopped) {
        return await _stopReplay(
          request,
          index,
          recordingActive: recordingActive,
          sourceOutput: sourceOutput,
          organizedOutput: organizedOutput,
        );
      }
      _assertInputSafe();
      await menuInput.perform(ReplayMenuAction.confirmMenuItem);
      await clock.delay(request.timing.actionDelay);
      if (_stopRequested) {
        return await _stopReplay(
          request,
          index,
          recordingActive: recordingActive,
          sourceOutput: sourceOutput,
          organizedOutput: organizedOutput,
        );
      }

      final detector = ReplayCompletionDetector(
        absentPollsRequired: request.timing.absentPollsRequired,
        matchWinFrozenPollsRequired: request.timing.matchWinFrozenPollsRequired,
      );
      _setState(
        ReplayBatchState.waitingForBattleStart,
        'Waiting for frame movement in replay $index.',
      );
      final startStatus = await _waitForBattleStart(detector, request.timing);
      if (startStatus == _WaitStatus.stopped) {
        return await _stopReplay(
          request,
          index,
          recordingActive: recordingActive,
          sourceOutput: sourceOutput,
          organizedOutput: organizedOutput,
        );
      }
      if (startStatus == _WaitStatus.timeout) {
        throw TimeoutException('Replay $index did not start.');
      }

      _setState(
        ReplayBatchState.recordingReplay,
        'Replay $index is moving.',
      );
      _emit(
        ReplayBatchEventType.battleStarted,
        replayIndex: index,
        message: 'Replay $index battle started after frame movement.',
      );
      await _startFrameCapture(
        request,
        index,
        recordingStartedAt: combinedRecordingActive
            ? _batchRecordingStartedAt ?? clock.elapsed
            : replayRecordingStartedAt ?? clock.elapsed,
      );

      _setState(
        ReplayBatchState.waitingForReplayEnd,
        'Waiting for the match result or a sustained missing read.',
      );
      final endStatus = await _waitForReplayEnd(detector, request.timing);
      if (endStatus == _WaitStatus.stopped) {
        return await _stopReplay(
          request,
          index,
          recordingActive: recordingActive,
          sourceOutput: sourceOutput,
          organizedOutput: organizedOutput,
        );
      }
      if (endStatus == _WaitStatus.timeout) {
        return await _failReplay(
          request,
          index,
          _failureWithContext(
            TimeoutException('Replay $index exceeded its replay timeout.'),
          ),
          recordingActive: recordingActive,
          sourceOutput: sourceOutput,
          organizedOutput: organizedOutput,
          captureEndReason: FrameCaptureEndReason.timeout,
        );
      }

      await _stopFrameCapture(
        index,
        reason: FrameCaptureEndReason.completed,
      );
      final reason = detector.reason;
      _emit(
        ReplayBatchEventType.replayCompleted,
        replayIndex: index,
        message: 'Replay $index completed by ${_reasonLabel(reason)}.',
      );
      await clock.delay(request.timing.resultDelay);
      if (_stopRequested) {
        return await _stopReplay(
          request,
          index,
          recordingActive: recordingActive,
          sourceOutput: sourceOutput,
          organizedOutput: organizedOutput,
        );
      }

      if (!combinedRecordingActive && !_dataOnly) {
        _setState(
          ReplayBatchState.stoppingRecording,
          'Stopping the OBS recording for replay $index.',
        );
        sourceOutput = await obs.stopRecording();
        _currentOutputPath = sourceOutput.path;
        recordingActive = false;
        organizedOutput = await organizer.organizeReplay(
          source: sourceOutput,
          outputDirectory: request.options.outputDirectory,
          replayIndex: index,
          partial: false,
        );
        _currentOutputPath = organizedOutput.path;
        _emit(
          ReplayBatchEventType.outputSaved,
          replayIndex: index,
          output: organizedOutput,
          message: 'Replay $index output saved.',
        );
      }

      if (_stopRequested) {
        return await _stopReplay(
          request,
          index,
          recordingActive: recordingActive,
          sourceOutput: sourceOutput,
          organizedOutput: organizedOutput,
        );
      }

      _setState(
        ReplayBatchState.returningToReplayList,
        'Returning to the replay list before advancing.',
      );
      await menuInput.perform(ReplayMenuAction.exitToReplayList);
      await clock.delay(request.timing.actionDelay);
      final listStatus = await _waitForReplayList(request.timing);
      if (listStatus == _WaitStatus.stopped) {
        return await _stopReplay(
          request,
          index,
          recordingActive: recordingActive,
          sourceOutput: sourceOutput,
          organizedOutput: organizedOutput,
        );
      }
      if (listStatus == _WaitStatus.timeout) {
        throw TimeoutException(
          'GGST did not return to the replay list after replay $index.',
        );
      }

      return ReplayResult(
        index: index,
        status: ReplayResultStatus.recorded,
        output: organizedOutput,
        sourceOutput: sourceOutput,
        capture: _captureSummaryFor(index),
      );
    } catch (error) {
      return _failReplay(
        request,
        index,
        _failureWithContext(error),
        recordingActive: recordingActive,
        sourceOutput: sourceOutput,
        organizedOutput: organizedOutput,
      );
    }
  }

  Future<ReplayResult> _failReplay(
    ReplayBatchRequest request,
    int index,
    Object error, {
    required bool recordingActive,
    required RecordedOutput? sourceOutput,
    required OrganizedOutput? organizedOutput,
    FrameCaptureEndReason captureEndReason = FrameCaptureEndReason.failed,
  }) async {
    await _stopFrameCapture(index, reason: captureEndReason);
    var finalError = error;
    var active = recordingActive;
    var source = sourceOutput;
    var organized = organizedOutput;

    if (active) {
      _setState(
        ReplayBatchState.stoppingRecording,
        'Stopping replay $index safely after a failure.',
      );
      try {
        source = await obs.stopRecording();
        _currentOutputPath = source.path;
        active = false;
      } catch (stopError) {
        active = false;
        finalError = _combineErrors(finalError, stopError);
      }
    }
    if (source != null && organized == null) {
      try {
        organized = await organizer.organizeReplay(
          source: source,
          outputDirectory: request.options.outputDirectory,
          replayIndex: index,
          partial: true,
        );
        _currentOutputPath = organized.path;
        _emit(
          ReplayBatchEventType.outputSaved,
          replayIndex: index,
          output: organized,
          message: 'Partial output for replay $index was preserved.',
        );
      } catch (organizeError) {
        finalError = _combineErrors(finalError, organizeError);
      }
    }

    final result = ReplayResult(
      index: index,
      status: ReplayResultStatus.failed,
      output: organized,
      sourceOutput: source,
      error: finalError,
      capture: _captureSummaryFor(index),
    );
    _emit(
      ReplayBatchEventType.replayFailed,
      replayIndex: index,
      message: 'Replay $index failed safely.',
      error: finalError,
      output: organized,
    );
    return result;
  }

  Future<ReplayResult> _stopReplay(
    ReplayBatchRequest request,
    int index, {
    required bool recordingActive,
    required RecordedOutput? sourceOutput,
    required OrganizedOutput? organizedOutput,
  }) async {
    await _stopFrameCapture(
      index,
      reason: FrameCaptureEndReason.stopped,
    );
    var active = recordingActive;
    var source = sourceOutput;
    var organized = organizedOutput;
    Object? error;

    if (active) {
      _setState(
        ReplayBatchState.stoppingRecording,
        'Stopping replay $index after the stop request.',
      );
      try {
        source = await obs.stopRecording();
        _currentOutputPath = source.path;
        active = false;
      } catch (stopError) {
        active = false;
        error = stopError;
      }
    }
    if (source != null && organized == null) {
      try {
        organized = await organizer.organizeReplay(
          source: source,
          outputDirectory: request.options.outputDirectory,
          replayIndex: index,
          partial: true,
        );
        _currentOutputPath = organized.path;
        _emit(
          ReplayBatchEventType.outputSaved,
          replayIndex: index,
          output: organized,
          message: 'Partial output for replay $index was preserved.',
        );
      } catch (organizeError) {
        error = _combineErrors(error, organizeError);
      }
    }

    final result = ReplayResult(
      index: index,
      status: ReplayResultStatus.stopped,
      output: organized,
      sourceOutput: source,
      error: error,
      capture: _captureSummaryFor(index),
    );
    _emit(
      ReplayBatchEventType.replayStopped,
      replayIndex: index,
      message: 'Replay $index stopped safely.',
      error: error,
      output: organized,
    );
    return result;
  }

  void _assertInputSafe() {
    if (!_stopRequested) {
      if (menuInput case final InputSafetyPort guarded) {
        guarded.assertInputSafe();
      }
    }
  }

  Object _failureWithContext(Object error) =>
      StateError('$error [stage=${_state.name}, replay=$_currentReplay, '
          'elapsedMs=${clock.elapsed.inMilliseconds}, '
          'utc=${DateTime.now().toUtc().toIso8601String()}]');

  Future<_WaitStatus> _waitForBattleStart(
    ReplayCompletionDetector detector,
    ReplayBatchTiming timing,
  ) async {
    final deadline = clock.elapsed + timing.startTimeout;
    while (clock.elapsed < deadline) {
      _assertInputSafe();
      final snapshot = await monitor.snapshot();
      if (_stopRequested) {
        return _WaitStatus.stopped;
      }
      detector.observe(snapshot);
      if (detector.battleStarted) {
        return _WaitStatus.satisfied;
      }
      await clock.delay(timing.pollInterval);
    }
    return _WaitStatus.timeout;
  }

  Future<_WaitStatus> _waitForReplayEnd(
    ReplayCompletionDetector detector,
    ReplayBatchTiming timing,
  ) async {
    final deadline = clock.elapsed + timing.replayTimeout;
    while (clock.elapsed < deadline) {
      _assertInputSafe();
      final snapshot = await monitor.snapshot();
      if (_stopRequested) {
        return _WaitStatus.stopped;
      }
      if (detector.observe(snapshot)) {
        return _WaitStatus.satisfied;
      }
      await clock.delay(timing.pollInterval);
    }
    return _WaitStatus.timeout;
  }

  Future<_WaitStatus> _waitForReplayList(ReplayBatchTiming timing) async {
    final deadline = clock.elapsed + timing.returnToListTimeout;
    var listPolls = 0;
    while (clock.elapsed < deadline) {
      _assertInputSafe();
      final snapshot = await monitor.snapshot();
      if (_stopRequested) {
        return _WaitStatus.stopped;
      }
      if (!snapshot.enginePresent || snapshot.frame == 0) {
        listPolls++;
        if (listPolls >= timing.listConfirmationPolls) {
          return _WaitStatus.satisfied;
        }
      } else {
        listPolls = 0;
      }
      await clock.delay(timing.pollInterval);
    }
    return _WaitStatus.timeout;
  }

  Future<_WaitStatus> _verifyScreen(
    ScreenCheck check,
    ReplayBatchTiming timing,
    int replayIndex,
  ) async {
    const pollInterval = Duration(milliseconds: 250);
    final deadline = clock.elapsed + timing.screenCheckTimeout;
    var attempts = 0;
    var lastScore = 255.0;
    Object? lastError;
    var receivedReadableResult = false;

    while (true) {
      if (_stopRequested) {
        return _WaitStatus.stopped;
      }
      final remaining = deadline - clock.elapsed;
      if (remaining <= Duration.zero) {
        break;
      }

      var checkCompleted = false;
      final checkFuture = Future<ScreenCheckResult>.sync(
        () => _screenGuardPort.check(check),
      ).then(
        (result) {
          checkCompleted = true;
          return result;
        },
        onError: (Object error, StackTrace stackTrace) {
          checkCompleted = true;
          return ScreenCheckResult(
            matched: false,
            score: 255,
            error: error,
          );
        },
      );
      final timeoutFuture = Future<ScreenCheckResult?>.delayed(
        Duration.zero,
      ).then((_) async {
        if (checkCompleted) return null;
        final timeoutRemaining = deadline - clock.elapsed;
        if (timeoutRemaining > Duration.zero) {
          await clock.delay(timeoutRemaining);
        }
        return null;
      });
      final result = await Future.any<ScreenCheckResult?>([
        checkFuture,
        timeoutFuture,
      ]);
      attempts++;

      if (result == null || clock.elapsed >= deadline) {
        if (result == null) {
          lastScore = 255;
          lastError = StateError(
            'Screen check ${check.name} did not complete before the deadline.',
          );
          _emit(
            ReplayBatchEventType.diagnostic,
            replayIndex: replayIndex,
            message:
                'Screen check ${check.name} did not complete before the deadline.',
            error: lastError,
          );
        } else {
          lastScore = result.score;
          if (result.error == null) {
            receivedReadableResult = true;
          } else {
            lastError = result.error;
          }
          lastError ??= StateError(
            'Screen check ${check.name} completed after the deadline.',
          );
          _emit(
            ReplayBatchEventType.diagnostic,
            replayIndex: replayIndex,
            message:
                'Screen check ${check.name} completed after the deadline; result ignored.',
            error: lastError,
          );
        }
        break;
      }

      lastScore = result.score;
      if (result.error == null) {
        receivedReadableResult = true;
      } else {
        lastError = result.error;
      }
      _emit(
        ReplayBatchEventType.diagnostic,
        replayIndex: replayIndex,
        message:
            'Screen check ${check.name}: score ${result.score.toStringAsFixed(2)}${result.matched ? ' matched' : ' did not match'}.',
        error: result.error,
      );
      if (_stopRequested) {
        return _WaitStatus.stopped;
      }
      if (result.matched && result.error == null) {
        return _WaitStatus.satisfied;
      }

      final waitRemaining = deadline - clock.elapsed;
      if (waitRemaining <= Duration.zero) {
        break;
      }
      await clock.delay(
        waitRemaining < pollInterval ? waitRemaining : pollInterval,
      );
      if (_stopRequested) {
        return _WaitStatus.stopped;
      }
    }

    final lastScoreText = lastScore.toStringAsFixed(2);
    if (!receivedReadableResult) {
      throw StateError(
        'Screen check ${check.name} was unavailable after $attempts attempt(s); '
        'last score: $lastScoreText. Last error: $lastError',
      );
    }
    throw StateError(
      'Screen check ${check.name} timed out after '
      '${timing.screenCheckTimeout.inMilliseconds} ms; '
      'last score: $lastScoreText.',
    );
  }

  Future<_CombinedStop> _stopCombined(
    ReplayBatchRequest request, {
    required bool partial,
  }) async {
    _setState(
      ReplayBatchState.stoppingRecording,
      partial
          ? 'Stopping the combined recording and preserving partial output.'
          : 'Stopping the combined recording.',
    );
    RecordedOutput? source;
    OrganizedOutput? output;
    Object? error;
    try {
      source = await obs.stopRecording();
      _currentOutputPath = source.path;
    } catch (stopError) {
      error = stopError;
    }
    if (source != null) {
      try {
        output = await organizer.organizeCombined(
          source: source,
          outputDirectory: request.options.outputDirectory,
          partial: partial,
        );
        _currentOutputPath = output.path;
        _emit(
          ReplayBatchEventType.outputSaved,
          output: output,
          message: partial
              ? 'Partial combined output was preserved.'
              : 'Combined output was saved.',
        );
      } catch (organizeError) {
        error = _combineErrors(error, organizeError);
      }
    }
    return _CombinedStop(
      output: output,
      source: source,
      error: error,
    );
  }

  Future<void> _startFrameCapture(
    ReplayBatchRequest request,
    int replayIndex, {
    required Duration recordingStartedAt,
  }) async {
    if (!request.options.capturesFrameData ||
        _frameCapturePort is NoopFrameCapturePort) {
      return;
    }

    final path =
        _frameCapturePath(request.options.outputDirectory, replayIndex);
    final attempt = _CaptureAttempt(
      replayIndex: replayIndex,
      outputPath: path,
      summaryPath: _frameCaptureFileName(replayIndex),
    );
    _captureAttempt = attempt;
    try {
      await _awaitCaptureOperation<void>(
        _frameCapturePort.start(
          replayIndex: replayIndex,
          outputPath: attempt.outputPath,
          gWorldPointerAddress: monitor is ReplayMonitorGWorldPointerPort
              ? (monitor as ReplayMonitorGWorldPointerPort).gWorldPointerAddress
              : null,
        ),
        _frameCaptureStopTimeout,
      );
      attempt.videoOffsetMs =
          (clock.elapsed - recordingStartedAt).inMilliseconds;
      attempt.started = true;
    } on _CaptureOperationTimedOut {
      FrameCaptureResult? aborted;
      if (_frameCapturePort case final AbortableFrameCapturePort abortable) {
        try {
          aborted = await _awaitCaptureOperation<FrameCaptureResult>(
            abortable.abort(),
            _frameCaptureStopTimeout,
          );
        } on Object {
          // The capture is already abandoned; keep the start timeout diagnostic.
        }
      }
      attempt.stopped = true;
      _recordCaptureFailure(
        attempt,
        StateError(
          'Frame capture start timed out after '
          '${_frameCaptureStopTimeout.inMilliseconds} ms; capture was abandoned.',
        ),
        result: aborted,
      );
    } catch (error) {
      _recordCaptureFailure(attempt, error);
    }
  }

  Future<ReplayCaptureSummary?> _stopFrameCapture(
    int replayIndex, {
    required FrameCaptureEndReason reason,
  }) async {
    final attempt = _captureAttempt;
    if (attempt == null ||
        attempt.replayIndex != replayIndex ||
        attempt.stopped) {
      return _captureSummaryFor(replayIndex);
    }
    attempt.stopped = true;
    if (!attempt.started) {
      return attempt.summary;
    }

    try {
      final result = await _awaitCaptureOperation<FrameCaptureResult>(
        _frameCapturePort.stop(reason: reason),
        _frameCaptureStopTimeout,
      );
      if (result.error != null) {
        _recordCaptureFailure(
          attempt,
          result.error!,
          result: result,
        );
      } else if (result.rows == 0 && result.readErrors > 0) {
        _recordCaptureFailure(
          attempt,
          StateError(
            'Frame capture recorded no rows after ${result.readErrors} '
            'memory read errors.',
          ),
          result: result,
        );
      } else {
        attempt.summary = ReplayCaptureSummary(
          path: attempt.summaryPath,
          videoOffsetMs: attempt.videoOffsetMs,
          rows: result.rows,
          frameGaps: result.frameGaps,
          maxFrameGap: result.maxFrameGap,
        );
      }
    } on _CaptureOperationTimedOut {
      FrameCaptureResult? aborted;
      if (_frameCapturePort case final AbortableFrameCapturePort abortable) {
        try {
          aborted = await _awaitCaptureOperation<FrameCaptureResult>(
            abortable.abort(),
            _frameCaptureStopTimeout,
          );
        } on Object {
          // The capture is already abandoned; keep the timeout diagnostic.
        }
      }
      _recordCaptureFailure(
        attempt,
        StateError(
          'Frame capture stop timed out after '
          '${_frameCaptureStopTimeout.inMilliseconds} ms; capture was abandoned.',
        ),
        result: aborted,
      );
    } catch (error) {
      _recordCaptureFailure(attempt, error);
    }
    return attempt.summary;
  }

  void _recordCaptureFailure(
    _CaptureAttempt attempt,
    Object error, {
    FrameCaptureResult? result,
  }) {
    final detail = error.toString();
    attempt.summary = ReplayCaptureSummary(
      path: result?.path == null ? null : attempt.summaryPath,
      videoOffsetMs: attempt.videoOffsetMs,
      rows: result?.rows ?? 0,
      frameGaps: result?.frameGaps ?? 0,
      maxFrameGap: result?.maxFrameGap ?? 0,
      error: detail,
    );
    _emit(
      ReplayBatchEventType.diagnostic,
      replayIndex: attempt.replayIndex,
      message: _dataOnly
          ? 'Frame capture for replay ${attempt.replayIndex} failed. The batch will continue.'
          : 'Frame capture for replay ${attempt.replayIndex} failed. The video recording will continue.',
      error: StateError(
        'Frame capture for replay ${attempt.replayIndex} failed, but the ${_dataOnly ? 'batch' : 'video recording'} will continue: $detail',
      ),
    );
  }

  ReplayCaptureSummary? _captureSummaryFor(int replayIndex) {
    final attempt = _captureAttempt;
    return attempt?.replayIndex == replayIndex ? attempt?.summary : null;
  }

  String _frameCapturePath(String directory, int replayIndex) {
    final separator =
        directory.endsWith('/') || directory.endsWith('\\') ? '' : '/';
    return '$directory$separator${_frameCaptureFileName(replayIndex)}';
  }

  String _frameCaptureFileName(int replayIndex) {
    final number = replayIndex.toString().padLeft(3, '0');
    return 'replay_$number.frames.jsonl';
  }

  Future<T> _awaitCaptureOperation<T>(
    Future<T> operation,
    Duration timeout,
  ) async {
    final marker = Object();
    final result = await Future.any<Object?>(<Future<Object?>>[
      operation,
      Future<void>.delayed(Duration.zero)
          .then((_) => clock.delay(timeout))
          .then<Object?>((_) => marker),
    ]);
    if (identical(result, marker)) {
      throw const _CaptureOperationTimedOut();
    }
    return result as T;
  }

  Future<ReplayBatchResult> _finishFailure(
    ReplayBatchRequest request,
    List<ReplayResult> replayResults,
    Object error, {
    OrganizedOutput? combinedOutput,
    RecordedOutput? combinedSourceOutput,
    required String detail,
  }) async {
    var finalError = error;
    try {
      await _writeSummary(
        request,
        replayResults,
        outcome: ReplaySummaryOutcome.failed,
        combinedOutput: combinedOutput,
        combinedSourceOutput: combinedSourceOutput,
        error: error,
      );
    } catch (summaryError) {
      finalError = _combineErrors(finalError, summaryError);
    }
    _setState(ReplayBatchState.failed, detail);
    _emit(
      ReplayBatchEventType.failed,
      message: detail,
      error: finalError,
    );
    return ReplayBatchResult(
      outcome: ReplayBatchOutcome.failed,
      replays: List.unmodifiable(replayResults),
      combinedOutput: combinedOutput,
      combinedSourceOutput: combinedSourceOutput,
      error: finalError,
    );
  }

  Future<ReplayBatchResult> _finishStopped(
    ReplayBatchRequest request,
    List<ReplayResult> replayResults, {
    OrganizedOutput? combinedOutput,
    RecordedOutput? combinedSourceOutput,
    Object? error,
  }) async {
    Object? finalError = error;
    try {
      await _writeSummary(
        request,
        replayResults,
        outcome: ReplaySummaryOutcome.stopped,
        combinedOutput: combinedOutput,
        combinedSourceOutput: combinedSourceOutput,
        error: error,
      );
    } catch (summaryError) {
      finalError = _combineErrors(finalError, summaryError);
    }
    final detail = _dataOnly
        ? (finalError == null
            ? 'Capturing stopped. Any frame data has been preserved.'
            : 'Capturing stopped, but saving needs attention. Check your output folder.')
        : finalError == null
            ? 'Recording stopped. Any available output has been preserved.'
            : 'Recording stopped, but saving needs attention. Check OBS and your output folder.';
    _setState(ReplayBatchState.stopped, detail);
    _emit(ReplayBatchEventType.stopped, message: detail, error: finalError);
    return ReplayBatchResult(
      outcome: ReplayBatchOutcome.stopped,
      replays: List.unmodifiable(replayResults),
      combinedOutput: combinedOutput,
      combinedSourceOutput: combinedSourceOutput,
      error: finalError,
    );
  }

  Future<void> _writeSummary(
    ReplayBatchRequest request,
    Iterable<ReplayResult> replayResults, {
    required ReplaySummaryOutcome outcome,
    OrganizedOutput? combinedOutput,
    RecordedOutput? combinedSourceOutput,
    Object? error,
  }) {
    return summaryWriter.write(
      outputDirectory: request.options.outputDirectory,
      summary: ReplayBatchSummary.fromResults(
        updatedAt: DateTime.now(),
        outcome: outcome,
        replays: replayResults,
        combinedOutput: combinedOutput,
        combinedSourceOutput: combinedSourceOutput,
        error: error,
        videoMode: request.options.videoMode,
      ),
    );
  }

  void _validateRequest(ReplayBatchRequest request) {
    if (request.replayCount <= 0) {
      throw ArgumentError.value(
        request.replayCount,
        'replayCount',
        'must be greater than zero',
      );
    }
    if (request.options.outputDirectory.trim().isEmpty) {
      throw ArgumentError.value(
        request.options.outputDirectory,
        'outputDirectory',
        'must not be empty',
      );
    }
    final timing = request.timing;
    if (timing.pollInterval <= Duration.zero) {
      throw ArgumentError.value(
        timing.pollInterval,
        'pollInterval',
        'must be greater than zero',
      );
    }
    if (timing.startTimeout < Duration.zero ||
        timing.replayTimeout < Duration.zero ||
        timing.returnToListTimeout < Duration.zero ||
        timing.resultDelay < Duration.zero ||
        timing.startupDelay < Duration.zero ||
        timing.menuDelay < Duration.zero ||
        timing.actionDelay < Duration.zero ||
        timing.screenCheckTimeout <= Duration.zero ||
        timing.frameCaptureStopTimeout <= Duration.zero) {
      throw ArgumentError('Batch timing values must not be negative.');
    }
    if (timing.listConfirmationPolls <= 0) {
      throw ArgumentError.value(
        timing.listConfirmationPolls,
        'listConfirmationPolls',
        'must be greater than zero',
      );
    }
    // Force validation of the duration-derived missing-read threshold.
    timing.absentPollsRequired;
    timing.matchWinFrozenPollsRequired;
  }

  void _setState(ReplayBatchState state, String detail) {
    _state = state;
    _detail = detail;
    _emit(
      ReplayBatchEventType.stateChanged,
      message: detail,
    );
  }

  void _emit(
    ReplayBatchEventType type, {
    int? replayIndex,
    String? message,
    Object? error,
    OrganizedOutput? output,
  }) {
    final sink = onEvent;
    if (sink == null) {
      return;
    }
    try {
      sink(
        ReplayBatchEvent(
          type: type,
          progress: _progress,
          replayIndex: replayIndex,
          message: message,
          error: error,
          output: output,
        ),
      );
    } catch (_) {
      // A UI listener must not interrupt a recording lifecycle.
    }
  }

  String _reasonLabel(ReplayCompletionReason? reason) {
    switch (reason) {
      case ReplayCompletionReason.matchResultEvent:
        return 'match result event';
      case ReplayCompletionReason.battleStateDisappeared:
        return 'sustained missing battle state';
      case ReplayCompletionReason.matchWinFrozen:
        return 'match-win pose over a frozen frame';
      case null:
        return 'unknown reason';
    }
  }

  Object _combineErrors(Object? first, Object? second) {
    if (first == null) {
      return second ?? StateError('The batch failed without an error detail.');
    }
    if (second == null) {
      return first;
    }
    return StateError('$first; safe stop/finalize also failed: $second');
  }

  Object? _combineOptionalErrors(Object? first, Object? second) {
    if (first == null) {
      return second;
    }
    if (second == null) {
      return first;
    }
    return _combineErrors(first, second);
  }
}

enum _WaitStatus {
  satisfied,
  timeout,
  stopped,
}

class _CaptureAttempt {
  _CaptureAttempt({
    required this.replayIndex,
    required this.outputPath,
    required this.summaryPath,
  });

  final int replayIndex;
  final String outputPath;
  final String summaryPath;
  int videoOffsetMs = 0;
  bool started = false;
  bool stopped = false;
  ReplayCaptureSummary? summary;
}

class _CaptureOperationTimedOut implements Exception {
  const _CaptureOperationTimedOut();
}

class _CombinedStop {
  const _CombinedStop({
    required this.output,
    required this.source,
    required this.error,
  });

  final OrganizedOutput? output;
  final RecordedOutput? source;
  final Object? error;
}

class TimeoutException implements Exception {
  const TimeoutException(this.message);

  final String message;

  @override
  String toString() => message;
}
