import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../app/theme.dart';
import '../domain/coach_models.dart';
import '../domain/finder_contracts.dart';
import '../services/coach_repository.dart';
import 'ui/ui.dart';
import 'widgets/notes_clip_player.dart';
import 'widgets/sequence_overview.dart';
import 'widgets/status_surface.dart';

const _outcomes = <(String, String, Color)>[
  ('punished', 'punished', Ui.good),
  ('won', 'won', Ui.good),
  ('late', 'too late', Ui.warn),
  ('too_slow', 'button too slow', Color(0xFFB9783A)),
  ('passed', 'let go', Ui.bad),
  ('lost', 'lost', Ui.bad),
  ('even', 'gave up the turn', Ui.warn),
  ('unclear', 'not readable', Ui.idle),
];

String moveWord(String choice) => switch (choice) {
      'wait' => 'nothing',
      'reset' => 'back to neutral',
      _ => choice,
    };

class CoachPage extends StatefulWidget {
  const CoachPage({
    super.key,
    required this.repository,
    required this.port,
    this.playerFactory = createMediaKitClipPlayer,
    this.pollInterval = const Duration(seconds: 2),
  });

  final CoachRepository repository;
  final CoachPort port;
  final NotesClipPlayerSessionFactory playerFactory;
  final Duration pollInterval;

  @override
  State<CoachPage> createState() => _CoachPageState();
}

