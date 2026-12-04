import 'setup_models.dart';

const int matchResultEventType = 15;

class BattleSnapshot {
  BattleSnapshot({
    required this.enginePresent,
    required this.frame,
    required Set<int> events,
    this.matchWon = false,
  }) : events = Set.unmodifiable(events);

  const BattleSnapshot.empty()
      : enginePresent = false,
        frame = null,
        events = const <int>{},
        matchWon = false;

  final bool enginePresent;
  final int? frame;
  final Set<int> events;
  final bool matchWon;
}

enum ReplayCompletionReason {
  matchResultEvent,
  battleStateDisappeared,
  matchWinFrozen,
}

/// Detects replay completion from noisy snapshots without treating a pause as
/// the end of a battle.
class ReplayCompletionDetector {
  ReplayCompletionDetector({
    required this.absentPollsRequired,
    required this.matchWinFrozenPollsRequired,
  }) {
    if (absentPollsRequired <= 0) {
      throw ArgumentError.value(
        absentPollsRequired,
        'absentPollsRequired',
        'must be greater than zero',
      );
    }
    if (matchWinFrozenPollsRequired <= 0) {
      throw ArgumentError.value(
        matchWinFrozenPollsRequired,
        'matchWinFrozenPollsRequired',
        'must be greater than zero',
      );
    }
  }

  final int absentPollsRequired;
  final int matchWinFrozenPollsRequired;
  int? lastFrame;
  bool battleStarted = false;
  int absentPolls = 0;
  int matchWinFrozenPolls = 0;
  bool _lastMatchWon = false;
  ReplayCompletionReason? reason;

  bool observe(BattleSnapshot snapshot) {
    if (snapshot.enginePresent && snapshot.frame != null) {
      absentPolls = 0;
      final frozen = lastFrame != null && snapshot.frame == lastFrame;
      if (lastFrame != null && !frozen) {
        battleStarted = true;
      }
      if (battleStarted && frozen && snapshot.matchWon && _lastMatchWon) {
        matchWinFrozenPolls++;
      } else {
        matchWinFrozenPolls = 0;
      }
      lastFrame = snapshot.frame;
      _lastMatchWon = snapshot.matchWon;
    } else {
      matchWinFrozenPolls = 0;
      _lastMatchWon = false;
      if (battleStarted) {
        absentPolls++;
      }
    }

    if (!battleStarted) {
      return false;
    }
    if (snapshot.events.contains(matchResultEventType)) {
      reason = ReplayCompletionReason.matchResultEvent;
      return true;
    }
    if (absentPolls >= absentPollsRequired) {
      reason = ReplayCompletionReason.battleStateDisappeared;
      return true;
    }
    if (matchWinFrozenPolls >= matchWinFrozenPollsRequired) {
      reason = ReplayCompletionReason.matchWinFrozen;
      return true;
    }
    return false;
  }
}

int absentPollsForInterval(
  Duration pollInterval, {
  Duration absentReadWindow = const Duration(seconds: 3),
}) {
  if (pollInterval <= Duration.zero) {
    throw ArgumentError.value(
      pollInterval,
      'pollInterval',
      'must be greater than zero',
    );
  }
  if (absentReadWindow <= Duration.zero) {
    throw ArgumentError.value(
      absentReadWindow,
      'absentReadWindow',
      'must be greater than zero',
    );
  }
  final intervalMicros = pollInterval.inMicroseconds;
  final windowMicros = absentReadWindow.inMicroseconds;
  final roundedUp = (windowMicros + intervalMicros - 1) ~/ intervalMicros;
  return roundedUp < 4 ? 4 : roundedUp;
}

class ReplayBatchTiming {
  const ReplayBatchTiming({
    this.pollInterval = const Duration(milliseconds: 10),
    this.startTimeout = const Duration(seconds: 45),
    this.replayTimeout = const Duration(minutes: 30),
    this.returnToListTimeout = const Duration(seconds: 20),
    this.resultDelay = const Duration(seconds: 7),
    this.startupDelay = const Duration(seconds: 5),
    this.menuDelay = const Duration(seconds: 2),
    this.actionDelay = const Duration(milliseconds: 800),
    this.screenCheckTimeout = const Duration(seconds: 5),
    this.frameCaptureStopTimeout = const Duration(seconds: 3),
    this.absentReadWindow = const Duration(seconds: 3),
    this.matchWinFreezeWindow = const Duration(seconds: 2),
    this.listConfirmationPolls = 4,
  });

  final Duration pollInterval;
  final Duration startTimeout;
  final Duration replayTimeout;
  final Duration returnToListTimeout;
  final Duration resultDelay;
  final Duration startupDelay;
  final Duration menuDelay;
  final Duration actionDelay;
  final Duration screenCheckTimeout;
  final Duration frameCaptureStopTimeout;
  final Duration absentReadWindow;
  final Duration matchWinFreezeWindow;
  final int listConfirmationPolls;

