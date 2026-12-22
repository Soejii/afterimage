import 'dart:convert';
import 'dart:io';

import 'package:afterimage/app/afterimage_app.dart';
import 'package:afterimage/domain/coach_models.dart';
import 'package:afterimage/domain/finder_contracts.dart';
import 'package:afterimage/presentation/coach_page.dart';
import 'package:afterimage/services/coach_repository.dart';
import 'package:afterimage/services/linux_finder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _card(int id, String opponent, String move,
        {String answer = '2P',
        Map<String, int> verdicts = const {'passed': 4, 'late': 1},
        String kind = 'punish_block',
        String? verdict,
        String? file}) =>
    {
      'id': id,
      'key': '$kind|$opponent|$move|$answer',
      'kind': kind,
      'opponent': opponent,
      'opponent_full': opponent,
      'move': move,
      'answer': answer,
      'answer_frame': 5,
      'covered': 4,
      'spots': 5,
      'damage': 120,
      'minus': '-9',
      'verdicts': verdicts,
      'habit': {'choice': 'wait', 'count': 4, 'image': null},
      'observation': 'You let it go.',
      'question': 'What are you waiting for?',
      'alternative': 'Press 2P.',
      'drill': 'Block and press 2P.',
      'writer': 'llm',
      'sets': [
        {'batch': 'batch_a', 'day': '2026-12-02', 'good': 0, 'chances': 5}
      ],
      'clips': [
        {
          'replay': '3',
          'round': 1,
          'batch': 'batch_a',
          'day': '2026-12-02',
          'choice': 'wait',
          'damage': 30,
          'file': file,
          'poster': null,
        }
      ],
      'sources': [
        {
          'title': 'GGST/Sol / 2S',
          'url': 'https://www.dustloop.com/w/GGST/Sol',
          'license': 'CC'
        }
      ],
      'last_day': '2026-12-02',
      'verdict': verdict,
    };

class _Repository extends CoachRepository {
  _Repository(this.cards, {this.run}) : super(finderDirectory: '/unused');

  List<Map<String, Object?>>? cards;
  CoachRun? run;
  int version = 1;

  @override
  Future<DateTime?> bookChangedAt() async =>
      cards == null ? null : DateTime(2026, 1, version);

  @override
  Future<CoachBook?> read() async => cards == null
      ? null
      : CoachBook.fromJson({
          'cards': cards,
          'punishes': [
            {
              'batch': 'batch_a',
              'day': '2026-12-02',
              'punished': 1,
              'chances': 5
            }
          ],
        });

  @override
  Future<CoachRun?> readRun() async => run;
}

class _Port implements CoachPort {
  int refreshes = 0;
  final verdicts = <(int, String)>[];

  @override
  bool get coachAvailable => true;
  @override
  Future<void> refreshCoach() async => refreshes++;
  @override
  Future<void> recordVerdict(int cardId, String verdict) async =>
      verdicts.add((cardId, verdict));
  @override
  Future<void> openSource(String url) async {}
}

class _BrokenPort extends _Port {
  @override
  Future<void> recordVerdict(int cardId, String verdict) async =>
      throw StateError('no shell');
  @override
  Future<void> refreshCoach() async => throw StateError('no python');
}