class _CoachPageState extends State<CoachPage> {
  final _scroll = ScrollController();
  Timer? _verdictDelay;
  (CoachCard, CoachVerdict)? _unsent;
  Timer? _poll;
  CoachBook? _book;
  DateTime? _bookChangedAt;
  CoachRun? _run;
  Object? _error;
  String? _startError;
  String? _verdictError;
  bool _loaded = false;
  bool _reading = false;
  DateTime? _startedAt;
  String? _startedAfter;
  String? _opponent;
  CoachCard? _selected;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _poll = Timer.periodic(widget.pollInterval, (_) => unawaited(_refresh()));
  }

  @override
  void dispose() {
    _poll?.cancel();
    _sendVerdict();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_reading) return;
    _reading = true;
    try {
      final run = await widget.repository.readRun();
      final changed = await widget.repository.bookChangedAt();
      final book = changed == _bookChangedAt && _loaded
          ? _book
          : await widget.repository.read();
      if (!mounted) return;
      setState(() {
        _run = run;
        final started = _startedAt;
        if (started != null) {
          if (run?.state == CoachRunState.running ||
              run?.startedAt != _startedAfter) {
            _startedAt = null;
            _startError = null;
          } else if (DateTime.now().difference(started) >
              const Duration(seconds: 20)) {
            _startedAt = null;
            _startError = 'The coach did not start. '
                'Log: ${widget.repository.logPath}';
          }
        }
        if (run?.startedAt != _startedAfter) _startError = null;
        _verdictError = widget.repository.settleVerdicts(run, book)
            ? null
            : 'Your answer was not saved. '
                'Log: ${widget.repository.directory}/feedback.log';
        _book = book;
        _bookChangedAt = changed;
        _loaded = true;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _error = 'The cards could not be read: $error';
      });
    } finally {
      _reading = false;
    }
  }

  Future<bool> _attempt(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } on Object catch (error) {
      if (!mounted) return false;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('$error')));
      return false;
    }
  }

  Future<void> _update() async {
    setState(() {
      _startedAt = DateTime.now();
      _startedAfter = _run?.startedAt;
      _startError = null;
    });
    final started = await _attempt(widget.port.refreshCoach);
    if (!started && mounted) setState(() => _startedAt = null);
  }

  void _judge(CoachCard card, CoachVerdict verdict) {
    if (_unsent != null && _unsent!.$1.key != card.key) _sendVerdict();
    setState(() {
      _verdictError = null;
      widget.repository
        ..forgetVerdict(card.key)
        ..pendingVerdicts[card.key] = verdict;
    });
    _unsent = (card, verdict);
    _verdictDelay?.cancel();
    _verdictDelay = Timer(const Duration(milliseconds: 600), _sendVerdict);
  }

  void _sendVerdict() {
    _verdictDelay?.cancel();
    final unsent = _unsent;
    _unsent = null;
    if (unsent == null) return;
    unawaited(_record(unsent.$1, unsent.$2));
  }

  Future<void> _record(CoachCard card, CoachVerdict verdict) async {
    final repository = widget.repository..verdictSent(card.key);
    final sent =
        await _attempt(() => widget.port.recordVerdict(card.id, verdict.name));
    if (sent || repository.pendingVerdicts[card.key] != verdict) return;
    repository.forgetVerdict(card.key);
    if (mounted) setState(() {});
  }

  void _open(CoachCard? card) {
    setState(() => _selected = card);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  CoachVerdict? _verdictOf(CoachCard card) =>
      widget.repository.pendingVerdicts[card.key] ?? card.verdict;

  bool _aside(CoachCard card) => switch (_verdictOf(card)) {
        CoachVerdict.knew || CoachVerdict.wrong => true,
        _ => false,
      };

  bool get _updating =>
      _startedAt != null || _run?.state == CoachRunState.running;

  @override
  Widget build(BuildContext context) {
    final cards = _book?.cards ?? const <CoachCard>[];
    var selected = _selected;
    for (final card in cards) {
      if (card.key == _selected?.key) {
        selected = card;
        break;
      }
      if (card.spotKey == _selected?.spotKey) selected = card;
    }
    return SingleChildScrollView(
      key: const ValueKey('coach-page'),
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(28, 26, 28, 40),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: selected == null ? _list(cards) : _detail(selected),
        ),
      ),
    );
  }

  Widget _list(List<CoachCard> cards) {
    final opponents = <String, int>{};
    for (final card in cards) {
      opponents[card.opponent] = (opponents[card.opponent] ?? 0) + 1;
    }
    final opponent = opponents.containsKey(_opponent) ? _opponent : null;
    final shown = [
      for (final card in cards)
        if (opponent == null || card.opponent == opponent) card
    ];
    final active = [
      for (final card in shown)
        if (!_aside(card)) card
    ];
    final aside = [
      for (final card in shown)
        if (_aside(card)) card
    ];
    final book = _book;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Coach', style: Ui.h1),
                  SizedBox(height: 4),
                  Text('The habits that cost you most, worst first.',
                      style: Ui.bodyMid),
                ],
              ),
            ),
            if (book != null)
              Tooltip(
                message: 'Reads new sets and writes cards for what changed',
                child: OutlinedButton.icon(
                  key: const ValueKey('coach-refresh'),
                  onPressed: _updating ? null : _update,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(_updating ? 'Updating' : 'Update'),
                ),
              ),
          ],
        ),
        const SizedBox(height: 20),
        if (_error ?? _startError ?? _verdictError case final problem?) ...[
          StatusSurface(
            tone: StatusTone.failed,
            icon: Icons.error_outline,
            child: Text('$problem'),
          ),
          const SizedBox(height: 16),
        ],
        if (_updating)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: _UpdatingLine(
                message: _startedAt == null ? _run?.message : null),
          )
        else if (_run?.state == CoachRunState.failed) ...[
          StatusSurface(
            key: const ValueKey('coach-failed'),
            tone: StatusTone.failed,
            icon: Icons.error_outline,
            child: Text('The last update failed: ${_run!.message}\n'
                'Log: ${widget.repository.logPath}'),
          ),
          const SizedBox(height: 16),
        ],
        if (!_loaded)
          const SizedBox.shrink()
        else if (book == null)
          _FirstRun(onStart: _updating ? null : _update)
        else if (cards.isEmpty)
          const UiPanel(
            child: Text(
                'No habit has shown up often enough yet. A card needs the same '
                'mistake at least three times.',
                style: Ui.bodyMid),
          )
        else ...[
          if (opponents.length > 1) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _Filter(
                    label: 'All matchups',
                    count: cards.length,
                    selected: opponent == null,
                    onTap: () => setState(() => _opponent = null)),
                for (final entry in opponents.entries)
                  _Filter(
                      label: entry.key,
                      count: entry.value,
                      selected: opponent == entry.key,
                      onTap: () => setState(() => _opponent = entry.key)),
              ],
            ),
            const SizedBox(height: 18),
          ],
          if (active.isNotEmpty)
            _LeadCard(card: active.first, onOpen: () => _open(active.first))
          else
            const UiPanel(
                child:
                    Text('Nothing left to work on here.', style: Ui.bodyMid)),
          if (active.length > 1) ...[
            const SizedBox(height: 26),
            const UiCaps('After that'),
            const SizedBox(height: 10),
            _Rows(cards: active.skip(1).toList(), onOpen: _open),
          ],
          if (opponent == null && book.punishes.isNotEmpty) ...[
            const SizedBox(height: 26),
            _PunishTrend(sets: book.punishes),
          ],
          if (aside.isNotEmpty) ...[
            const SizedBox(height: 26),
            const UiCaps('Set aside by you'),
            const SizedBox(height: 10),
            Opacity(opacity: 0.65, child: _Rows(cards: aside, onOpen: _open)),
          ],
        ],
      ],
    );
  }

  Widget _detail(CoachCard card) => _CoachDetail(
        key: ValueKey('coach-detail-${card.spotKey}'),
        card: card,
        clipDirectory: widget.repository.clipDirectory,
        playerFactory: widget.playerFactory,
        verdict: _verdictOf(card),
        onVerdict: (verdict) => _judge(card, verdict),
        onOpenSource: (url) =>
            unawaited(_attempt(() => widget.port.openSource(url))),
        onBack: () => _open(null),
      );
}

