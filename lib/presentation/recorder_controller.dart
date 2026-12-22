import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../domain/recorder_contracts.dart';
import '../domain/finder_contracts.dart';
import '../domain/notes_models.dart';
import '../domain/replay_batch.dart';
import '../domain/setup_models.dart';
import '../services/output_directory_picker.dart';
import '../services/obs_connection_service.dart';
import '../services/batch_output_directory.dart';
import '../services/recorder_preferences.dart';
import '../services/bmp_image.dart';
import '../services/obs_screen_guard.dart';
import '../services/output_launcher.dart';
import '../services/setup_locations.dart';
import '../services/output_directory_preflight.dart';
import '../services/replay_batch_engine.dart';
import '../services/notes_repository.dart';
import '../services/summary_writer.dart';
import 'recorder_blocker.dart';
import 'replay_timeline.dart';

typedef ReplayBatchEngineFactory = RecordingEngine Function({
  required ReplayMonitorPort monitor,
  required MenuInputPort menuInput,
  required ObsRecorderPort obs,
  required OutputOrganizerPort organizer,
  required ReplayBatchEventSink onEvent,
});

typedef OutputDirectoryPicker = Future<String?> Function();

/// A platform-neutral view model for the recorder screen.
///
/// Native adapters are injected through [NativeRecorderBackend]. The
/// controller owns the short-lived ports for a batch, forwards engine events
/// to the UI, and keeps all start/stop lifecycle guards in one place.
class RecorderController extends ChangeNotifier {
  RecorderController({
    required this.backend,
    this.obsConnection,
    this.setupInspector,
    this.preferences,
    this.finder,
    this.notesRepository,
    this.screenThumbnailSource,
    ScreenReferenceStore? screenReferenceStore,
    bool Function()? platformIsLinux,
    BatchOutputDirectory? batchDirectories,
    OutputLauncher? outputLauncher,
    this.engineFactory = _createReplayBatchEngine,
    this.directoryPicker = pickOutputDirectory,
    this.outputPreflight = const FileOutputDirectoryPreflight(),
    RecordingOptions options = const RecordingOptions(),
  })  : _options = options,
        _screenReferenceStore =
            screenReferenceStore ?? FileScreenReferenceStore(),
        batchDirectories = batchDirectories ?? BatchOutputDirectory(),
        outputLauncher = outputLauncher ?? OutputLauncher(),
        _platformIsLinux = platformIsLinux ?? (() => Platform.isLinux) {
    obsConnection?.addListener(_onObsChanged);
  }

  final NativeRecorderBackend backend;
  final ObsConnectionService? obsConnection;
  final RecorderPreferences? preferences;
  final FinderPort? finder;
  final NotesRepository? notesRepository;
  final ObsThumbnailSource? screenThumbnailSource;
  final ScreenReferenceStore _screenReferenceStore;
  final bool Function() _platformIsLinux;
  final BatchOutputDirectory batchDirectories;
  final OutputLauncher outputLauncher;
  LocalSetupLocations setupLocations = const LocalSetupLocations();
  final List<String> _recentOutputPaths = [];
  List<String> get recentOutputPaths => List.unmodifiable(_recentOutputPaths);
  String? _recentOutputDirectory;
  String? _finderDirectory;
  bool _initialized = false;
  final Map<ScreenCheck, bool> _screenReferenceStatus = {
    for (final check in ScreenCheck.values) check: false,
  };
  String? preferenceNotice;