  int get absentPollsRequired =>
      absentPollsForInterval(pollInterval, absentReadWindow: absentReadWindow);

  int get matchWinFrozenPollsRequired => absentPollsForInterval(
        pollInterval,
        absentReadWindow: matchWinFreezeWindow,
      );
}

enum ReplayBatchState {
  idle,
  preparing,
  startingRecording,
  openingReplay,
  waitingForBattleStart,
  recordingReplay,
  waitingForReplayEnd,
  stoppingRecording,
  returningToReplayList,
  completed,
  failed,
  stopped,
}

enum ReplayBatchOutcome {
  completed,
  failed,
  stopped,
}

enum ReplayBatchEventType {
  started,
  stateChanged,
  replayStarted,
  battleStarted,
  replayCompleted,
  outputSaved,
  replayFailed,
  replayStopped,
  diagnostic,
  stopped,
  completed,
  failed,
}

class ReplayBatchProgress {
  const ReplayBatchProgress({
    required this.state,
    required this.totalReplays,
    required this.currentReplay,
    required this.completedReplays,
    this.detail,
    this.outputPath,
  });

  final ReplayBatchState state;
  final int totalReplays;
  final int currentReplay;
  final int completedReplays;
  final String? detail;
  final String? outputPath;

  double get fraction {
    if (totalReplays <= 0) {
      return 0;
    }
    return (completedReplays / totalReplays).clamp(0, 1).toDouble();
  }
}

class ReplayBatchEvent {
  const ReplayBatchEvent({
    required this.type,
    required this.progress,
    this.replayIndex,
    this.message,
    this.error,
    this.output,
  });

  final ReplayBatchEventType type;
  final ReplayBatchProgress progress;
  final int? replayIndex;
  final String? message;
  final Object? error;
  final OrganizedOutput? output;
}

class RecordedOutput {
  const RecordedOutput(this.path);

  final String path;
}

class OrganizedOutput {
  const OrganizedOutput({
    required this.path,
    required this.partial,
    this.replayIndex,
  });

  final String path;
  final bool partial;
  final int? replayIndex;
}

enum FrameCaptureEndReason {
  completed,
  stopped,
  timeout,
  failed,
  aborted,
}

/// Statistics returned by a frame-capture adapter when a replay is stopped.
class FrameCaptureResult {
  const FrameCaptureResult({
    this.rows = 0,
    this.frameGaps = 0,
    this.maxFrameGap = 0,
    this.readErrors = 0,
    this.path,
    this.error,
  });

  final int rows;
  final int frameGaps;
  final int maxFrameGap;
  final int readErrors;
  final String? path;
  final String? error;
}

/// Per-replay capture metadata saved in `summary.json`.
class ReplayCaptureSummary {
  const ReplayCaptureSummary({
    required this.videoOffsetMs,
    required this.rows,
    required this.frameGaps,
    required this.maxFrameGap,
    this.path,
    this.error,
  });

  final String? path;
  final int videoOffsetMs;
  final int rows;
  final int frameGaps;
  final int maxFrameGap;
  final String? error;

  Map<String, Object?> toJson() => <String, Object?>{
        'path': path,
        'videoOffsetMs': videoOffsetMs,
        'rows': rows,
        'frameGaps': frameGaps,
        'maxFrameGap': maxFrameGap,
        'error': error,
      };
}

enum ReplayResultStatus {
  recorded,
  failed,
  stopped,
}

class ReplayResult {
  const ReplayResult({
    required this.index,
    required this.status,
    this.output,
    this.sourceOutput,
    this.error,
    this.capture,
  });

  final int index;
  final ReplayResultStatus status;
  final OrganizedOutput? output;
  final RecordedOutput? sourceOutput;
  final Object? error;
  final ReplayCaptureSummary? capture;
}

class ReplayBatchResult {
  const ReplayBatchResult({
    required this.outcome,
    required this.replays,
    this.combinedOutput,
    this.combinedSourceOutput,
    this.error,
  });

  final ReplayBatchOutcome outcome;
  final List<ReplayResult> replays;
  final OrganizedOutput? combinedOutput;
  final RecordedOutput? combinedSourceOutput;
  final Object? error;

  bool get succeeded => outcome == ReplayBatchOutcome.completed;
}

class ReplayBatchRequest {
  const ReplayBatchRequest({
    required this.replayCount,
    required this.options,
    this.timing = const ReplayBatchTiming(),
  });

  final int replayCount;
  final RecordingOptions options;
  final ReplayBatchTiming timing;
}