class _UpdatingLine extends StatelessWidget {
  const _UpdatingLine({required this.message});

  final String? message;

  @override
  Widget build(BuildContext context) => Row(
        key: const ValueKey('coach-updating'),
        children: [
          const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
          Expanded(
              child: Text(
                  message == null || message!.isEmpty ? 'Starting' : message!,
                  style: Ui.small)),
        ],
      );
}

class _FirstRun extends StatelessWidget {
  const _FirstRun({required this.onStart});

  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) => UiPanel(
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('No cards yet', style: Ui.h2),
            const SizedBox(height: 6),
            const Text(
                'The coach reads every set you recorded, finds the mistakes you '
                'repeat, and writes one card for each: what happens, what to do '
                'instead, and a drill.',
                style: Ui.bodyMid),
            const SizedBox(height: 16),
            FilledButton(
                key: const ValueKey('coach-first-run'),
                onPressed: onStart,
                child: const Text('Read my sets')),
          ],
        ),
      );
}

class _Filter extends StatelessWidget {
  const _Filter({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: selected ? const Color(0xFF1E2827) : Colors.transparent,
        shape: StadiumBorder(
            side: BorderSide(
                color: selected
                    ? AfterimageTheme.accentStrong
                    : AfterimageTheme.hairline)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('coach-filter-$label'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
            child: Text.rich(TextSpan(children: [
              TextSpan(
                  text: label,
                  style: Ui.small.copyWith(
                      fontWeight: FontWeight.w600,
                      color: selected ? Ui.ink : Ui.inkMid)),
              TextSpan(
                  text: '  $count', style: Ui.small.copyWith(color: Ui.inkLow)),
            ])),
          ),
        ),
      );
}

class _LeadCard extends StatelessWidget {
  const _LeadCard({required this.card, required this.onOpen});