  Future<SetupReport> Function()? setupInspector;
  Future<void>? _allReadinessFuture;
  bool _isRefreshingSetup = false;
  Completer<void>? _batchDone;
  String? batchOutputDirectory;
  FinderRunInfo? _finderRun;
  String? _finderError;
  String? _finderBatchLabel;
  DateTime? _finderStartedAt;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    final before = _options;
    final saved = await preferences?.load();
    if (_disposed) return;
    if (saved != null && identical(before, _options)) {
      T readEnum<T extends Enum>(
        List<T> values,
        String key,
        T fallback, {
        Map<String, T> aliases = const {},
      }) {
        final stored = saved[key];
        if (stored is String) {
          final alias = aliases[stored];
          if (alias != null) return alias;
        }
        for (final value in values) {
          if (value.name == stored) return value;
        }
        return fallback;
      }

      final path = saved['outputDirectory'];
      final count = saved['customReplayCount'];
      _options = _options.copyWith(
        replayCount: readEnum(
            ReplayCountOption.values, 'replayCount', _options.replayCount),
        inputMode: readEnum(
          InputMode.values,
          'inputMode',
          _options.inputMode,
          aliases: {'virtualController': InputMode.controller},
        ),
        customReplayCount:
            count is int && count > 0 && count <= 1000 ? count : 1,
        outputDirectory: _storedPath(path) ?? _options.outputDirectory,
        captureFrameData: saved['captureFrameData'] is bool
            ? saved['captureFrameData'] as bool
            : _options.captureFrameData,
        screenGuardEnabled: saved['screenGuardEnabled'] is bool
            ? saved['screenGuardEnabled'] as bool
            : _options.screenGuardEnabled,
      );
      setupLocations = LocalSetupLocations(
        gameDirectory: _storedPath(saved['gameDirectory']),
        replayDirectory: _storedPath(saved['replayDirectory']),
      );
      final recent = saved['recentOutputs'];
      if (recent is List) {
        _recentOutputPaths
            .addAll(recent.map(_storedPath).whereType<String>().take(20));
      }
      _recentOutputDirectory = _storedPath(saved['recentOutputDirectory']);
      _finderDirectory = _storedPath(saved['finderDirectory']);
    }
    await refreshScreenReferences();
    notifyListeners();
  }

  String? _storedPath(Object? value) {
    if (value is! String ||
        value.isEmpty ||
        value.length > 32767 ||
        value.contains('\u0000')) {
      return null;
    }
    if (!File(value).isAbsolute) return null;
    return value;
  }

  void _savePreferences() {
    final store = preferences;
    if (store == null) return;
    unawaited(store.save({
      'outputDirectory': _options.outputDirectory,
      'inputMode': _options.inputMode.name,
      'replayCount': _options.replayCount.name,
      'customReplayCount': _options.customReplayCount,
      'videoMode': _options.videoMode.name,
      'captureFrameData': _options.captureFrameData,
      'screenGuardEnabled': _options.screenGuardEnabled,
      'gameDirectory': setupLocations.gameDirectory,
      'replayDirectory': setupLocations.replayDirectory,
      'recentOutputs': List<String>.of(_recentOutputPaths),
      'recentOutputDirectory': _recentOutputDirectory,
      'finderDirectory': _finderDirectory,
    }).catchError((Object _) {
      preferenceNotice =
          'Your choices could not be remembered. You can still record in this session.';
      notifyListeners();
    }));
  }

  Future<void> browseGameDirectory() => _browseSetupDirectory(game: true);
  Future<void> browseReplayDirectory() => _browseSetupDirectory(game: false);

  Future<void> _browseSetupDirectory({required bool game}) async {
    if (_isBusy || _isPickingDirectory) return;
    _isPickingDirectory = true;
    notifyListeners();
    try {
      final selected = await directoryPicker();
      if (_disposed || _isBusy || selected == null) return;
      final path = _storedPath(selected);
      if (path == null || !await Directory(path).exists()) {
        throw StateError('Choose an existing folder on this computer.');
      }
      setupLocations = LocalSetupLocations(
        gameDirectory: game ? path : setupLocations.gameDirectory,
        replayDirectory: game ? setupLocations.replayDirectory : path,
      );
      _savePreferences();
      await refreshAllReadiness();
    } catch (error) {
      _error = StateError(_friendlyError(error));
    } finally {
      _isPickingDirectory = false;
      notifyListeners();
    }
  }

  Future<void> useAutomaticLocations() async {
    if (_isBusy) return;
    setupLocations = const LocalSetupLocations();
    _savePreferences();
    await refreshAllReadiness();
  }

  Future<void> openObsDownload() async {
    try {
      await outputLauncher.openObsDownload();
    } catch (error) {
      _error = StateError(
          'Could not open your browser. Visit obsproject.com/download to get OBS Studio.');
      notifyListeners();
    }
  }

  Future<void> openOutputFolder() async {
    final path = batchOutputDirectory ??
        _recentOutputDirectory ??
        _options.outputDirectory;
    try {
      if (!await Directory(path).exists()) {
        throw StateError(
            'This folder is no longer available. Choose another output folder.');
      }
      await outputLauncher.openFolder(Directory(path).absolute.path);
    } catch (error) {
      _error = StateError(_friendlyError(error));
      notifyListeners();
    }
  }

  Future<void> openOutput(String path) async {
    try {
      if (!_outputPaths.contains(path) && !_recentOutputPaths.contains(path)) {
        throw StateError('Choose a recording listed by Afterimage.');
      }
      final extension = path.split('.').last.toLowerCase();
      if (!const {
        'mp4',
        'mkv',
        'mov',
        'webm',
        'flv',
        'avi',
        'm4v',
        'ts',
        'mpeg',
        'mpg'
      }.contains(extension)) {
        throw StateError(
            'Open the output folder to inspect this recording format.');
      }
      if (!await File(path).exists()) {
        throw StateError(
            'This recording was moved or deleted. Open the output folder to look for it.');
      }
      await outputLauncher.openVideo(File(path).absolute.path);
    } catch (error) {
      _error = StateError(_friendlyError(error));
      notifyListeners();
    }
  }

  Future<void> refreshAllReadiness() {
    if (_liveActive) return Future.value();
    final current = _allReadinessFuture;
    if (current != null) return current;
    final future = _refreshAllReadiness();
    _allReadinessFuture = future;
    return future.whenComplete(() {
      if (identical(_allReadinessFuture, future)) _allReadinessFuture = null;
    });
  }

  Future<void> _refreshAllReadiness() async {
    _isRefreshingSetup = true;
    notifyListeners();
    try {
      await _readinessFuture;
      final inspect = setupInspector;
      if (inspect == null) {
        await refreshReadiness();
        return;
      }
      final report = await inspect();
      setSetupReport(report);
      final native = report.checkFor(SetupCheckId.nativeRecorderBackend);
      final keyboard = report.checkFor(SetupCheckId.keyboardInput);
      final controller = report.checkFor(SetupCheckId.controllerInput);
      if (native != null && keyboard != null && controller != null) {
        _backendReadiness = NativeBackendReadiness(
            available: native.isReady, detail: native.detail);
        _inputReadiness
          ..clear()
          ..addAll({
            InputMode.keyboard: NativeBackendReadiness(
                available: keyboard.isReady, detail: keyboard.detail),
            InputMode.controller: NativeBackendReadiness(
                available: controller.isReady, detail: controller.detail),
          });
      } else {
        await refreshReadiness();
      }
    } catch (error) {
      setSetupReport(null);
      _error = StateError('Could not check recording requirements. Try again.');
      rethrow;
    } finally {
      _isRefreshingSetup = false;
      notifyListeners();
    }
  }

  Future<void> stopAndWait() async {
    if (_liveActive) {
      final done = _liveDone;
      await setLiveCapture(false);
      await done?.future;
    }
    final done = _batchDone;
    await requestStop();
    await done?.future;
  }

  final ReplayBatchEngineFactory engineFactory;
  final OutputDirectoryPicker directoryPicker;
  final OutputDirectoryPreflight outputPreflight;

  RecordingOptions _options;
  SetupReport? _setupReport;
  NativeBackendReadiness? _backendReadiness;
  final Map<InputMode, NativeBackendReadiness> _inputReadiness = {};
  bool _isChecking = false;
  bool _isPickingDirectory = false;
  bool _isBusy = false;
  bool _stopRequested = false;
  ReplayBatchState _state = ReplayBatchState.idle;
  ReplayBatchProgress _progress = const ReplayBatchProgress(
    state: ReplayBatchState.idle,
    totalReplays: 0,
    currentReplay: 0,
    completedReplays: 0,
  );
  final List<ReplayBatchEvent> _events = [];
  final List<String> _outputPaths = [];
  // Per-replay outcomes are kept here rather than derived from `_events`,
  // which is a bounded buffer that drops the earliest entries on a long batch.
  final Map<int, ReplayOutcome> _replayOutcomes = {};
  DateTime? _batchStartedAt;
  DateTime? _batchEndedAt;
  ReplayBatchResult? _result;
  Object? _error;
  RecordingEngine? _activeEngine;
  Future<void>? _readinessFuture;
  int _readinessGeneration = 0;
  bool _disposed = false;
  bool _liveActive = false;
  bool _liveStopping = false;
  bool _liveStopRequested = false;
  int _liveGames = 0;
  LiveCapturePort? _livePort;
  Completer<void>? _liveDone;

  bool get liveCaptureSupported =>
      backend is LiveCaptureAwareNativeRecorderBackend && frameCaptureSupported;
  bool get liveCaptureActive => _liveActive;
  bool get liveCaptureStopping => _liveStopping;
  int get liveCaptureGames => _liveGames;

  Future<void> setLiveCapture(bool enabled) async {
    if (!enabled) {
      if (!_liveActive || _liveStopping) return;
      _liveStopping = true;
      _liveStopRequested = true;
      notifyListeners();
      final port = _livePort;
      if (port != null) {
        try {
          await port.stop();
        } catch (_) {
          // The session's completion handler reports the failure.
        }
      }
      return;
    }
    if (_liveActive ||
        _isBusy ||
        isChecking ||
        _allReadinessFuture != null ||
        _readinessFuture != null ||
        _isPickingDirectory ||
        !liveCaptureSupported) {
      return;
    }
    _liveActive = true;
    _liveStopping = false;
    _liveStopRequested = false;
    _liveGames = 0;
    _liveDone = Completer<void>();
    _error = null;
    notifyListeners();
    try {
      final path = _options.outputDirectory.trim();
      if (path.isEmpty) {
        throw StateError(
            'Choose an output folder before starting live capture.');
      }
      final output = await outputPreflight.check(path);
      if (!output.ready) throw StateError(output.detail);
      if (_liveStopRequested || _disposed) return;
      final port = await (backend as LiveCaptureAwareNativeRecorderBackend)
          .openLiveCapture();
      _livePort = port;
      // Attach the result handler before startup: an attach failure completes
      // both the startup and finished futures.
      final completion = port.finished.then<(String?, Object?)>(
          (value) => (value, null),
          onError: (Object e) => (null, e));
      await port.start(
          outputParent: Directory(path).absolute.path,
          onGame: (count) {
            _liveGames = count;
            notifyListeners();
          });
      if (_liveStopRequested || _disposed) {
        unawaited(port.stop().catchError((Object _) {}));
      }
      final (directory, failure) = await completion;
      if (failure != null) throw failure;
      if (directory != null &&
          finder?.available == true &&
          _platformIsLinux()) {
        try {
          await finder!.startBatch(directory, reference: false, clips: false);
        } catch (error) {
          _finderError = 'Notes failed to start: $error';
        }
      }
    } catch (error) {
      _error = error;
    } finally {
      _livePort = null;
      _liveActive = false;
      _liveStopping = false;
      _liveDone?.complete();
      notifyListeners();
    }
  }

  void _onObsChanged() => notifyListeners();

  @override
  void dispose() {
    obsConnection?.removeListener(_onObsChanged);
    unawaited(requestStop());
    unawaited(setLiveCapture(false));
    _disposed = true;
    _readinessGeneration++;
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  RecordingOptions get options => _options;

  SetupReport? get setupReport => _setupReport;

  NativeBackendReadiness? get backendReadiness => _backendReadiness;

  NativeBackendReadiness? readinessFor(InputMode inputMode) =>
      _inputReadiness[inputMode];

  bool get frameCaptureSupported =>
      backend is FrameCaptureAwareNativeRecorderBackend &&
      (backend as FrameCaptureAwareNativeRecorderBackend).supportsFrameCapture;

  bool get screenReferencesTaught => ScreenCheck.values
      .every((check) => _screenReferenceStatus[check] == true);

  Future<void> refreshScreenReferences() async {
    for (final check in ScreenCheck.values) {
      _screenReferenceStatus[check] = await _readScreenReference(check) != null;
    }
    notifyListeners();
  }

  Future<RgbImage?> readScreenReference(ScreenCheck check) =>
      _readScreenReference(check);

  Future<RgbImage?> _readScreenReference(ScreenCheck check) async {
    try {
      final bytes = await _screenReferenceStore.readBmp(check);
      return bytes == null ? null : decodeBmpImage(bytes);
    } on Object {
      return null;
    }
  }

  Future<RgbImage> teachScreen(ScreenCheck check) async {
    if (_isBusy || _liveActive) {
      throw StateError('Screens cannot be taught while a batch is running.');
    }
    final source = screenThumbnailSource ??
        (obsConnection is ObsThumbnailSource ? obsConnection : null);
    if (source == null) {
      throw StateError('Connect OBS before teaching a game screen.');
    }
    final image = await source.captureThumbnail();
    if (_isBusy) {
      throw StateError('Screens cannot be taught while a batch is running.');
    }
    final bytes = image.bmpBytes;
    if (bytes == null) {
      throw StateError('OBS did not return BMP bytes for the screen image.');
    }
    await _screenReferenceStore.writeBmp(check, bytes);
    _screenReferenceStatus[check] = true;
    notifyListeners();
    return image;
  }

  String get frameCaptureUnavailableReason {
    if (backend case final FrameCaptureAwareNativeRecorderBackend capable) {
      final detail = capable.frameCaptureUnsupportedReason?.trim();
      if (detail != null && detail.isNotEmpty) return detail;
    }
    return Platform.isWindows
        ? 'Frame capture is not available on Windows yet.'
        : 'Frame capture is not available in this build.';
  }

  bool get isChecking =>
      _isChecking || _isRefreshingSetup || (obsConnection?.isChecking ?? false);

  bool get isPickingDirectory => _isPickingDirectory;

  bool get isBusy => _isBusy;

  bool get isRunning => _activeEngine?.isRunning ?? _isBusy;

  bool get isStopping => _stopRequested;

  ReplayBatchState get state => _state;

  ReplayBatchProgress get progress => _progress;

  /// How long the current or most recent batch has been running.
  ///
  /// A batch can run for hours, so the interface shows elapsed time rather than
  /// leaving the user to guess whether anything is still happening.
  Duration? get elapsed {
    final startedAt = _batchStartedAt;
    if (startedAt == null) return null;
    // Freeze at the moment the batch ended, otherwise a finished batch left on
    // screen keeps inflating its own duration on every rebuild.
    return (_batchEndedAt ?? DateTime.now()).difference(startedAt);
  }

  List<ReplayBatchEvent> get events => List.unmodifiable(_events);

  /// What the engine has reported about each replay so far, by replay number.
  Map<int, ReplayOutcome> get replayOutcomes =>
      Map.unmodifiable(_replayOutcomes);

  List<String> get outputPaths => List.unmodifiable(_outputPaths);

  ReplayBatchResult? get result => _result;

  FinderRunInfo? get finderRun => _finderRun;

  String? get finderError => _finderError;

  String? get finderBatchLabel => _finderBatchLabel;

  DateTime? get finderStartedAt => _finderStartedAt;

  bool get notesAvailable =>
      finder?.available == true && notesRepository != null;

  Object? get error => _error;

  String? get latestMessage {
    for (var index = _events.length - 1; index >= 0; index--) {
      final message = _events[index].message;
      if (message != null && message.trim().isNotEmpty) {
        return message;
      }
    }
    return _progress.detail;
  }

  /// Every reason the Start action is currently locked, most important first.
  ///
  /// The engine's own preconditions live here rather than in a widget, so the
  /// interface renders reasons and never invents them. Ordering comes from
  /// [RecorderBlockerId], which is declared in the sequence a new user has to
  /// resolve them in.
  List<RecorderBlocker> get blockers {
    final found = <RecorderBlockerId, RecorderBlocker>{};
    void add(RecorderBlocker blocker) =>
        found.putIfAbsent(blocker.id, () => blocker);

    final report = _setupReport;
    if (report == null) {
      add(const RecorderBlocker(
        id: RecorderBlockerId.checksRunning,
        label: 'Checks',
        message: 'Afterimage is still checking this computer.',
      ));
    } else {
      for (final check in report.blockingChecks) {
        if (_options.videoMode == VideoMode.none &&
            check.id == SetupCheckId.obsWebSocket) {
          continue;
        }
        final blocker = blockerForCheck(check);
        if (blocker != null) {
          add(blocker);
        }
      }
    }

    if (_options.videoMode != VideoMode.none &&
        obsConnection != null &&
        obsConnection!.result?.ready != true) {
      add(RecorderBlocker(
        id: RecorderBlockerId.obsConnection,
        label: 'OBS',
        message:
            obsConnection!.result?.detail ?? 'Connect OBS before recording.',
        action: RecorderBlockerAction.connectObs,
      ));
    }

    final readiness = readinessFor(_options.inputMode);
    if (readiness == null) {
      add(const RecorderBlocker(
        id: RecorderBlockerId.inputChecking,
        label: 'Replay controls',
        message: 'Afterimage is still checking the selected replay controls.',
        source: RecorderBlockerSource.options,
      ));
    } else if (!readiness.available) {
      // An unavailable input mode never falls back to another one. The batch
      // stays locked and says why, per the input-safety boundary.
      add(RecorderBlocker(
        id: RecorderBlockerId.inputUnavailable,
        label: 'Replay controls',
        message: readiness.detail,
        source: RecorderBlockerSource.options,
        action: RecorderBlockerAction.openAdvancedOptions,
      ));
    }

    if (_options.videoMode == VideoMode.none && !frameCaptureSupported) {
      add(const RecorderBlocker(
          id: RecorderBlockerId.frameCaptureUnavailable,
          label: 'Frame data',
          message:
              'Frame data only needs frame capture, which is not available on this computer.',
          source: RecorderBlockerSource.options));
    }
    if (_options.capturesFrameData && _options.replayOwner == null) {
      add(const RecorderBlocker(
          id: RecorderBlockerId.replayOwner,
          label: 'Whose replays',
          message: 'pick My games or High-level reference above.',
          source: RecorderBlockerSource.options));
    }

    if (_options.videoMode != VideoMode.none &&
        _options.screenGuardEnabled &&
        !screenReferencesTaught) {
      add(const RecorderBlocker(
        id: RecorderBlockerId.screenReferences,
        label: 'Screen references',
        message: 'Teach both game screens before enabling screen checks.',
        source: RecorderBlockerSource.options,
        action: RecorderBlockerAction.teachScreens,
      ));
    }

    if (_options.outputDirectory.trim().isEmpty) {
      add(const RecorderBlocker(
        id: RecorderBlockerId.outputFolder,
        label: 'Output folder',
        message: 'Choose where Afterimage should save the recordings.',
        source: RecorderBlockerSource.options,
        action: RecorderBlockerAction.chooseOutputFolder,
      ));
    }
    if (_options.replayCount == ReplayCountOption.all &&
        replayCountFromReport() == null) {
      add(const RecorderBlocker(
        id: RecorderBlockerId.replayCountUnavailable,
        label: 'Batch size',
        message:
            'Afterimage does not know how many replays you have. Check again, '
            'or choose a fixed number instead of All.',
        source: RecorderBlockerSource.options,
        action: RecorderBlockerAction.refreshChecks,
      ));
    }
    if (_options.replayCount == ReplayCountOption.custom &&
        (_options.customReplayCount < 1 || _options.customReplayCount > 1000)) {
      add(const RecorderBlocker(
        id: RecorderBlockerId.replayCountInvalid,
        label: 'Batch size',
        message: 'Choose a replay count from 1 to 1000.',
        source: RecorderBlockerSource.options,
      ));
    }

    if (found.containsKey(RecorderBlockerId.gameInstall) ||
        found.containsKey(RecorderBlockerId.gameRunning)) {
      found.remove(RecorderBlockerId.recorderBackend);
    }

    final ordered = found.values.toList()..sort();
    return List.unmodifiable(ordered);
  }

  /// Blockers the batch form cannot resolve, which belong on the blocked view.
  List<RecorderBlocker> get environmentBlockers => List.unmodifiable(
        blockers.where(
          (blocker) => blocker.source == RecorderBlockerSource.environment,
        ),
      );

  /// Blockers the user resolves by editing the batch form, shown beside it.
  List<RecorderBlocker> get optionBlockers => List.unmodifiable(
        blockers.where(
          (blocker) => blocker.source == RecorderBlockerSource.options,
        ),
      );

  /// The environment blocker the blocked view should lead with.
  RecorderBlocker? get leadBlocker {
    final all = environmentBlockers;
    return all.isEmpty ? null : all.first;
  }

  /// Which of the interface's states should be on screen.
  RecorderPhase get phase {
    if (_isBusy) return RecorderPhase.running;
    if (_result != null) return RecorderPhase.done;
    if (_setupReport == null && isChecking) return RecorderPhase.checking;
    // Only an environment blocker replaces the batch form. An invalid replay
    // count or an unavailable input mode must keep the form on screen, because
    // the form is the only place those can be corrected.
    return environmentBlockers.isEmpty
        ? RecorderPhase.ready
        : RecorderPhase.blocked;
  }

  /// Clears a finished batch so the interface returns to [RecorderPhase.ready]
  /// with the user's settings intact.
  void clearResult() {
    if (_isBusy) return;
    _result = null;
    _error = null;
    _outputPaths.clear();
    _events.clear();
    _replayOutcomes.clear();
    _batchStartedAt = null;
    _batchEndedAt = null;
    _finderRun = null;
    _finderError = null;
    _finderBatchLabel = null;
    _finderStartedAt = null;
    _state = ReplayBatchState.idle;
    _progress = const ReplayBatchProgress(
      state: ReplayBatchState.idle,
      totalReplays: 0,
      currentReplay: 0,
      completedReplays: 0,
    );
    notifyListeners();
  }

  bool get canStart =>
      !_isBusy && !_liveActive && !isChecking && blockers.isEmpty;

  bool isInputModeAvailable(InputMode inputMode) {
    final readiness = readinessFor(inputMode);
    return readiness?.available ?? false;
  }

  void setSetupReport(SetupReport? report) {
    _setupReport = report;
    notifyListeners();
  }

  /// Updates options without allowing a running batch to be reconfigured.
  bool updateOptions(RecordingOptions options) {
    if (_isBusy) {
      return false;
    }
    final inputModeChanged = options.inputMode != _options.inputMode;
    _options = options;
    _savePreferences();
    _error = null;
    notifyListeners();
    if (inputModeChanged) {
      unawaited(refreshReadiness());
    }
    return true;
  }

  /// Selects an input mode and refreshes support for both visible choices.
  Future<void> setInputMode(InputMode inputMode) async {
    if (_isBusy) {
      return;
    }
    if (_options.inputMode != inputMode) {
      _options = _options.copyWith(inputMode: inputMode);
      _savePreferences();
      _error = null;
      notifyListeners();
    }
    await refreshReadiness();
  }

  /// Runs backend readiness checks. A second caller shares the current check,
  /// so rapid taps cannot publish stale readiness after a newer selection.
  Future<void> refreshReadiness() {
    if (_liveActive) return Future.value();
    final inFlight = _readinessFuture;
    if (inFlight != null) {
      return inFlight;
    }

    final generation = ++_readinessGeneration;
    _isChecking = true;
    _error = null;
    notifyListeners();
    final future = _refreshReadiness(generation);
    _readinessFuture = future;
    return future.whenComplete(() {
      if (identical(_readinessFuture, future)) {
        _readinessFuture = null;
      }
    });
  }

  Future<void> _refreshReadiness(int generation) async {
    NativeBackendReadiness? backendReadiness;
    try {
      backendReadiness = await backend.inspect();
    } catch (error) {
      backendReadiness = NativeBackendReadiness(
        available: false,
        detail: _friendlyError(
          error,
          fallback: 'The native recorder readiness check failed.',
        ),
      );
    }
    if (_isStale(generation)) {
      return;
    }

    final nextInputReadiness = <InputMode, NativeBackendReadiness>{};
    for (final inputMode in InputMode.values) {
      nextInputReadiness[inputMode] = await _readInputReadiness(
        inputMode,
        backendReadiness,
      );
      if (_isStale(generation)) {
        return;
      }
    }

    _backendReadiness = backendReadiness;
    _inputReadiness
      ..clear()
      ..addAll(nextInputReadiness);
    _isChecking = false;
    notifyListeners();
  }

  Future<NativeBackendReadiness> _readInputReadiness(
    InputMode inputMode,
    NativeBackendReadiness base,
  ) async {
    if (backend case final InputModeAwareNativeRecorderBackend aware) {
      try {
        return await aware.inspectForInput(inputMode);
      } catch (error) {
        return NativeBackendReadiness(
          available: false,
          detail: _friendlyInputError(inputMode, error),
        );
      }
    }

    if (!base.available) {
      return base;
    }

    // The older backend contract has no per-input inspection method. Opening
    // and immediately closing an input port is the safest compatibility probe.
    try {
      final input = await backend.openMenuInput(inputMode);
      if (input case final ClosableMenuInputPort closable) {
        await closable.close();
      }
      return base;
    } catch (error) {
      return NativeBackendReadiness(
        available: false,
        detail: _friendlyInputError(inputMode, error),
      );
    }
  }

  /// Opens the native folder picker, while leaving the text field available
  /// for users who prefer to paste a path manually.
  Future<void> browseOutputDirectory() async {
    if (_isBusy || _isPickingDirectory) {
      return;
    }
    _isPickingDirectory = true;
    _error = null;
    final pathBeforePicker = _options.outputDirectory;
    notifyListeners();
    try {
      final directory = await directoryPicker();
      if (directory != null &&
          directory.trim().isNotEmpty &&
          !_isBusy &&
          _options.outputDirectory == pathBeforePicker) {
        _options = _options.copyWith(outputDirectory: directory.trim());
        _savePreferences();
      }
    } catch (error) {
      _error = StateError(
        'Could not open a folder picker. You can paste an output path manually. ${_friendlyError(error)}',
      );
    } finally {
      _isPickingDirectory = false;
      notifyListeners();
    }
  }

  /// Starts one batch. The synchronous guard is set before the first await,
  /// so two rapid Start taps cannot open duplicate monitor or OBS sessions.
  Future<ReplayBatchResult?> startBatch() async {
    if (_isBusy || _liveActive) {
      _error = StateError('A recording batch is already running.');
      notifyListeners();
      return null;
    }
    final currentBlockers = blockers;
    if (currentBlockers.isNotEmpty) {
      _error = StateError(currentBlockers.first.message);
      notifyListeners();
      return null;
    }

    var replayCount = replayCountFromReport();
    if (replayCount == null || replayCount <= 0) {
      _error = StateError(
        'The selected replay count is not available. Refresh setup checks and try again.',
      );
      notifyListeners();
      return null;
    }

    _isBusy = true;
    _batchStartedAt = DateTime.now();
    _batchEndedAt = null;
    _replayOutcomes.clear();
    _batchDone = Completer<void>();
    _stopRequested = false;
    _state = ReplayBatchState.preparing;
    _progress = ReplayBatchProgress(
      state: ReplayBatchState.preparing,
      totalReplays: replayCount,
      currentReplay: 0,
      completedReplays: 0,
      detail: _options.videoMode == VideoMode.none
          ? 'Preparing to capture frame data.'
          : 'Opening the recorder connections safely.',
    );
    _events.clear();
    _outputPaths.clear();
    _result = null;
    batchOutputDirectory = null;
    _finderRun = null;
    _finderError = null;
    _finderBatchLabel = null;
    _finderStartedAt = null;
    _error = null;
    notifyListeners();

    ReplayMonitorPort? monitor;
    MenuInputPort? menuInput;
    ObsRecorderPort? obs;
    FrameCapturePort? frameCapture;
    var engineStarted = false;
    try {
      if (setupInspector != null) {
        await refreshAllReadiness();
        _throwIfCancelled();
        final recheck = blockers;
        if (recheck.isNotEmpty) throw StateError(recheck.first.message);
        replayCount = replayCountFromReport();
        if (replayCount == null || replayCount <= 0) {
          throw StateError(
              'No saved replays are available. Refresh setup and try again.');
        }
      }
      _options = _options.copyWith(
        outputDirectory:
            Directory(_options.outputDirectory.trim()).absolute.path,
      );
      _savePreferences();
      final outputReadiness =
          await outputPreflight.check(_options.outputDirectory);
      if (!outputReadiness.ready) {
        throw StateError(outputReadiness.detail);
      }
      _throwIfCancelled();
      final reservation =
          await batchDirectories.reserve(_options.outputDirectory);
      batchOutputDirectory = reservation.path;
      _throwIfCancelled();
      monitor = await backend.openReplayMonitor();
      _throwIfCancelled();
      menuInput = await backend.openMenuInput(_options.inputMode);
      _throwIfCancelled();
      obs = _options.videoMode == VideoMode.none
          ? const _ForbiddenObsRecorder()
          : await backend.openObsRecorder();
      _throwIfCancelled();
      final organizer = await backend.openOutputOrganizer();
      _throwIfCancelled();
      if (_options.capturesFrameData &&
          backend is FrameCaptureAwareNativeRecorderBackend &&
          (backend as FrameCaptureAwareNativeRecorderBackend)
              .supportsFrameCapture) {
        final captureBackend =
            backend as FrameCaptureAwareNativeRecorderBackend;
        try {
          frameCapture = await captureBackend.openFrameCapture();
        } catch (error) {
          // Capture is optional. The engine records this per replay and keeps
          // the video lifecycle independent of the failed capture setup.
          frameCapture = FailedFrameCapturePort(error);
        }
      }
      _throwIfCancelled();
      final engine = engineFactory(
        monitor: monitor,
        menuInput: menuInput,
        obs: obs,
        organizer: organizer,
        onEvent: _onEngineEvent,
      );
      final screenGuard =
          _options.videoMode == VideoMode.none || !_options.screenGuardEnabled
              ? const NoopScreenGuard()
              : obs is ObsThumbnailSource
                  ? ObsScreenGuard(
                      source: obs as ObsThumbnailSource,
                      references: _screenReferenceStore,
                    )
                  : const UnavailableScreenGuard(
                      'The active OBS connection cannot capture screen thumbnails.',
                    );
      if (engine case final ScreenGuardAwareRecordingEngine aware) {
        aware.configureScreenGuard(screenGuard);
      } else if (_options.videoMode != VideoMode.none &&
          _options.screenGuardEnabled) {
        throw StateError(
          'The configured recording engine cannot verify the game screen.',
        );
      }
      if (frameCapture != null && engine is FrameCaptureAwareRecordingEngine) {
        engine.configureFrameCapture(frameCapture);
      }
      _activeEngine = engine;
      notifyListeners();
      engineStarted = true;
      final result = await engine.startBatch(
        ReplayBatchRequest(
          replayCount: replayCount,
          options: _options.copyWith(
            outputDirectory: batchOutputDirectory,
          ),
        ),
      );
      _result = result;
      _state = switch (result.outcome) {
        ReplayBatchOutcome.completed => ReplayBatchState.completed,
        ReplayBatchOutcome.failed => ReplayBatchState.failed,
        ReplayBatchOutcome.stopped => ReplayBatchState.stopped,
      };
      if (result.error != null) {
        _error = result.error;
      }
      _collectResultOutputs(result);
      if (_outputPaths.isNotEmpty) {
        _recentOutputPaths
          ..removeWhere(_outputPaths.contains)
          ..insertAll(0, _outputPaths);
        if (_recentOutputPaths.length > 20) {
          _recentOutputPaths.removeRange(20, _recentOutputPaths.length);
        }
        _recentOutputDirectory = batchOutputDirectory;
        _savePreferences();
      }
      return result;
    } on _PreparationCancelled {
      _state = ReplayBatchState.stopped;
      _result = const ReplayBatchResult(
          outcome: ReplayBatchOutcome.stopped, replays: []);
      _progress = ReplayBatchProgress(
          state: ReplayBatchState.stopped,
          totalReplays: replayCount ?? 0,
          currentReplay: 0,
          completedReplays: 0,
          detail: _options.videoMode == VideoMode.none
              ? 'Stopped before capturing started.'
              : 'Stopped before recording started.');
      return _result;
    } catch (error) {
      _state = ReplayBatchState.failed;
      _error = error;
      _progress = ReplayBatchProgress(
        state: ReplayBatchState.failed,
        totalReplays: replayCount ?? 0,
        currentReplay: _progress.currentReplay,
        completedReplays: _progress.completedReplays,
        detail: _friendlyError(
          error,
          fallback: 'The batch could not be started safely.',
        ),
        outputPath: _progress.outputPath,
      );
      return null;
    } finally {
      if (!engineStarted) {
        await _closePort(monitor);
        await _closePort(menuInput);
        if (_options.videoMode != VideoMode.none) await _closePort(obs);
      }
      await _closePort(frameCapture);
      final finishedOptions = _options;
      _options = _options.copyWith(replayOwner: null);
      _activeEngine = null;
      _isBusy = false;
      _batchEndedAt = DateTime.now();
      _stopRequested = false;
      _batchDone?.complete();
      notifyListeners();
      final result = _result;
      if (result != null && result.outcome == ReplayBatchOutcome.completed) {
        unawaited(_startFinder(result, finishedOptions));
      }
    }
  }

  Future<void> refreshFinderStatus() async {
    final repository = notesRepository;
    final batchLabel = _finderBatchLabel;
    if (repository == null || batchLabel == null) return;
    _finderRun = await repository.readRun(batchLabel);
    notifyListeners();
  }

  Future<void> _startFinder(
      ReplayBatchResult result, RecordingOptions options) async {
    final finder = this.finder;
    final batchDirectory = batchOutputDirectory;
    if (finder == null ||
        !finder.available ||
        !_platformIsLinux() ||
        !options.capturesFrameData ||
        batchDirectory == null ||
        !_hasCaptureFile(result, batchDirectory)) {
      return;
    }
    _finderBatchLabel = _basename(batchDirectory);
    _finderStartedAt = DateTime.now();
    _finderError = null;
    notifyListeners();
    try {
      await finder.startBatch(batchDirectory,
          reference: options.replayOwner == ReplayOwner.reference,
          clips: options.videoMode != VideoMode.none);
      await refreshFinderStatus();
    } on Object catch (error) {
      // Finder startup is auxiliary. The completed recording remains the
      // primary result, while DoneView reports this separate failure.
      _finderError = 'Notes failed to start: $error';
      notifyListeners();
    }
  }

  bool _hasCaptureFile(ReplayBatchResult result, String batchDirectory) {
    if (result.replays.isEmpty) return false;
    for (final replay in result.replays) {
      final relative = replay.capture?.path;
      if (relative == null || relative.isEmpty) continue;
      final file = File(File(relative).isAbsolute
          ? relative
          : _joinPath(batchDirectory, relative));
      if (file.existsSync()) return true;
    }
    return false;
  }

  Future<void> requestStop() async {
    final engine = _activeEngine;
    if (!_isBusy) {
      return;
    }
    _stopRequested = true;
    _state = ReplayBatchState.stopped;
    _progress = ReplayBatchProgress(
      state: ReplayBatchState.stoppingRecording,
      totalReplays: _progress.totalReplays,
      currentReplay: _progress.currentReplay,
      completedReplays: _progress.completedReplays,
      detail: 'Stopping safely and preserving the current output.',
      outputPath: _progress.outputPath,
    );
    notifyListeners();
    try {
      await engine?.requestStop();
    } catch (error) {
      _error = StateError(
        'The stop request could not be sent. The recorder will still close its connections. ${_friendlyError(error)}',
      );
      notifyListeners();
    }
  }

  void _throwIfCancelled() {
    if (_stopRequested || _disposed) throw const _PreparationCancelled();
  }

  int? replayCountFromReport() {
    final available = _availableReplayCount();
    switch (_options.replayCount) {
      case ReplayCountOption.one:
        return _boundedReplayCount(1, available);
      case ReplayCountOption.custom:
        return _boundedReplayCount(_options.customReplayCount, available);
      case ReplayCountOption.five:
        return _boundedReplayCount(5, available);
      case ReplayCountOption.ten:
        return _boundedReplayCount(10, available);
      case ReplayCountOption.twenty:
        return _boundedReplayCount(20, available);
      case ReplayCountOption.all:
        return available;
    }
  }

  int? _availableReplayCount() {
    final report = _setupReport;
    final count = report?.replayCount;
    if (count != null) {
      return count;
    }
    final detail = report?.checkFor(SetupCheckId.replayLibrary)?.detail;
    if (detail == null) {
      return null;
    }
    final match = RegExp(r'(\d+)\s+REP###\.sav').firstMatch(detail);
    return int.tryParse(match?.group(1) ?? '');
  }

  int _boundedReplayCount(int requested, int? available) {
    if (available == null || available <= 0) {
      return requested;
    }
    return available < requested ? available : requested;
  }

  void _onEngineEvent(ReplayBatchEvent event) {
    _progress = event.progress;
    final index = event.replayIndex;
    if (index != null) {
      final outcome = outcomeFromEvent(event);
      if (outcome != null) {
        _replayOutcomes[index] = outcome;
      }
    }
    _state = event.progress.state;
    if (_events.length >= 200) {
      _events.removeAt(0);
    }
    _events.add(event);
    final output = event.output;
    if (output != null) {
      _addOutputPath(output.path);
    }
    if (event.error != null && event.type != ReplayBatchEventType.diagnostic) {
      _error = event.error;
    }
    notifyListeners();
  }

  void _collectResultOutputs(ReplayBatchResult result) {
    for (final replay in result.replays) {
      final output = replay.output;
      if (output != null) {
        _addOutputPath(output.path);
      } else if (replay.sourceOutput != null) {
        _addOutputPath(replay.sourceOutput!.path);
      }
    }
    if (result.combinedOutput case final output?) {
      _addOutputPath(output.path);
    } else if (result.combinedSourceOutput != null) {
      _addOutputPath(result.combinedSourceOutput!.path);
    }
  }

  void _addOutputPath(String path) {
    if (path.isNotEmpty && !_outputPaths.contains(path)) {
      _outputPaths.add(path);
    }
  }

  Future<void> _closePort(Object? port) async {
    try {
      switch (port) {
        case ReplayMonitorPort value:
          await value.close();
        case ObsRecorderPort value:
          await value.close();
        case ClosableMenuInputPort value:
          await value.close();
        case FrameCapturePort value:
          await value.close();
      }
    } catch (_) {
      // A failed pre-start cleanup must not hide the original error.
    }
  }

  bool _isStale(int generation) =>
      _disposed || generation != _readinessGeneration;

  String _friendlyInputError(InputMode inputMode, Object error) {
    final inputName =
        inputMode == InputMode.keyboard ? 'keyboard input' : 'controller input';
    return 'The backend cannot provide $inputName on this machine. ${_friendlyError(error)}';
  }

  String _friendlyError(
    Object error, {
    String fallback = 'Please refresh setup checks and try again.',
  }) {
    final text = error.toString().trim();
    if (text.isEmpty || text == 'null') {
      return fallback;
    }
    return text;
  }
}

