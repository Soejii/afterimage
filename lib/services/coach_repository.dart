import 'dart:io';

import '../domain/coach_models.dart';
import '../domain/notes_models.dart';

class CoachRepository {
  CoachRepository({
    required this.finderDirectory,
    bool Function(int pid)? pidAlive,
  }) : _pidAlive = pidAlive ?? _refreshing;

  static bool _refreshing(int pid) {
    try {
      return Platform.isLinux &&
          File('/proc/$pid/cmdline')
              .readAsStringSync()
              .contains('coach_refresh.py');
    } on FileSystemException {
      return false;
    }
  }

  final Map<String, CoachVerdict> pendingVerdicts = {};
  final Map<String, DateTime> _verdictSentAt = {};

  void verdictSent(String key) => _verdictSentAt[key] = DateTime.now();

  void forgetVerdict(String key) {
    pendingVerdicts.remove(key);
    _verdictSentAt.remove(key);
  }

  bool settleVerdicts(CoachRun? run, CoachBook? book) {
    final started = DateTime.tryParse(run?.startedAt ?? '');
    if (run?.state != CoachRunState.done || started == null) return true;
    var saved = true;
    for (final MapEntry(:key, value: sent) in _verdictSentAt.entries.toList()) {
      if (sent.difference(started) >= const Duration(seconds: 1)) continue;
      final differs = book?.cards.any((card) =>
              card.key == key && card.verdict != pendingVerdicts[key]) ??
          false;
      if (differs) {
        saved = false;
      } else {
        forgetVerdict(key);
      }
    }
    return saved;
  }

  final String finderDirectory;
  final bool Function(int pid) _pidAlive;

  String get directory => '$finderDirectory/out/coach';

  String get clipDirectory => '$directory/clips';

  String get logPath => '$directory/refresh.log';

  File get _bookFile => File('$directory/coach.json');

  Future<DateTime?> bookChangedAt() async {
    final stat = await _bookFile.stat();
    return stat.type == FileSystemEntityType.notFound ? null : stat.modified;
  }

  Future<CoachBook?> read() async {
    if (!await _bookFile.exists()) return null;
    return CoachBook.fromJson(decodeObject(await _bookFile.readAsString()));
  }

  Future<CoachRun?> readRun() async {
    final file = File('$directory/refresh.json');
    if (!await file.exists()) return null;
    try {
      final json = decodeObject(await file.readAsString());
      final message = json['message']?.toString() ?? '';
      final pid = json['pid'];
      final startedAt = json['started_at']?.toString();
      return switch (json['status']) {
        'running' when pid is int && _pidAlive(pid) => CoachRun(
            state: CoachRunState.running,
            message: message,
            startedAt: startedAt),
        'done' => CoachRun(
            state: CoachRunState.done, message: message, startedAt: startedAt),
        'running' => CoachRun(
            state: CoachRunState.failed,
            message: 'The last update stopped before it finished.',
            startedAt: startedAt),
        _ => CoachRun(
            state: CoachRunState.failed,
            message: message,
            startedAt: startedAt),
      };
    } on Object catch (error) {
      return CoachRun(
          state: CoachRunState.failed,
          message: 'The update status could not be read: $error');
    }
  }
}