  final CoachCard card;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => UiPanel(
        key: const ValueKey('coach-lead'),
        onTap: onOpen,
        border: AfterimageTheme.accentStrong.withValues(alpha: 0.4),
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const UiCaps('Work on this first', color: AfterimageTheme.accent),
            const SizedBox(height: 8),
            Text(card.headline, style: Ui.h1.copyWith(fontSize: 21)),
            const SizedBox(height: 16),
            _Exchange(card: card),
            const SizedBox(height: 16),
            Text(card.question, style: Ui.bodyMid),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(child: _OutcomeBar(card: card)),
              const SizedBox(width: 20),
              FilledButton(
                  key: const ValueKey('coach-open-lead'),
                  onPressed: onOpen,
                  child: const Text('Open the drill')),
            ]),
          ],
        ),
      );
}

class _Exchange extends StatelessWidget {
  const _Exchange({required this.card});

  final CoachCard card;

  @override
  Widget build(BuildContext context) {
    final block = card.kind == 'punish_block';
    final habit = card.habit;
    final steps = [
      _Step(
        caption: '${card.opponent} does',
        name: card.move,
        detail: block
            ? (card.minus == null
                ? 'you block it'
                : '${card.minus!.replaceAll('-', '\u2212')} on block')
            : card.kind == 'reaction'
                ? 'slow enough to react'
                : 'in neutral',
        image: card.moveImage,
        color: Ui.inkLow,
      ),
      _Step(
        caption: 'You mostly do',
        name: moveWord(habit?.choice ?? 'wait'),
        detail: habit == null ? '' : '${habit.count} of ${card.spots} times',
        image: habit?.image,
        color: Ui.bad,
      ),
      _Step(
        caption: card.kind == 'read' ? 'Press first' : 'Do this',
        name: card.answer,
        detail: 'wins ${card.covered} of ${card.spots}'
            '${card.answerFrame == null ? '' : ', hits on frame ${card.answerFrame}'}',
        image: card.answerImage,
        color: Ui.good,
      ),
    ];
    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth < 560) {
        return Column(children: [
          for (final (index, step) in steps.indexed) ...[
            if (index > 0) const SizedBox(height: 8),
            step,
          ]
        ]);
      }
      return IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final (index, step) in steps.indexed) ...[
            if (index > 0)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: Icon(Icons.arrow_forward_rounded,
                    size: 18, color: Ui.inkLow),
              ),
            Expanded(child: step),
          ],
        ]),
      );
    });
  }
}

class _Step extends StatelessWidget {
  const _Step({
    required this.caption,
    required this.name,
    required this.detail,
    required this.image,
    required this.color,
  });

  final String caption;
  final String name;
  final String detail;
  final String? image;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: AfterimageTheme.canvas,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AfterimageTheme.hairline),
        ),
        child: Row(children: [
          _Picture(path: image, width: 58, height: 58),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(children: [
                  Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                          color: color,
                          borderRadius: BorderRadius.circular(2))),
                  const SizedBox(width: 6),
                  Flexible(
                      child: Text(caption,
                          style: Ui.small.copyWith(color: Ui.inkLow),
                          overflow: TextOverflow.ellipsis)),
                ]),
                const SizedBox(height: 3),
                Text(name, style: Ui.h2.copyWith(fontSize: 16)),
                if (detail.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(detail, style: Ui.small),
                ],
              ],
            ),
          ),
        ]),
      );
}

class _Picture extends StatelessWidget {
  const _Picture(
      {required this.path, required this.width, required this.height});

  final String? path;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    const empty = Icon(Icons.remove_rounded, size: 18, color: Ui.inkLow);
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: width,
        height: height,
        color: AfterimageTheme.panelRaised,
        child: path == null
            ? empty
            : Image.file(File(path!),
                fit: BoxFit.contain,
                cacheWidth: (width * 2).round(),
                errorBuilder: (_, __, ___) => empty),
      ),
    );
  }
}

List<(int, String, Color)> _counted(CoachCard card) => [
      for (final (key, label, color) in _outcomes)
        if (card.count(key) > 0) (card.count(key), label, color)
    ];

