import 'notes_models.dart';

enum CoachVerdict { worth, knew, wrong }

class CoachBook {
  const CoachBook({
    required this.cards,
    required this.punishes,
    required this.createdAt,
  });

  factory CoachBook.fromJson(Map<String, Object?> json) => CoachBook(
        cards: [
          for (final entry in _maps(json['cards'])) CoachCard.fromJson(entry)
        ],
        punishes: [
          for (final entry in _maps(json['punishes'])) CoachSet.fromJson(entry)
        ],
        createdAt: DateTime.tryParse(_text(json['created_at'])),
      );

  final List<CoachCard> cards;
  final List<CoachSet> punishes;
  final DateTime? createdAt;
}

class CoachCard {
  const CoachCard({
    required this.id,
    required this.key,
    required this.kind,
    required this.opponent,
    required this.opponentFull,
    required this.move,
    required this.answer,
    required this.answerFrame,
    required this.covered,
    required this.spots,
    required this.damage,
    required this.minus,
    required this.verdicts,
    required this.observation,
    required this.question,
    required this.alternative,
    required this.drill,
    required this.writer,
    required this.habit,
    required this.sets,
    required this.clips,
    required this.sources,
    required this.moveImage,
    required this.answerImage,
    required this.lastDay,
    required this.verdict,
  });

  factory CoachCard.fromJson(Map<String, Object?> json) {
    final habit = json['habit'];
    final verdicts = json['verdicts'];
    return CoachCard(
      id: _int(json['id']) ?? 0,
      key: _text(json['key']),
      kind: _text(json['kind']),
      opponent: _text(json['opponent']),
      opponentFull: _text(json['opponent_full']),
      move: _text(json['move']),
      answer: _text(json['answer']),
      answerFrame: _int(json['answer_frame']),
      covered: _int(json['covered']) ?? 0,
      spots: _int(json['spots']) ?? 0,
      damage: _int(json['damage']) ?? 0,
      minus: json['minus']?.toString(),
      verdicts: {
        if (verdicts is Map)
          for (final entry in verdicts.entries)
            entry.key.toString(): _int(entry.value) ?? 0,
      },
      observation: _text(json['observation']),
      question: _text(json['question']),
      alternative: _text(json['alternative']),
      drill: _text(json['drill']),
      writer: _text(json['writer']),
      habit: habit is Map
          ? CoachHabit.fromJson(habit.cast<String, Object?>())
          : null,
      sets: [for (final entry in _maps(json['sets'])) CoachSet.fromJson(entry)],
      clips: [
        for (final entry in _maps(json['clips'])) CoachClip.fromJson(entry)
      ],
      sources: [
        for (final entry in _maps(json['sources'])) CoachSource.fromJson(entry)
      ],
      moveImage: json['move_image']?.toString(),
      answerImage: json['answer_image']?.toString(),
      lastDay: DateTime.tryParse(_text(json['last_day'])),
      verdict: CoachVerdict.values.asNameMap()[_text(json['verdict'])],
    );
  }

  final int id;
  final String key;
  final String kind;
  final String opponent;
  final String opponentFull;
  final String move;
  final String answer;
  final int? answerFrame;
  final int covered;
  final int spots;
  final int damage;
  final String? minus;
  final Map<String, int> verdicts;
  final String observation;
  final String question;
  final String alternative;
  final String drill;
  final String writer;
  final CoachHabit? habit;
  final List<CoachSet> sets;
  final List<CoachClip> clips;
  final List<CoachSource> sources;
  final String? moveImage;
  final String? answerImage;
  final DateTime? lastDay;
  final CoachVerdict? verdict;

  String get spotKey => '$kind|$opponent|$move';

  int count(String verdict) => verdicts[verdict] ?? 0;

  String get headline {
    if (kind == 'reaction') return 'You lose to $opponent $move on reaction';
    if (kind == 'read') return 'You wait and $opponent $move takes your turn';
    final late = count('late');
    final slow = count('too_slow');
    final passed = count('passed');
    if (passed >= late && passed >= slow) {
      return 'You let $opponent $move go unpunished';
    }
    return late > slow
        ? 'You punish $opponent $move too late'
        : 'Your punish on $opponent $move is too slow';
  }
}

class CoachHabit {
  const CoachHabit(
      {required this.choice, required this.count, required this.image});

  factory CoachHabit.fromJson(Map<String, Object?> json) => CoachHabit(
        choice: _text(json['choice']),
        count: _int(json['count']) ?? 0,
        image: json['image']?.toString(),
      );

  final String choice;
  final int count;
  final String? image;
}

class CoachSet {
  const CoachSet(
      {required this.batch,
      required this.day,
      required this.good,
      required this.chances});

  factory CoachSet.fromJson(Map<String, Object?> json) => CoachSet(
        batch: _text(json['batch']),
        day: DateTime.tryParse(_text(json['day'])),
        good: _int(json['good'] ?? json['punished']) ?? 0,
        chances: _int(json['chances']) ?? 0,
      );

  final String batch;
  final DateTime? day;
  final int good;
  final int chances;
}

class CoachClip {
  const CoachClip({
    required this.replay,
    required this.round,
    required this.batch,
    required this.day,
    required this.choice,
    required this.damage,
    required this.file,
    required this.poster,
  });

  factory CoachClip.fromJson(Map<String, Object?> json) => CoachClip(
        replay: _text(json['replay']),
        round: _int(json['round']),
        batch: _text(json['batch']),
        day: DateTime.tryParse(_text(json['day'])),
        choice: json['choice']?.toString() ?? 'wait',
        damage: _int(json['damage']) ?? 0,
        file: json['file']?.toString(),
        poster: json['poster']?.toString(),
      );

  final String replay;
  final int? round;
  final String batch;
  final DateTime? day;
  final String choice;
  final int damage;
  final String? file;
  final String? poster;

  NoteClip toNoteClip() => NoteClip.fromJson({
        'file': file,
        'poster': poster,
        'answer': choice,
      });
}

class CoachSource {
  const CoachSource(
      {required this.title, required this.url, required this.license});

  factory CoachSource.fromJson(Map<String, Object?> json) => CoachSource(
        title: _text(json['title']),
        url: _text(json['url']),
        license: _text(json['license']),
      );

  final String title;
  final String url;
  final String license;
}

enum CoachRunState { running, done, failed }

class CoachRun {
  const CoachRun({required this.state, required this.message, this.startedAt});

  final CoachRunState state;
  final String message;
  final String? startedAt;
}

String _text(Object? value) => value?.toString() ?? '';

int? _int(Object? value) =>
    value is num ? value.round() : int.tryParse(value?.toString() ?? '');

Iterable<Map<String, Object?>> _maps(Object? value) sync* {
  if (value is! List) return;
  for (final entry in value) {
    if (entry is Map) yield entry.cast<String, Object?>();
  }
}