Future<void> _pump(WidgetTester tester, _Repository repository, _Port port,
    {Size size = const Size(936, 1006)}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: CoachPage(repository: repository, port: port))));
  await tester.pump();
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  for (final width in [560.0, 936.0, 1500.0]) {
    testWidgets('a card opens and returns without overflow at $width',
        (tester) async {
      final repository = _Repository([
        _card(1, 'Sol', '2S'),
        _card(2, 'Johnny', 'Mist Finer (Downward)', file: 'a.mp4'),
      ]);
      await _pump(tester, repository, _Port(), size: Size(width, 1006));
      expect(tester.takeException(), isNull);
      expect(find.text('You let Sol 2S go unpunished'), findsOneWidget);
      await _tap(
          tester, 'coach-card-punish_block|Johnny|Mist Finer (Downward)|2P');
      expect(find.text('Block and press 2P.'), findsOneWidget);
      expect(find.byKey(const ValueKey('coach-clip-a.mp4')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _tap(tester, 'coach-back');
      expect(find.byKey(const ValueKey('coach-lead')), findsOneWidget);
    });
  }

  testWidgets('a rejected card moves aside and the next one leads',
      (tester) async {
    final port = _Port();
    await _pump(tester,
        _Repository([_card(1, 'Sol', '2S'), _card(2, 'May', '2K')]), port);
    await _tap(tester, 'coach-open-lead');
    await _tap(tester, 'coach-verdict-wrong');
    await tester.pump(const Duration(milliseconds: 400));
    expect(port.verdicts, [(1, 'wrong')]);
    await _tap(tester, 'coach-back');
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('coach-lead')),
            matching: find.text('You let May 2K go unpunished')),
        findsOneWidget);
    expect(find.text('SET ASIDE BY YOU'), findsOneWidget);
  });

  testWidgets('only the last of two quick verdicts is sent', (tester) async {
    final port = _Port();
    await _pump(tester, _Repository([_card(1, 'Sol', '2S')]), port);
    await _tap(tester, 'coach-open-lead');
    await _tap(tester, 'coach-verdict-wrong');
    await _tap(tester, 'coach-verdict-knew');
    await tester.pumpWidget(const SizedBox());
    expect(port.verdicts, [(1, 'knew')]);
  });

  testWidgets('two answers to one move open their own card', (tester) async {
    final port = _Port();
    await _pump(
        tester,
        _Repository(
            [_card(1, 'Sol', '2S'), _card(2, 'Sol', '2S', answer: '5K')]),
        port);
    await _tap(tester, 'coach-open-lead');
    await _tap(tester, 'coach-verdict-worth');
    await tester.pump(const Duration(seconds: 1));
    expect(port.verdicts, [(1, 'worth')]);
  });

  testWidgets('a verdict that cannot be sent is taken back', (tester) async {
    final repository = _Repository([_card(1, 'Sol', '2S')]);
    await _pump(tester, repository, _BrokenPort());
    await _tap(tester, 'coach-open-lead');
    await _tap(tester, 'coach-verdict-wrong');
    expect(repository.pendingVerdicts, hasLength(1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(repository.pendingVerdicts, isEmpty);
  });

  for (final saved in [true, false]) {
    testWidgets('a finished update settles a verdict: saved $saved',
        (tester) async {
      final repository = _Repository([_card(1, 'Sol', '2S')]);
      await _pump(tester, repository, _Port());
      await _tap(tester, 'coach-open-lead');
      await _tap(tester, 'coach-verdict-wrong');
      await tester.pump(const Duration(seconds: 1));
      repository
        ..cards = [_card(1, 'Sol', '2S', verdict: saved ? 'wrong' : null)]
        ..version = 2
        ..run = CoachRun(
            state: CoachRunState.done,
            message: '',
            startedAt: DateTime.now()
                .add(const Duration(seconds: 5))
                .toIso8601String());
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      await _tap(tester, 'coach-back');
      expect(repository.pendingVerdicts, hasLength(saved ? 0 : 1));
      expect(find.textContaining('Your answer was not saved'),
          saved ? findsNothing : findsOneWidget);
      repository
        ..cards = [_card(1, 'Sol', '2S', verdict: 'wrong')]
        ..version = 3;
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(repository.pendingVerdicts, isEmpty);
      expect(find.textContaining('Your answer was not saved'), findsNothing);
    });
  }

  testWidgets('a set with many chances keeps a short bar', (tester) async {
    final card = _card(1, 'Sol', '2S')
      ..['sets'] = [
        {'batch': 'b', 'day': '2026-12-01', 'good': 0, 'chances': 2},
        {'batch': 'a', 'day': '2026-12-02', 'good': 3, 'chances': 200}
      ];
    await _pump(tester, _Repository([card]), _Port());
    await _tap(tester, 'coach-open-lead');
    final column = find
        .ancestor(of: find.text('3 of 200'), matching: find.byType(Column))
        .first;
    expect(tester.getSize(column).height, lessThan(200));
  });

  testWidgets('a card stays open when an update drops it', (tester) async {
    final repository = _Repository([_card(1, 'Sol', '2S')]);
    await _pump(tester, repository, _Port());
    await _tap(tester, 'coach-open-lead');
    repository
      ..cards = [_card(2, 'May', '2K')]
      ..version = 2;
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('Block and press 2P.'), findsOneWidget);
    await _tap(tester, 'coach-back');
    expect(find.text('You let May 2K go unpunished'), findsOneWidget);
  });

  testWidgets('a start that throws ends the spinner', (tester) async {
    await _pump(tester, _Repository([_card(1, 'Sol', '2S')]), _BrokenPort());
    await _tap(tester, 'coach-refresh');
    expect(find.byKey(const ValueKey('coach-updating')), findsNothing);
    expect(find.textContaining('no python'), findsOneWidget);
  });

  for (final available in [true, false]) {
    testWidgets('the Coach tab exists only with a coach: $available',
        (tester) async {
      final root = Directory.systemTemp.createTempSync('coach-tab-');
      addTearDown(() => root.deleteSync(recursive: true));
      File('${root.path}/scripts/lab_sequences.py').createSync(recursive: true);
      if (available) {
        File('${root.path}/scripts/coach_refresh.py').createSync();
      }
      final finder = LinuxFinder(finderDirectory: root.path, isLinux: true);
      await tester.binding.setSurfaceSize(const Size(936, 1006));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
          AfterimageApp(finder: finder, notesRepository: finder.notes));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('open-notes')), findsOneWidget);
      expect(find.byKey(const ValueKey('open-coach')),
          available ? findsOneWidget : findsNothing);
      if (available) {
        await _tap(tester, 'open-coach');
        expect(find.byKey(const ValueKey('coach-page')), findsOneWidget);
        await _tap(tester, 'close-notes');
        expect(find.byKey(const ValueKey('coach-page')), findsNothing);
      }
      await tester.pumpWidget(const SizedBox());
    }, skip: !Platform.isLinux);
  }

  testWidgets('the matchup filter shows only that opponent', (tester) async {
    await _pump(tester,
        _Repository([_card(1, 'Sol', '2S'), _card(2, 'May', '2K')]), _Port());
    await _tap(tester, 'coach-filter-May');
    expect(find.text('You let May 2K go unpunished'), findsOneWidget);
    expect(find.text('You let Sol 2S go unpunished'), findsNothing);
  });

  testWidgets('first run starts the coach and new cards appear by themselves',
      (tester) async {
    final repository = _Repository(null);
    final port = _Port();
    await _pump(tester, repository, port);
    await _tap(tester, 'coach-first-run');
    expect(port.refreshes, 1);
    expect(find.byKey(const ValueKey('coach-updating')), findsOneWidget);
    repository
      ..run = const CoachRun(
          state: CoachRunState.running, message: 'Writing card 1 of 2')
      ..cards = [_card(1, 'Sol', '2S')];
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('Writing card 1 of 2'), findsOneWidget);
    expect(find.byKey(const ValueKey('coach-lead')), findsOneWidget);
  });

  testWidgets('a failed update keeps the cards and says why', (tester) async {
    await _pump(
        tester,
        _Repository([_card(1, 'Sol', '2S')],
            run: const CoachRun(
                state: CoachRunState.failed, message: 'disk full')),
        _Port());
    expect(find.textContaining('disk full'), findsOneWidget);
    expect(find.byKey(const ValueKey('coach-lead')), findsOneWidget);
  });

  test('the headline names the main mistake', () {
    String headline(String kind, Map<String, int> verdicts) =>
        CoachCard.fromJson(
                _card(1, 'Sol', '2S', kind: kind, verdicts: verdicts))
            .headline;
    expect(headline('punish_block', {'late': 3, 'passed': 1}),
        'You punish Sol 2S too late');
    expect(headline('punish_block', {'too_slow': 3, 'passed': 1}),
        'Your punish on Sol 2S is too slow');
    expect(headline('punish_block', {'too_slow': 2, 'passed': 2}),
        'You let Sol 2S go unpunished');
    expect(headline('reaction', {'lost': 3}), 'You lose to Sol 2S on reaction');
  });

  test('an update whose process died is reported as failed', () async {
    final root = await Directory.systemTemp.createTemp('coach-run-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/out/coach/refresh.json');
    await file.create(recursive: true);
    await file.writeAsString(jsonEncode(
        {'status': 'running', 'pid': 7, 'message': 'Writing your cards'}));
    CoachRepository repository(bool alive) =>
        CoachRepository(finderDirectory: root.path, pidAlive: (_) => alive);
    expect((await repository(true).readRun())?.state, CoachRunState.running);
    expect((await repository(false).readRun())?.state, CoachRunState.failed);
  });

  test('the coach runs after your own sets and never after reference sets',
      () async {
    final root = await Directory.systemTemp.createTemp('coach-finder-');
    addTearDown(() => root.delete(recursive: true));
    for (final name in ['lab_sequences', 'coach_refresh', 'coach']) {
      await File('${root.path}/scripts/$name.py').create(recursive: true);
    }
    final started = <List<String>>[];
    final finder = LinuxFinder(
      finderDirectory: root.path,
      isLinux: true,
      processStarter: (executable, arguments,
          {required mode, required environment}) async {
        started.add([executable, ...arguments]);
      },
    );
    await finder.startBatch('${root.path}/batch');
    await finder.startBatch('${root.path}/batch', reference: true);
    await finder.recordVerdict(12, 'knew');
    final own = started[0].last;
    expect(own.indexOf('lab_sequences.py'),
        lessThan(own.indexOf('coach_refresh.py')));
    expect(started[1].last, isNot(contains('coach_refresh.py')));
    expect(started[2].last, contains("'feedback' '12' 'knew'"));
    expect(started[2].last, contains('coach_refresh.py'));
    await expectLater(
        finder.openSource('file:///etc/passwd'), throwsArgumentError);
    await expectLater(
        finder.openSource('https://dustloop.example/w'), throwsArgumentError);
    await finder.openSource('https://www.dustloop.com/w/GGST/Sol');
    expect(started.last,
        ['/usr/bin/xdg-open', 'https://www.dustloop.com/w/GGST/Sol']);
  });
}