class _OutcomeBar extends StatelessWidget {
  const _OutcomeBar({required this.card});

  final CoachCard card;

  @override
  Widget build(BuildContext context) {
    final parts = _counted(card);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
            builder: (context, constraints) => UiSplitBar(
                width: constraints.maxWidth,
                parts: [for (final part in parts) (part.$1, part.$3)])),
        const SizedBox(height: 8),
        Wrap(spacing: 14, runSpacing: 4, children: [
          for (final part in parts)
            UiKey(color: part.$3, label: '${part.$1} ${part.$2}')
        ]),
      ],
    );
  }
}

class _Rows extends StatelessWidget {
  const _Rows({required this.cards, required this.onOpen});

  final List<CoachCard> cards;
  final ValueChanged<CoachCard?> onOpen;

  @override
  Widget build(BuildContext context) => UiPanel(
        padding: const EdgeInsets.all(8),
        child: Column(children: [
          for (final card in cards)
            UiHoverRow(
              key: ValueKey('coach-card-${card.key}'),
              onTap: () => onOpen(card),
              child: Row(children: [
                _Picture(path: card.moveImage, width: 46, height: 46),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(card.headline,
                          style: Ui.body.copyWith(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(
                          '${card.kind == 'read' ? 'Press' : 'Use'} ${card.answer}'
                          '  ·  wins ${card.covered} of ${card.spots}',
                          style: Ui.small),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                UiSplitBar(parts: [
                  for (final part in _counted(card)) (part.$1, part.$3)
                ]),
                const SizedBox(width: 10),
                const UiChevron(),
              ]),
            ),
        ]),
      );
}

class _PunishTrend extends StatelessWidget {
  const _PunishTrend({required this.sets});

  final List<CoachSet> sets;

  @override
  Widget build(BuildContext context) {
    final good = sets.fold<int>(0, (sum, set) => sum + set.good);
    final chances = sets.fold<int>(0, (sum, set) => sum + set.chances);
    return UiPanel(
      key: const ValueKey('coach-punish-trend'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('You punished $good of $chances blocked moves that were unsafe',
              style: Ui.h2),
          const SizedBox(height: 4),
          const Text('Each bar is one set. Green is a punish you took.',
              style: Ui.small),
          const SizedBox(height: 16),
          _SetBars(sets: sets),
        ],
      ),
    );
  }
}

class _SetBars extends StatelessWidget {
  const _SetBars({required this.sets});

  final List<CoachSet> sets;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            reverse: true,
            child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: constraints.maxWidth),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final (index, set) in sets.indexed)
                      Padding(
                        padding: EdgeInsets.only(left: index == 0 ? 0 : 18),
                        child: Column(children: [
                          Text('${set.good} of ${set.chances}',
                              style: Ui.small),
                          const SizedBox(height: 6),
                          for (var spot = set.chances; spot > 0; spot--)
                            Container(
                              width: 44,
                              height: math.min(7, 110 / set.chances),
                              margin: EdgeInsets.only(
                                  top: math.min(2, 30 / set.chances)),
                              decoration: BoxDecoration(
                                  color: spot <= set.good
                                      ? Ui.good
                                      : AfterimageTheme.hairlineStrong,
                                  borderRadius: BorderRadius.circular(2)),
                            ),
                          const SizedBox(height: 6),
                          Text(_shortDay(set.day),
                              style: Ui.small.copyWith(color: Ui.inkLow)),
                        ]),
                      ),
                  ],
                )),
          ));
}

String _shortDay(DateTime? day) {
  if (day == null) return '';
  final parts = formatPlayedDate(day).split(' ');
  return '${parts[0]} ${parts[1]}';
}

class _CoachDetail extends StatefulWidget {
  const _CoachDetail({
    super.key,
    required this.card,
    required this.clipDirectory,
    required this.playerFactory,
    required this.verdict,
    required this.onVerdict,
    required this.onOpenSource,
    required this.onBack,
  });

