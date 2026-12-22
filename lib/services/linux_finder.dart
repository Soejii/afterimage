import 'dart:io';

import '../domain/finder_contracts.dart';
import 'coach_repository.dart';
import 'notes_repository.dart';

const String defaultFinderDirectory = '/home/suji/CODE/ggst-input-tracker';

typedef LinuxFinderProcessStarter = Future<void> Function(
  String executable,
  List<String> arguments, {
  required ProcessStartMode mode,
  required Map<String, String> environment,
});

/// Linux process adapter for the optional notes finder.
class LinuxFinder implements FinderPort, CoachPort {
  LinuxFinder({
    String? finderDirectory,
    bool? isLinux,
    NotesRepository? notes,
    LinuxFinderProcessStarter? processStarter,
  })  : finderDirectory = finderDirectory ?? _defaultFinderDirectory(),
        _isLinux = isLinux ?? Platform.isLinux,
        notes = notes ??
            NotesRepository(
              finderDirectory: finderDirectory ?? _defaultFinderDirectory(),
            ),
        _processStarter = processStarter ?? _startProcess;

  final String finderDirectory;
  final bool _isLinux;
  final NotesRepository notes;
  final LinuxFinderProcessStarter _processStarter;

  String get scriptPath =>
      _join(_join(finderDirectory, 'scripts'), 'lab_sequences.py');

  @override
  bool get available => _isLinux && File(scriptPath).existsSync();

  @override
  Future<void> startBatch(String batchFolder,
      {bool reference = false, bool clips = true}) async {
    if (!available) {
      throw StateError('The notes finder is not available on this computer.');
    }
    final batchLabel = _basename(batchFolder);
    final runDirectory = Directory(notes.runDirectory(batchLabel));
    await runDirectory.create(recursive: true);
    final logPath = notes.runLogPath(batchLabel);
    final command = _python(scriptPath, [
      if (reference) '--reference',
      if (!clips) '--no-clips',
      batchFolder,
    ]);
    final log = _shellQuote(logPath);
    await _run([
      '$command > $log 2>&1',
      if (!reference && coachAvailable) _coachCommand(),
    ]);
  }

  late final CoachRepository coach =
      CoachRepository(finderDirectory: finderDirectory);

  String get coachScriptPath =>
      _join(_join(finderDirectory, 'scripts'), 'coach_refresh.py');

  String get coachFeedbackPath =>
      _join(_join(finderDirectory, 'scripts'), 'coach.py');

  @override
  bool get coachAvailable => _isLinux && File(coachScriptPath).existsSync();

  @override
  Future<void> refreshCoach() async {
    if (!coachAvailable) {
      throw StateError('The coach is not available on this computer.');
    }
    await _run([_coachCommand()]);
  }

  @override
  Future<void> recordVerdict(int cardId, String verdict) async {
    if (!coachAvailable) {
      throw StateError('The coach is not available on this computer.');
    }
    final feedback =
        _python(coachFeedbackPath, ['feedback', '$cardId', verdict]);
    await _run([
      '$feedback >> ${_shellQuote('${coach.directory}/feedback.log')} 2>&1',
      _coachCommand(),
    ]);
  }

  @override
  Future<void> openSource(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'www.dustloop.com') {
      throw ArgumentError('Not a Dustloop page: $url');
    }
    await _processStarter(
      '/usr/bin/xdg-open',
      [uri.toString()],
      mode: ProcessStartMode.detached,
      environment: Platform.environment,
    );
  }

  String _coachCommand() =>
      '/usr/bin/mkdir -p ${_shellQuote(coach.directory)} && '
      '${_python(coachScriptPath, const [])} '
      '>> ${_shellQuote(coach.logPath)} 2>&1';

  String _python(String script, List<String> arguments) => [
        '/usr/bin/nice',
        '-n',
        '19',
        '/usr/bin/python3',
        script,
        ...arguments,
      ].map(_shellQuote).join(' ');

  Future<void> _run(List<String> commands) async {
    final environment = <String, String>{...Platform.environment};
    final home = environment['HOME'];
    if (home != null && home.isNotEmpty) {
      final localBin = _join(home, '.local/bin');
      final path = environment['PATH'];
      environment['PATH'] =
          path == null || path.isEmpty ? localBin : '$localBin:$path';
    }
    await _processStarter(
      '/bin/sh',
      <String>['-c', commands.join('; ')],
      mode: ProcessStartMode.detached,
      environment: environment,
    );
  }
}

Future<void> _startProcess(
  String executable,
  List<String> arguments, {
  required ProcessStartMode mode,
  required Map<String, String> environment,
}) async {
  await Process.start(
    executable,
    arguments,
    mode: mode,
    environment: environment,
  );
}

String _defaultFinderDirectory() {
  final home = Platform.environment['HOME'];
  if (home == null || home.isEmpty) return defaultFinderDirectory;
  return _join(home, 'CODE/ggst-input-tracker');
}

String _shellQuote(String value) => "'${value.replaceAll("'", "'\"'\"'")}'";

String _basename(String path) {
  final normalized = path.replaceAll('\\', '/');
  return normalized.substring(normalized.lastIndexOf('/') + 1);
}

String _join(String base, String child) {
  if (base.endsWith('/') || base.endsWith('\\')) return '$base$child';
  return '$base${Platform.pathSeparator}$child';
}