String _basename(String path) {
  final normalized = path.replaceAll('\\', '/');
  return normalized.substring(normalized.lastIndexOf('/') + 1);
}

String _joinPath(String base, String child) {
  if (child.isEmpty) return base;
  if (child.startsWith('/') || child.startsWith('\\')) return child;
  if (base.endsWith('/') || base.endsWith('\\')) return '$base$child';
  return '$base${Platform.pathSeparator}$child';
}

RecordingEngine _createReplayBatchEngine({
  required ReplayMonitorPort monitor,
  required MenuInputPort menuInput,
  required ObsRecorderPort obs,
  required OutputOrganizerPort organizer,
  required ReplayBatchEventSink onEvent,
}) {
  return ReplayBatchEngine(
    monitor: monitor,
    menuInput: menuInput,
    obs: obs,
    organizer: organizer,
    onEvent: onEvent,
    summaryWriter: FileSummaryWriter(),
  );
}

/// Keeps the preview honest when the app has not selected a platform adapter.
class UnavailableNativeRecorderBackend implements NativeRecorderBackend {
  const UnavailableNativeRecorderBackend();

  static const _message =
      'The native recorder backend is not connected in this build yet.';

  @override
  Future<NativeBackendReadiness> inspect() async {
    return const NativeBackendReadiness(available: false, detail: _message);
  }

  @override
  Future<ReplayMonitorPort> openReplayMonitor() =>
      Future.error(const RecorderUnavailableException(_message));

  @override
  Future<MenuInputPort> openMenuInput(InputMode mode) =>
      Future.error(const RecorderUnavailableException(_message));

  @override
  Future<ObsRecorderPort> openObsRecorder() =>
      Future.error(const RecorderUnavailableException(_message));

  @override
  Future<OutputOrganizerPort> openOutputOrganizer() =>
      Future.error(const RecorderUnavailableException(_message));
}

class _PreparationCancelled implements Exception {
  const _PreparationCancelled();
}

class _ForbiddenObsRecorder implements ObsRecorderPort {
  const _ForbiddenObsRecorder();
  Never _forbidden() =>
      throw StateError('OBS must not be used for frame data only.');
  @override
  Future<void> connect() => _forbidden();
  @override
  Future<void> assertIdle() => _forbidden();
  @override
  Future<void> startRecording() => _forbidden();
  @override
  Future<RecordedOutput> stopRecording() => _forbidden();
  @override
  Future<void> close() => _forbidden();
}