  final CoachCard card;
  final String clipDirectory;
  final NotesClipPlayerSessionFactory playerFactory;
  final CoachVerdict? verdict;
  final ValueChanged<CoachVerdict> onVerdict;
  final ValueChanged<String> onOpenSource;
  final VoidCallback onBack;

  @override
  State<_CoachDetail> createState() => _CoachDetailState();
}

class _CoachDetailState extends State<_CoachDetail> {
  CoachClip? _clip;
  int _playRequest = 0;
  final _player = GlobalKey();

  void _play(CoachClip clip) {
    setState(() {
      _clip = clip;
      _playRequest++;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final player = _player.currentContext;
      if (player == null || !player.mounted) return;
      unawaited(Scrollable.ensureVisible(player,
          alignment: 0.1, duration: const Duration(milliseconds: 200)));
    });
  }

  @override
  Widget build(BuildContext context) {
    final card = widget.card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('coach-back'),
            onPressed: widget.onBack,
            icon: const Icon(Icons.arrow_back_rounded, size: 18),
            label: const Text('All cards'),
          ),
        ),
        const SizedBox(height: 10),
        Text(card.headline, style: Ui.h1),
        const SizedBox(height: 16),
        _Exchange(card: card),
        const SizedBox(height: 18),
        LayoutBuilder(builder: (context, constraints) {
          if (constraints.maxWidth < 960) {
            return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _advice(card),
                  const SizedBox(height: 16),
                  _evidence(card),
                ]);
          }
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: 5, child: _advice(card)),
            const SizedBox(width: 16),
            Expanded(flex: 4, child: _evidence(card)),
          ]);
        }),
        const SizedBox(height: 16),
        _feedback(),
        if (card.sources.isNotEmpty) ...[
          const SizedBox(height: 20),
          _sources(card),
        ],
      ],
    );
  }

  Widget _advice(CoachCard card) => UiPanel(
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Part(title: 'What happens', text: card.observation),
            _Part(title: 'Ask yourself', text: card.question),
            _Part(title: 'Try this instead', text: card.alternative),
            _Part(title: 'Drill', text: card.drill, last: true),
          ],
        ),
      );

  Widget _evidence(CoachCard card) {
    final withVideo = [
      for (final clip in card.clips)
        if (clip.file != null) clip
    ];
    final clip = _clip;
    return UiPanel(
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const UiCaps('Your games'),
          const SizedBox(height: 12),
          _OutcomeBar(card: card),
          if (card.damage > 0) ...[
            const SizedBox(height: 12),
            Text('${Ui.thousands(card.damage)} damage taken in these spots.',
                style: Ui.small),
          ],
          if (card.sets.length > 1) ...[
            const SizedBox(height: 18),
            _SetBars(sets: card.sets),
          ],
          const SizedBox(height: 18),
          if (withVideo.isEmpty)
            const Text(
                'These games were captured live, so there is no video to '
                'watch. The moments are below.',
                style: Ui.small)
          else ...[
            if (clip != null) ...[
              KeyedSubtree(
                  key: _player,
                  child: NotesClipPlayer(
                    key: const ValueKey('coach-player'),
                    clip: clip.toNoteClip(),
                    filePath: '${widget.clipDirectory}/${clip.file}',
                    playerFactory: widget.playerFactory,
                    playRequest: _playRequest,
                    playOnOpen: true,
                  )),
              const SizedBox(height: 12),
            ],
            LayoutBuilder(builder: (context, constraints) {
              final columns = constraints.maxWidth < 520 ? 2 : 3;
              final width =
                  (constraints.maxWidth - 10 * (columns - 1)) / columns;
              return Wrap(spacing: 10, runSpacing: 10, children: [
                for (final entry in withVideo)
                  SizedBox(
                    width: width,
                    child: _ClipTile(
                      clip: entry,
                      directory: widget.clipDirectory,
                      playing: entry.file == clip?.file,
                      onTap: () => _play(entry),
                    ),
                  ),
              ]);
            }),
          ],
          for (final entry in card.clips)
            if (entry.file == null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                    '${_shortDay(entry.day)}, game ${entry.replay}'
                    '${entry.round == null ? '' : ', round ${entry.round}'}: '
                    'you did ${moveWord(entry.choice)}'
                    '${entry.damage > 0 ? ', took ${entry.damage}' : ''}',
                    style: Ui.body.copyWith(fontSize: 13.5)),
              ),
        ],
      ),
    );
  }

  Widget _feedback() => UiPanel(
        padding: const EdgeInsets.fromLTRB(22, 14, 22, 14),
        child: Wrap(
          spacing: 10,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('Is this card right?', style: Ui.bodyMid),
            for (final (verdict, label) in const [
              (CoachVerdict.worth, 'Worth working on'),
              (CoachVerdict.knew, 'I knew that'),
              (CoachVerdict.wrong, "That's wrong"),
            ])
              ChoiceChip(
                key: ValueKey('coach-verdict-${verdict.name}'),
                label: Text(label),
                selected: widget.verdict == verdict,
                onSelected: (_) => widget.onVerdict(verdict),
              ),
            if (widget.verdict == CoachVerdict.knew ||
                widget.verdict == CoachVerdict.wrong)
              const Text('Moved to the bottom of the list.', style: Ui.small),
          ],
        ),
      );

  Widget _sources(CoachCard card) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
              'Written by ${card.writer == 'llm' ? 'DeepSeek' : 'the built-in template'} '
              'from your captures. Winning moves are simulated, not tested in '
              'the game. Background from Dustloop:',
              style: Ui.small),
          const SizedBox(height: 4),
          for (final source in card.sources)
            InkWell(
              onTap: () => widget.onOpenSource(source.url),
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                    '${source.title.replaceFirst('GGST/', '')} (${source.license})',
                    style:
                        Ui.small.copyWith(color: AfterimageTheme.accentStrong)),
              ),
            ),
        ],
      );
}

class _Part extends StatelessWidget {
  const _Part({required this.title, required this.text, this.last = false});

  final String title;
  final String text;
  final bool last;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(bottom: last ? 0 : 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            UiCaps(title),
            const SizedBox(height: 6),
            Text(text, style: Ui.body.copyWith(fontSize: 15, height: 1.5)),
          ],
        ),
      );
}

class _ClipTile extends StatelessWidget {
  const _ClipTile({
    required this.clip,
    required this.directory,
    required this.playing,
    required this.onTap,
  });

  final CoachClip clip;
  final String directory;
  final bool playing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        key: ValueKey('coach-clip-${clip.file}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                clipBehavior: Clip.antiAlias,
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                      width: playing ? 2 : 1,
                      color: playing
                          ? AfterimageTheme.accentStrong
                          : AfterimageTheme.hairline),
                ),
                decoration: BoxDecoration(
                    color: AfterimageTheme.panelRaised,
                    borderRadius: BorderRadius.circular(8)),
                child: Stack(fit: StackFit.expand, children: [
                  if (clip.poster != null)
                    Image.file(File('$directory/${clip.poster}'),
                        fit: BoxFit.cover,
                        cacheWidth: 560,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                  const Center(
                      child: Icon(Icons.play_circle_fill_rounded,
                          size: 34, color: Colors.white70)),
                ]),
              ),
            ),
            const SizedBox(height: 5),
            Text('You did ${moveWord(clip.choice)}',
                style: Ui.small
                    .copyWith(color: Ui.ink, fontWeight: FontWeight.w600)),
            Text('${_shortDay(clip.day)}, game ${clip.replay}',
                style: Ui.small.copyWith(color: Ui.inkLow)),
          ],
        ),
      );
}
