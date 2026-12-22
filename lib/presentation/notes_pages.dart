import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../app/theme.dart';
import '../domain/notes_models.dart';
import '../services/notes_repository.dart';
import 'ui/ui.dart';
import 'widgets/move_card_views.dart';
import 'widgets/notes_clip_player.dart';
import 'widgets/options_table.dart';
import 'widgets/reference_views.dart';
import 'widgets/sequence_overview.dart';
import 'widgets/status_surface.dart';

// The sequence list: the finder's situations per opponent, with Save and Save
// mixup writing StriveLabs recordings. Code names keep "notes" from the page this
// replaced.

class NotesListPage extends StatefulWidget {
  const NotesListPage({
    super.key,
    required this.repository,
    required this.onOpen,
    required this.onClose,
  });

  final NotesRepository repository;
  final ValueChanged<NotePreview> onOpen;
  final VoidCallback onClose;

  @override
  State<NotesListPage> createState() => _NotesListPageState();
}

class _NotesListPageState extends State<NotesListPage> {
  List<NotePreview>? _previews;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final previews = await widget.repository.list();
      if (!mounted) return;
      setState(() {
        _previews = previews;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final previews = _previews;
    DateTime? played(NotePreview preview) =>
        batchPlayedAt(preview.batchLabel) ?? preview.sortDate;
    int byDate(NotePreview a, NotePreview b) =>
        (played(b) ?? DateTime(0)).compareTo(played(a) ?? DateTime(0));
    final own = [...?previews?.where((preview) => !preview.isReference)]
      ..sort(byDate);
    final reference = [...?previews?.where((preview) => preview.isReference)]
      ..sort(byDate);
    return SingleChildScrollView(
      key: const ValueKey('notes-list'),
      padding: const EdgeInsets.fromLTRB(28, 26, 28, 40),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Sequences', style: Ui.h1),
                        SizedBox(height: 4),
                        Text(
                            'What happened in your recorded sets, situation '
                            'by situation.',
                            style: Ui.bodyMid),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              if (_error != null)
                StatusSurface(
                  tone: StatusTone.failed,
                  icon: Icons.error_outline,
                  child: Text('Sequences could not be loaded: $_error'),
                )
              else if (previews == null)
                const Center(child: CircularProgressIndicator())
              else if (previews.isEmpty)
                const _EmptyNotes()
              else ...[
                for (final group in _matchups(own))
                  _MatchupPanel(sets: group, onOpen: widget.onOpen),
                if (reference.isNotEmpty) ...[
                  SizedBox(height: own.isEmpty ? 0 : 14),
                  const UiCaps('High-level reference sets'),
                  const SizedBox(height: 4),
                  const Text(
                      "Other players' games, used to compare against. They "
                      'are not part of your history.',
                      style: Ui.small),
                  const SizedBox(height: 10),
                  for (final group in _matchups(reference))
                    _MatchupPanel(sets: group, onOpen: widget.onOpen),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

List<List<NotePreview>> _matchups(List<NotePreview> newestFirst) {
  final groups = <String, List<NotePreview>>{};
  for (final preview in newestFirst) {
    groups.putIfAbsent(preview.opponent, () => []).add(preview);
  }
  return groups.values.toList();
}

class _MatchupPanel extends StatelessWidget {
  const _MatchupPanel({required this.sets, required this.onOpen});

  final List<NotePreview> sets;
  final ValueChanged<NotePreview> onOpen;

  @override
  Widget build(BuildContext context) {
    final played = sets.fold<int>(0, (sum, set) => sum + (set.replays ?? 0));
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: UiPanel(
        padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Expanded(
                      child: Text('vs ${sets.first.opponent}', style: Ui.h2)),
                  if (sets.length > 1)
                    Text(
                        '${sets.length} sets'
                        '${played > 0 ? '  ·  ${games(played)}' : ''}',
                        style: Ui.small),
                ],
              ),
            ),
            for (final set in sets)
              _NotesListTile(preview: set, onOpen: () => onOpen(set)),
          ],
        ),
      ),
    );
  }
}

class _NotesListTile extends StatelessWidget {
  const _NotesListTile({required this.preview, required this.onOpen});

  final NotePreview preview;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final played = batchPlayedAt(preview.batchLabel) ?? preview.sortDate;
    final situations = preview.situationCount ?? preview.cardCount;
    final facts = [
      if (preview.replays != null) games(preview.replays!),
      '$situations ${situations == 1 ? 'situation' : 'situations'}',
      if (preview.batchLabel.endsWith('_live')) 'no video',
    ].join('  ·  ');
    return Tooltip(
      key: ValueKey('notes-entry-${preview.documentPath}'),
      message: preview.batchLabel,
      waitDuration: const Duration(milliseconds: 700),
      child: UiHoverRow(
        onTap: onOpen,
        padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
        child: Row(
          children: [
            SizedBox(
              width: 112,
              child: Text(played == null ? 'No date' : formatPlayedDate(played),
                  style: Ui.body.copyWith(fontWeight: FontWeight.w600)),
            ),
            Expanded(child: Text(facts, style: Ui.small)),
            if (preview.isReference)
              UiPill(
                  key: ValueKey('reference-badge-${preview.batchLabel}'),
                  label: 'Reference',
                  color: Ui.reference)
            else if (preview.hasReference)
              const UiPill(
                  label: 'Compared with high-level',
                  color: Ui.reference,
                  icon: Icons.compare_arrows_rounded),
            const SizedBox(width: 4),
            IconButton(
              key: const ValueKey('open-notes-entry'),
              tooltip: 'Open',
              onPressed: onOpen,
              icon: const UiChevron(),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyNotes extends StatelessWidget {
  const _EmptyNotes();
  @override
  Widget build(BuildContext context) {
    return const StatusSurface(
      tone: StatusTone.blocked,
      icon: Icons.playlist_play_rounded,
      child: Text('No sequences yet. They appear after a recorded batch.'),
    );
  }
}

enum _PageTab { spots, hits, damage }

class NotesPage extends StatefulWidget {
  const NotesPage({
    super.key,
    required this.repository,
    required this.preview,
    required this.onBack,
    this.playerFactory = createMediaKitClipPlayer,
    this.onSavingChanged,
  });

  final NotesRepository repository;
  final NotePreview preview;
  final VoidCallback onBack;
  final NotesClipPlayerSessionFactory playerFactory;
  final ValueChanged<bool>? onSavingChanged;

  @override
  State<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends State<NotesPage> {
  NoteSequenceData? _data;
  Object? _error;
  bool _saving = false;
  final Set<String> _saved = <String>{};
  _PageTab _tab = _PageTab.spots;
  // The situation shown on its own; null on the landing.
  String? _selected;
  final _scroll = ScrollController();
  // Card id to its open tab (0 read, 1 clips, 2 frame grid).
  final Map<String, int> _cardTab = {};
  // The one sequence whose clip is open, under its row; null when none is.
  String? _openSequence;
  final Map<String, (Set<String>, String)> _clipFilters = {};
  ScaffoldMessengerState? _scaffoldMessenger;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scaffoldMessenger = ScaffoldMessenger.maybeOf(context);
  }

  @override
  void dispose() {
    _scroll.dispose();
    final messenger = _scaffoldMessenger;
    if (messenger != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (messenger.mounted) messenger.hideCurrentSnackBar();
      });
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final data = await widget.repository.read(widget.preview);
      if (!mounted) return;
      setState(() {
        _data = data;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _error = error);
    }
  }

  Future<void> _save(String savedKey, List<LabRecording> recordings) async {
    final data = _data;
    if (data == null || _saving || recordings.isEmpty) return;
    setState(() => _saving = true);
    widget.onSavingChanged?.call(true);
    String message;
    var succeeded = false;
    try {
      final result =
          await widget.repository.saveRecordings(data.document, recordings);
      message = result.message;
      succeeded = true;
    } on Object catch (error) {
      message = 'Could not save: $error';
    }
    widget.onSavingChanged?.call(false);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (succeeded) _saved.add(savedKey);
    });
    _scaffoldMessenger?.hideCurrentSnackBar();
    _scaffoldMessenger?.showSnackBar(
      SnackBar(
        key: ValueKey(succeeded ? 'save-done' : 'save-failed'),
        content: Text(message),
        duration: const Duration(seconds: 6),
      ),
    );
  }

  SequenceCard? _selectedCard(NoteSequenceData data) {
    final id = _selected;
    if (id == null) return null;
    for (final card in data.document.cards) {
      if (card.id == id) return card;
    }
    return null;
  }

  /// The cards a situation is stepped through with: its own kind, in page order.
  List<SequenceCard> _siblings(SequenceDocument document, SequenceCard card) =>
      [
        for (final other in document.cards)
          if (other.isEventCard == card.isEventCard) other
      ];

  void _open(SequenceCard? card) {
    setState(() {
      _selected = card?.id;
      _openSequence = null;
      if (card != null) {
        _tab = card.isEventCard ? _PageTab.hits : _PageTab.spots;
      }
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final selected = data == null ? null : _selectedCard(data);
    return SingleChildScrollView(
      key: const ValueKey('notes-page'),
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(28, 20, 28, 44),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (data != null && selected != null)
                _detailCrumb(data, selected)
              else
                _pageHeader(data),
              const SizedBox(height: 20),
              if (_error != null)
                StatusSurface(
                  tone: StatusTone.failed,
                  icon: Icons.error_outline,
                  child: Text('These sequences could not be opened: $_error'),
                )
              else if (data == null)
                const Center(child: CircularProgressIndicator())
              else if (selected != null)
                ..._buildDetail(context, data, selected)
              else
                ..._buildLanding(context, data),
              if (data != null && data.document.clipErrors.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(
                  data.document.clipErrors.join('\n'),
                  style: Ui.small.copyWith(color: Ui.inkLow),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _pageHeader(NoteSequenceData? data) {
    final document = data?.document;
    final played = batchPlayedAt(widget.preview.batchLabel);
    final replays = document?.replays ?? document?.ledger?.replays;
    final referenceGames =
        document == null || document.isReference ? null : document.reference;
    final facts = [
      if (document?.player case final player?) player,
      if (played != null) formatPlayedDate(played),
      if (replays != null && replays > 0) games(replays),
    ].join('  ·  ');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IconButton(
          key: const ValueKey('back-from-sequences'),
          tooltip: 'All sets',
          onPressed: _saving ? null : widget.onBack,
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Tooltip(
            message: widget.preview.batchLabel,
            waitDuration: const Duration(milliseconds: 700),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('vs ${widget.preview.opponent}', style: Ui.h1),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (facts.isNotEmpty)
                      Text(facts, style: Ui.small.copyWith(fontSize: 13.5)),
                    if (document?.isReference ?? false)
                      const UiPill(label: 'Reference', color: Ui.reference),
                    if (referenceGames?.replays case final count?)
                      UiPill(
                          label:
                              'Compared with ${games(count)} of high-level ${document?.player ?? 'play'}',
                          color: Ui.reference,
                          icon: Icons.compare_arrows_rounded),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _detailCrumb(NoteSequenceData data, SequenceCard card) {
    final siblings = _siblings(data.document, card);
    final index = siblings.indexOf(card);
    return Row(
      children: [
        TextButton.icon(
          key: const ValueKey('back-to-situations'),
          onPressed: () => _open(null),
          icon: const Icon(Icons.arrow_back_rounded, size: 18),
          label: Text('vs ${widget.preview.opponent}'),
        ),
        const Spacer(),
        Text('${index + 1} of ${siblings.length}',
            style: Ui.small.copyWith(color: Ui.inkLow)),
        const SizedBox(width: 6),
        IconButton(
          key: const ValueKey('previous-situation'),
          tooltip: 'Previous',
          visualDensity: VisualDensity.compact,
          onPressed: index > 0 ? () => _open(siblings[index - 1]) : null,
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        IconButton(
          key: const ValueKey('next-situation'),
          tooltip: 'Next',
          visualDensity: VisualDensity.compact,
          onPressed: index >= 0 && index < siblings.length - 1
              ? () => _open(siblings[index + 1])
              : null,
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }

  List<Widget> _buildLanding(BuildContext context, NoteSequenceData data) {
    final document = data.document;
    final situations =
        document.cards.where((card) => !card.isEventCard).toList();
    final events = document.cards.where((card) => card.isEventCard).toList();
    final focus = <SequenceCard>[
      for (final id in document.focus)
        for (final card in situations)
          if (card.id == id) card
    ];
    return [
      _PageNotices(document: document, saveHint: false),
      MatchupStats(document: document),
      const SizedBox(height: 22),
      ..._buildTabs(context, data),
      if (_tab == _PageTab.damage) ...[
        if (document.ledger case final ledger? when ledger.totalDamage > 0)
          _DamageLedgerPanel(
              ledger: ledger,
              player: document.player,
              cards: document.cards,
              onCard: _revealCard,
              reference:
                  document.isReference ? null : document.reference?.ledger),
        if (!document.isReference && document.reference != null)
          ReferencePanel(
              player: document.player ?? 'player',
              reference: document.reference!,
              ledger: document.ledger),
        if (document.trend case final trend?) _TrendPanel(trend: trend),
      ] else if (_tab == _PageTab.hits)
        EventsTable(
            key: const ValueKey('event-cards'),
            cards: events,
            document: document,
            onOpen: _open)
      else ...[
        if (focus.isNotEmpty)
          Column(
            key: const ValueKey('focus-group'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const UiCaps('Work on these'),
              const SizedBox(height: 10),
              for (var index = 0; index < focus.length; index++)
                LeakRow(
                    key: ValueKey('focus-row-${focus[index].id}'),
                    card: focus[index],
                    document: document,
                    onOpen: () => _open(focus[index]),
                    number: index + 1),
              const SizedBox(height: 14),
            ],
          ),
        if (situations.isNotEmpty) ...[
          const UiCaps('All situations'),
          const SizedBox(height: 10),
          SituationsTable(cards: situations, document: document, onOpen: _open),
        ] else
          const StatusSurface(
            tone: StatusTone.blocked,
            icon: Icons.playlist_play_rounded,
            child: Text('No defensive situations in this batch.'),
          ),
      ],
    ];
  }

  List<Widget> _buildDetail(
      BuildContext context, NoteSequenceData data, SequenceCard card) {
    final document = data.document;
    final player = document.player ?? 'player';
    final reference = document.isReference ? null : card.reference;
    final move = document.moves[card.moveId];
    final gap =
        hitGap(card.hits, card.count, reference?.hits, reference?.count);
    final rated = !card.isEventCard && card.count > 0;
    final phases = card.isEventCard ? buttonPhases(card.header) : null;
    final top = phases?.reduce((a, b) => b.$2 > a.$2 ? b : a);
    return [
      if (move != null)
        KeyedSubtree(
          key: ValueKey('move-strip-${card.id}'),
          child: MoveStrip(
              move: move,
              size: 84,
              title: Text(card.title,
                  key: ValueKey('detail-title-${card.id}'), style: Ui.h1)),
        )
      else
        Text(card.title,
            key: ValueKey('detail-title-${card.id}'), style: Ui.h1),
      const SizedBox(height: 16),
      UiPanel(
        key: ValueKey('detail-stats-${card.id}'),
        padding: const EdgeInsets.fromLTRB(22, 16, 22, 16),
        child: Wrap(
          spacing: 44,
          runSpacing: 18,
          children: [
            UiStat(
                label: 'Happened',
                value: '${card.count}',
                unit: card.count == 1 ? 'time' : 'times'),
            if (rated)
              UiStat(
                label: 'You got hit',
                marker: Ui.bad,
                value: Ui.percent(card.hits, card.count),
                unit: '${card.hits} of ${card.count}',
                detail: gap
                    ? const UiPill(
                        label: 'far more often than high-level',
                        color: Ui.bad,
                        icon: Icons.arrow_upward_rounded)
                    : null,
              ),
            if (reference != null &&
                reference.hits != null &&
                (reference.count ?? 0) > 0)
              UiStat(
                key: ValueKey('card-reference-${card.id}'),
                label: 'High-level $player got hit',
                marker: Ui.reference,
                value: Ui.percent(reference.hits!, reference.count!),
                unit: '${reference.hits} of ${reference.count}',
                detail: reference.count! < 5
                    ? const UiPill(label: 'small sample')
                    : null,
              ),
            if (phases != null)
              UiStat(
                key: ValueKey('button-phases-${card.id}'),
                label: 'Your button was hit in',
                value: top!.$1,
                unit: '${top.$2} of ${phases.fold(0, (sum, p) => sum + p.$2)}',
                detail: phases.length > 1
                    ? Text(phases.map((p) => '${p.$2} ${p.$1}').join(' · '),
                        style: Ui.small)
                    : null,
              ),
            if (card.damage > 0)
              UiStat(
                  label: 'Damage taken',
                  value: Ui.thousands(card.damage),
                  unit: card.count > 0
                      ? '${(card.damage / card.count).round()} each time'
                      : null),
          ],
        ),
      ),
      const SizedBox(height: 6),
      _buildCard(context, data, card),
    ];
  }

  List<Widget> _buildTabs(BuildContext context, NoteSequenceData data) {
    final document = data.document;
    final events = document.cards.where((card) => card.isEventCard).length;
    final spots = document.cards.length - events;
    final damage = (document.ledger?.totalDamage ?? 0) > 0 ||
        document.trend != null ||
        (!document.isReference && document.reference != null);
    if (events == 0 && !damage) return const [];
    return [
      UiTabs<_PageTab>(
        key: const ValueKey('page-tabs'),
        tabs: [
          (_PageTab.spots, 'Situations  $spots', const ValueKey('tab-spots')),
          if (events > 0)
            (_PageTab.hits, 'Got hit  $events', const ValueKey('tab-hits')),
          if (damage) (_PageTab.damage, 'Damage', const ValueKey('tab-damage')),
        ],
        selected: _tab,
        onChanged: (value) => setState(() => _tab = value),
      ),
      const SizedBox(height: 20),
    ];
  }

  Future<void> _revealCard(SequenceCard card) async => _open(card);

  Widget _buildCard(
    BuildContext context,
    NoteSequenceData data,
    SequenceCard card,
  ) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final leadIns = card.leadInText ??
        (card.leadIns.isEmpty
            ? null
            : 'lead-ins: ${card.leadIns.map((leadIn) => '${leadIn.label} x${leadIn.count}').join(', ')}');
    final summary = card.read?.summary;
    final hasSummary = summary != null && summary.spots.isNotEmpty;
    final cardTab = _cardTab[card.id] ?? 0;
    final moves = data.document.moves;
    final eventMoves = [
      for (final id in card.moveIds)
        if (moves[id] case final move?) move
    ];
    final filter = _clipFilters[card.id];
    final visibleSequences = filter == null
        ? card.sequences
        : card.sequences.where((s) => filter.$1.contains(s.id)).toList();
    final strivelabs = data.document.strivelabsRecordings;
    final clips = <Widget>[
      if (data.document.clipErrors.isEmpty &&
          data.document.cards
              .expand((card) => card.sequences)
              .every((sequence) => sequence.clip == null))
        const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text('This set has frame data only, so there are no clips.',
                key: ValueKey('no-video-notice'), style: Ui.small)),
      if (filter != null)
        Container(
          key: ValueKey('clip-filter-${card.id}'),
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
          decoration: BoxDecoration(
            color: AfterimageTheme.panelRaised,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(children: [
            const Icon(Icons.filter_alt_outlined, size: 16, color: Ui.inkMid),
            const SizedBox(width: 8),
            Expanded(
                child: Text(
                    'Showing ${visibleSequences.length} of ${card.sequences.length} clips: ${filter.$2}',
                    style: Ui.body)),
            TextButton(
                key: ValueKey('clip-filter-clear-${card.id}'),
                onPressed: () => setState(() => _clipFilters.remove(card.id)),
                child: const Text('Show all')),
          ]),
        ),
      if (filter == null && card.mixups.isNotEmpty) ...[
        const UiCaps('Practice it in training mode'),
        const SizedBox(height: 8),
        UiPanel(
          padding: const EdgeInsets.fromLTRB(16, 6, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var index = 0; index < card.mixups.length; index++)
                _buildMixup(card, index),
              const SizedBox(height: 8),
              Text(
                strivelabs == null
                    ? 'StriveLabs was not found. Save writes to the batch folder only.'
                    : 'Save writes to StriveLabs recordings and the batch folder. '
                        'In game: F5, Recordings, Load into Game\'s Slot N, Player '
                        'Side = the dummy\'s side.',
                key: const ValueKey('strivelabs-notice'),
                style: Ui.small.copyWith(color: Ui.inkLow),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
      ],
      ...[
        if (visibleSequences.isNotEmpty) ...[
          UiCaps(filter == null ? 'Clips' : 'Matching clips'),
          const SizedBox(height: 4),
        ],
        if (filter == null &&
            card.isEventCard &&
            card.count > card.sequences.length)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              'Showing the ${card.sequences.length} most damaging of ${card.count}.',
              key: ValueKey('event-more-${card.id}'),
              style: Ui.small,
            ),
          ),
        for (final sequence in visibleSequences) ...[
          _buildSequence(sequence),
          if (_openSequence == sequence.id && sequence.clip != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 2, 0, 12),
              child: NotesClipPlayer(
                key: ValueKey('clip-${sequence.id}'),
                playerCardKey: ValueKey('clip-player-${sequence.id}'),
                clip: sequence.clip!,
                filePath: _clipPath(data.preview, sequence.clip!),
                playerFactory: widget.playerFactory,
                playOnOpen: true,
              ),
            ),
        ],
      ],
      if (filter == null && card.answers.isNotEmpty) ...[
        const SizedBox(height: 22),
        const UiCaps('Every answer and what it led to'),
        const SizedBox(height: 8),
        _AnswerScoreboard(card: card, player: data.document.player),
      ],
      if (filter == null && leadIns != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(leadIns, style: Ui.small),
        ),
      if (filter == null && card.reversalNote != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            card.reversalNote!,
            key: ValueKey('reversal-note-${card.id}'),
            style: Ui.small,
          ),
        ),
    ];
    return KeyedSubtree(
      child: Padding(
        key: ValueKey('sequence-card-${card.id}'),
        padding: EdgeInsets.zero,
        child: Padding(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (eventMoves.isNotEmpty)
                Padding(
                  key: ValueKey('event-moves-${card.id}'),
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (card.kind == 'pressing')
                        MoveStrip(move: eventMoves.first),
                      if (eventMoves.length > (card.kind == 'pressing' ? 1 : 0))
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text('Hit by',
                                  style: theme.textTheme.bodySmall
                                      ?.copyWith(color: muted)),
                              for (final move in eventMoves
                                  .skip(card.kind == 'pressing' ? 1 : 0))
                                Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    MoveThumb(move: move, size: 64),
                                    Text(move.name,
                                        style: theme.textTheme.bodySmall),
                                  ],
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              if (card.trendText != null && (!hasSummary || cardTab == 1))
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(card.trendText!,
                      key: ValueKey('trend-text-${card.id}'),
                      style: theme.textTheme.bodySmall?.copyWith(color: muted)),
                ),
              for (final flag in card.flags)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    flag.player == null
                        ? flag.reason
                        : '${flag.reason} (${flag.player})',
                    key: ValueKey('flag-${card.id}-${flag.kind}'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: AfterimageTheme.blockedText,
                    ),
                  ),
                ),
              if (card.eventRead.isNotEmpty)
                Padding(
                  key: ValueKey('event-read-${card.id}'),
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final line in card.eventRead)
                        Text(line, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ),
              if (hasSummary) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 14, bottom: 16),
                  child: UiTabs<int>(
                    key: ValueKey('card-tabs-${card.id}'),
                    tabs: [
                      (0, 'Options', ValueKey('card-tab-read-${card.id}')),
                      (
                        1,
                        'Clips  ${card.sequences.length}',
                        ValueKey('card-tab-clips-${card.id}')
                      ),
                      (2, 'Frame data', ValueKey('card-tab-grid-${card.id}')),
                    ],
                    selected: cardTab,
                    onChanged: (value) => setState(() {
                      _cardTab[card.id] = value;
                      _clipFilters.remove(card.id);
                    }),
                  ),
                ),
                if (cardTab == 0)
                  _ReadSummaryView(
                      key: ValueKey('read-view-${card.id}'),
                      summary: summary,
                      reference:
                          data.document.isReference ? null : card.reference,
                      referencePlayer: data.document.player ?? 'player',
                      moves: moves,
                      player: data.document.playerName ??
                          data.document.player ??
                          'Player',
                      opponent:
                          data.document.opponentName ?? data.document.opponent,
                      onWatch: (points, row, versus) => setState(() {
                            _clipFilters[card.id] =
                                (points.toSet(), '$row vs $versus');
                            _cardTab[card.id] = 1;
                            _openSequence = card.sequences
                                .where((s) =>
                                    points.contains(s.id) && s.clip != null)
                                .firstOrNull
                                ?.id;
                          }))
                else if (cardTab == 1)
                  ...clips
                else
                  _SituationReadPanel(
                    read: card.read!,
                    player: data.document.playerName ?? data.document.player,
                    opponent:
                        data.document.opponentName ?? data.document.opponent,
                  ),
              ] else ...[
                if (card.read case final read?)
                  _SituationReadPanel(
                    read: read,
                    player: data.document.playerName ?? data.document.player,
                    opponent:
                        data.document.opponentName ?? data.document.opponent,
                  ),
                ...clips,
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMixup(SequenceCard card, int index) {
    final mixup = card.mixups[index];
    final savedKey = 'mixup-${card.id}-$index';
    final options =
        mixup.files.map((file) => '${file.followUp} x${file.count}').join(', ');
    final heading = mixup.heading;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(
            child: heading == null
                ? Text('mixup ${mixup.label}: $options', style: Ui.body)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(heading,
                          style: Ui.body.copyWith(fontWeight: FontWeight.w600)),
                      Text(options, style: Ui.small),
                    ],
                  ),
          ),
          const SizedBox(width: 10),
          _SaveButton(
            buttonKey: ValueKey('save-mixup-${card.id}-$index'),
            label: 'Save mixup (${mixup.files.length})',
            saved: _saved.contains(savedKey),
            onPressed: _saving
                ? null
                : () => unawaited(_save(
                      savedKey,
                      [for (final file in mixup.files) file.recording],
                    )),
          ),
        ],
      ),
    );
  }

  Widget _buildSequence(LabSequence sequence) {
    final recording = sequence.recording;
    final open = _openSequence == sequence.id;
    final line = sequence.line;
    final result = sequence.result;
    final hasClip = sequence.clip != null;
    return Container(
      key: ValueKey('sequence-${sequence.id}'),
      decoration: BoxDecoration(
        color: open ? AfterimageTheme.panelRaised : null,
        borderRadius: BorderRadius.circular(10),
        border: const Border(bottom: BorderSide(color: Color(0xFF1B2322))),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          hoverColor: Colors.white.withValues(alpha: 0.035),
          onTap: hasClip
              ? () => setState(() => _openSequence = open ? null : sequence.id)
              : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 7, 6, 7),
            child: Row(
              children: [
                IconButton(
                  key: ValueKey('play-${sequence.id}'),
                  tooltip: !hasClip
                      ? 'No clip'
                      : open
                          ? 'Close clip'
                          : 'Play clip',
                  style: IconButton.styleFrom(
                    backgroundColor: hasClip
                        ? AfterimageTheme.accent.withValues(alpha: 0.12)
                        : null,
                  ),
                  onPressed: hasClip
                      ? () => setState(
                            () => _openSequence = open ? null : sequence.id,
                          )
                      : null,
                  icon: Icon(
                      open ? Icons.stop_rounded : Icons.play_arrow_rounded),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (line != null && result != null) ...[
                        Text(line,
                            style:
                                Ui.body.copyWith(fontWeight: FontWeight.w600)),
                        Text(result, style: Ui.small),
                      ] else
                        Text(sequence.summary, style: Ui.body),
                      if (sequence.read case final read?) ...[
                        if (read.kind.isNotEmpty &&
                            !const {
                              'punish',
                              "player's turn",
                              "opponent's turn",
                              'even',
                              'unclear',
                              'mixed',
                            }.contains(read.kind))
                          Text(
                            'Spot: ${read.kind}',
                            key: ValueKey('sequence-read-kind-${sequence.id}'),
                            style: Ui.small.copyWith(color: Ui.inkLow),
                          ),
                        if (read.mistake != null || read.reason != null)
                          Text(
                            read.mistake == null
                                ? 'Read: ${read.reason}'
                                : 'Mistake: ${read.mistake}'
                                    '${read.reason == null || read.reason!.isEmpty ? '' : ' · ${read.reason}'}',
                            key: ValueKey('sequence-read-${sequence.id}'),
                            style: Ui.small.copyWith(color: Ui.inkLow),
                          ),
                      ],
                      if (recording == null && sequence.recordingError != null)
                        Text(
                          'cannot save: ${sequence.recordingError}',
                          style: Ui.small.copyWith(color: Ui.inkLow),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  sequence.where,
                  style: Ui.small.copyWith(
                    color: Ui.inkLow,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 12),
                _SaveButton(
                  buttonKey: ValueKey('save-${sequence.id}'),
                  label: recording == null
                      ? 'Save'
                      : 'Save (${recording.frames}f)',
                  saved: _saved.contains(sequence.id),
                  onPressed: recording == null || _saving
                      ? null
                      : () => unawaited(_save(sequence.id, [recording])),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _clipPath(NotePreview preview, NoteClip clip) {
    final clipsDirectory = _joinPath(preview.directoryPath, 'clips');
    return _joinPath(clipsDirectory, clip.file);
  }
}

class _SaveButton extends StatelessWidget {
  const _SaveButton({
    required this.buttonKey,
    required this.label,
    required this.saved,
    required this.onPressed,
  });

  final Key buttonKey;
  final String label;
  final bool saved;
  final VoidCallback? onPressed;

  /// One width for every Save button, so they line up down the page whatever
  /// the frame count in the label.
  static const double width = 150;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: OutlinedButton.icon(
        key: buttonKey,
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 36),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        ),
        icon: Icon(
          saved ? Icons.check_rounded : Icons.save_alt_rounded,
          size: 16,
        ),
        label: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(saved ? 'Saved' : label, maxLines: 1),
        ),
      ),
    );
  }
}

class _PageNotices extends StatelessWidget {
  const _PageNotices({required this.document, this.saveHint = true});

  final SequenceDocument document;

  /// Where Save writes to. Shown next to the clips, not on the landing.
  final bool saveHint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strivelabs = document.strivelabsRecordings;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (document.isReference) ...[
          StatusSurface(
              key: const ValueKey('reference-notice'),
              tone: StatusTone.blocked,
              icon: Icons.info_outline,
              child: Text(
                  'High-level ${document.player ?? 'player'} reference set. Not counted in your own history.')),
          const SizedBox(height: 12),
        ],
        if (document.warnings.isNotEmpty) ...[
          StatusSurface(
            tone: StatusTone.blocked,
            icon: Icons.warning_amber_rounded,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final warning in document.warnings)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(warning),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (saveHint)
          Text(
            strivelabs == null
                ? 'StriveLabs was not found. Save writes to the batch folder only.'
                : 'Save writes to StriveLabs recordings and the batch folder. '
                    'In game: F5, Recordings, Load into Game\'s Slot N, Player '
                    'Side = the dummy\'s side.',
            key: const ValueKey('strivelabs-notice'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        if (saveHint) const SizedBox(height: 16),
      ],
    );
  }
}

String? formatNoteDate(DateTime? value) {
  if (value == null) return null;
  final local = value.toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${local.year.toString().padLeft(4, '0')}-'
      '${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

String _joinPath(String base, String child) {
  if (child.isEmpty) return base;
  if (child.startsWith('/') || child.startsWith('\\')) return child;
  if (base.endsWith('/') || base.endsWith('\\')) return '$base$child';
  return '$base${Platform.pathSeparator}$child';
}

String _groupedNumber(int value) => value.toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+(?!\d))'), (match) => '${match[1]},');

String _times(int count) => count == 1 ? '1 time' : '$count times';

String _ledgerTime(double seconds) {
  final whole = seconds.clamp(0, double.maxFinite).floor();
  return '${(whole ~/ 60).toString().padLeft(2, '0')}:'
      '${(whole % 60).toString().padLeft(2, '0')}';
}

String _trendNumber(double value) => value.toStringAsFixed(1);

class _TrendPanel extends StatelessWidget {
  const _TrendPanel({required this.trend});

  final SequenceTrend trend;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final earlier = trend.sets.length > 4 ? trend.sets.length - 4 : 0;
    final ledger = trend.ledger;
    final cards = trend.cards;
    return Card(
      key: const ValueKey('trend-panel'),
      margin: const EdgeInsets.only(bottom: 14),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const UiCaps('Across your sets'),
            const SizedBox(height: 8),
            Text(
                [
                  if (earlier > 0) '$earlier earlier',
                  for (final set in trend.sets.skip(earlier))
                    '${set.date} · ${set.replays} ${set.replays == 1 ? 'replay' : 'replays'}'
                        '${set.damagePerReplay == null ? '' : ' · ${_groupedNumber(set.damagePerReplay!.round())} HP per replay'}'
                        '${set.current ? ' · this set' : ''}',
                ].join('\n'),
                key: const ValueKey('trend-sets'),
                style: muted),
            if (ledger != null)
              Column(
                key: const ValueKey('trend-ledger'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 10),
                  Text(ledger.text, style: theme.textTheme.bodySmall),
                  _TrendDamageRow(label: 'Total', damage: ledger.total),
                  for (final category in ledger.categories)
                    _TrendDamageRow(
                        key: ValueKey('trend-category-${category.key}'),
                        label: category.label,
                        damage: category),
                ],
              )
            else if (trend.sets.any((set) => !set.current))
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                    'No earlier set with HP data and at least 3 replays to compare damage with.',
                    style: muted),
              ),
            if (cards != null) ...[
              const SizedBox(height: 10),
              Text(cards.text, style: theme.textTheme.bodySmall),
              if (cards.gone.isNotEmpty)
                Column(
                  key: const ValueKey('trend-gone'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 6),
                    Text('No longer seen:', style: theme.textTheme.bodySmall),
                    for (final card in cards.gone)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(card.title),
                            Text(card.text, style: muted)
                          ],
                        ),
                      ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TrendDamageRow extends StatelessWidget {
  const _TrendDamageRow({super.key, required this.label, required this.damage});

  final String label;
  final TrendDamage damage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final delta = damage.delta;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label),
          Wrap(
            spacing: 12,
            children: [
              Text('Now ${_trendNumber(damage.now)}',
                  style: theme.textTheme.bodySmall),
              Text('Before ${_trendNumber(damage.before)}',
                  style: theme.textTheme.bodySmall),
              Text(
                  '${delta > 0 ? '+' : ''}${_trendNumber(delta == 0 ? 0 : delta)}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: delta < 0
                        ? AfterimageTheme.readyText
                        : delta > 0
                            ? AfterimageTheme.failedText
                            : null,
                  )),
            ],
          ),
        ],
      ),
    );
  }
}

class _DamageLedgerPanel extends StatelessWidget {
  const _DamageLedgerPanel(
      {required this.ledger,
      required this.player,
      required this.cards,
      required this.onCard,
      this.reference});

  final List<SequenceCard> cards;
  final ValueChanged<SequenceCard> onCard;

  final DamageLedger ledger;
  final String? player;

  /// The high-level ledger to show beside each category, when there is one.
  final DamageLedger? reference;

  @override
  Widget build(BuildContext context) {
    final name = player ?? 'You';
    final other = {
      if (reference != null)
        for (final category in reference!.categories) category.key: category
    };
    final top = [
      ...ledger.categories.map((category) => category.share),
      ...other.values.map((category) => category.share),
    ].fold<double>(0, (most, share) => share > most ? share : most);
    double scaled(double share) => top > 0 ? share / top : 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: UiPanel(
        key: const ValueKey('damage-ledger'),
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 16,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const UiCaps('Where the damage came from'),
                const UiKey(color: Ui.you, label: 'You'),
                if (reference != null)
                  UiKey(
                      color: Ui.reference,
                      label: 'High-level ${player ?? 'player'}'),
              ],
            ),
            const SizedBox(height: 8),
            Text(
                '$name lost ${_groupedNumber(ledger.totalDamage)} health over '
                '${ledger.replays} ${ledger.replays == 1 ? 'game' : 'games'}. '
                'Situations cover ${_groupedNumber(ledger.coveredByCards)} of it '
                '(${(100 * ledger.coveredByCards / ledger.totalDamage).round()}%).',
                style: Ui.small.copyWith(fontSize: 13.5)),
            const SizedBox(height: 6),
            for (final category in ledger.categories)
              Theme(
                data: Theme.of(context)
                    .copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  key: ValueKey('ledger-category-${category.key}'),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.fromLTRB(0, 0, 12, 12),
                  title: Row(children: [
                    Expanded(
                      child: Text(category.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Ui.body.copyWith(fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(width: 10),
                    UiMeter(
                        fraction: scaled(category.share),
                        color: Ui.you,
                        width: 110),
                    const SizedBox(width: 8),
                    SizedBox(
                        width: 38,
                        child: Text('${(category.share * 100).round()}%',
                            textAlign: TextAlign.right, style: Ui.figure)),
                    const SizedBox(width: 10),
                    SizedBox(
                        width: 56,
                        child: Text(_groupedNumber(category.damage),
                            textAlign: TextAlign.right, style: Ui.small)),
                    if (reference != null) ...[
                      const SizedBox(width: 18),
                      KeyedSubtree(
                        key: ValueKey('reference-category-${category.key}'),
                        child: UiMeter(
                            fraction: scaled(other[category.key]?.share ?? 0),
                            color: Ui.reference,
                            width: 110),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                          width: 38,
                          child: Text(
                              other[category.key] == null
                                  ? '0%'
                                  : '${(other[category.key]!.share * 100).round()}%',
                              textAlign: TextAlign.right,
                              style: Ui.figure)),
                    ],
                  ]),
                  children: [
                    Column(
                      key: ValueKey('ledger-starters-${category.key}'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                            Ui.times(category.events)
                                .replaceFirst('time', 'event'),
                            style: Ui.small),
                        const SizedBox(height: 4),
                        for (final starter in category.starters) ...[
                          Text(
                              '${starter.move} · ${_times(starter.events)} · '
                              '${_groupedNumber(starter.damage)} damage'
                              '${starter.counterHits > 0 ? ' · ${starter.counterHits} on counter hit' : ''}',
                              style: Ui.body),
                          for (final example in starter.examples)
                            Padding(
                              padding: const EdgeInsets.only(
                                  left: 14, top: 2, bottom: 4),
                              child: Text(
                                  'replay ${example.replay}, round ${example.round}'
                                  '${example.videoTime == null ? '' : ' at ${_ledgerTime(example.videoTime!)}'}'
                                  ' (${example.damage})',
                                  style: Ui.small),
                            ),
                        ],
                        for (final id in category.cards)
                          for (final card
                              in cards.where((card) => card.id == id))
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton(
                                key: ValueKey('ledger-card-${card.id}'),
                                onPressed: () => onCard(card),
                                child: Text(card.title),
                              ),
                            ),
                        if (category.key == 'pressing' &&
                            category.hisMoves.isNotEmpty)
                          Text(
                              '${player == null ? 'You were' : '$name was'} pressing: ${category.hisMoves.map((move) => '${move.move} x${move.events}').join(', ')}',
                              style: Ui.small),
                      ],
                    ),
                  ],
                ),
              ),
            for (final category in other.values.where((category) =>
                !ledger.categories.any((own) => own.key == category.key)))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Row(children: [
                  Expanded(
                    child: Text(category.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Ui.body.copyWith(
                            fontWeight: FontWeight.w600, color: Ui.inkMid)),
                  ),
                  const SizedBox(width: 10),
                  const UiMeter(fraction: 0, color: Ui.you, width: 110),
                  const SizedBox(width: 8),
                  const SizedBox(
                      width: 38,
                      child: Text('0%',
                          textAlign: TextAlign.right, style: Ui.figure)),
                  const SizedBox(width: 10),
                  const SizedBox(width: 56),
                  const SizedBox(width: 18),
                  KeyedSubtree(
                    key: ValueKey('reference-category-${category.key}'),
                    child: UiMeter(
                        fraction: scaled(category.share),
                        color: Ui.reference,
                        width: 110),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                      width: 38,
                      child: Text('${(category.share * 100).round()}%',
                          textAlign: TextAlign.right, style: Ui.figure)),
                  // Lines up with the expand arrow of the rows above.
                  const SizedBox(width: 40),
                ]),
              ),
          ],
        ),
      ),
    );
  }
}

class _AnswerScoreboard extends StatelessWidget {
  const _AnswerScoreboard({required this.card, this.player});

  final SequenceCard card;
  final String? player;

  @override
  Widget build(BuildContext context) {
    return UiPanel(
      key: ValueKey('answers-${card.id}'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Wrap(spacing: 16, runSpacing: 6, children: [
            UiKey(color: Ui.bad, label: 'got hit'),
            UiKey(color: Ui.warn, label: 'still under pressure'),
            UiKey(color: Ui.idle, label: 'back to neutral'),
            UiKey(color: Ui.good, label: 'won'),
          ]),
          const SizedBox(height: 10),
          const Divider(height: 1),
          for (final answer in card.answers)
            Padding(
              key: ValueKey('answer-row-${answer.text}'),
              padding: const EdgeInsets.symmetric(vertical: 7),
              // Keeps its columns and scrolls sideways in a narrow window.
              child: LayoutBuilder(
                  builder: (context, constraints) => constraints.maxWidth >= 560
                      ? _answerRow(answer)
                      : SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child:
                              SizedBox(width: 560, child: _answerRow(answer)))),
            ),
        ],
      ),
    );
  }

  Widget _answerRow(SequenceAnswer answer) => Row(children: [
        Expanded(
          child: Text(answer.text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Ui.body.copyWith(fontWeight: FontWeight.w600)),
        ),
        const SizedBox(width: 10),
        SizedBox(
            width: 64,
            child: Text(_times(answer.count),
                textAlign: TextAlign.right, style: Ui.small)),
        const SizedBox(width: 14),
        UiSplitBar(width: 120, parts: [
          (answer.gotHit, Ui.bad),
          (answer.pressure, Ui.warn),
          (answer.neutral, Ui.idle),
          (answer.won, Ui.good),
        ]),
        const SizedBox(width: 12),
        SizedBox(
          width: 110,
          child: Text(
              [
                if (answer.gotHit > 0) 'hit ${answer.gotHit}',
                if (answer.won > 0) 'won ${answer.won}',
                if (answer.gotHit == 0 && answer.won == 0) 'not hit',
              ].join(' · '),
              style: Ui.small.copyWith(color: Ui.ink)),
        ),
        SizedBox(
          width: 92,
          child: Text(answer.damage > 0 ? '${answer.damage} damage' : '',
              textAlign: TextAlign.right, style: Ui.small),
        ),
      ]);
}

class _SituationColumnGroup {
  const _SituationColumnGroup({
    required this.options,
    required this.label,
  });

  final List<SituationOption> options;
  final String label;

  bool get hasSeenOption => options.any(_situationOptionWasSeen);
}

bool _situationOptionWasSeen(SituationOption option) =>
    option.sources.any((source) => source.trim().toLowerCase() == 'seen');

List<_SituationColumnGroup> _situationColumnGroups(
  SituationMatrix matrix,
  String opponent,
) {
  final grouped = <String, List<SituationOption>>{};
  for (final option in matrix.opponentOptions) {
    final signature = jsonEncode([
      for (final row in matrix.rows)
        [
          row.cells[option.id]?.value,
          row.cells[option.id]?.winner,
          // Different "varies" distributions are different results (peer review P2).
          [
            for (final entry
                in (row.cells[option.id]?.values.entries.toList() ??
                    <MapEntry<String, int>>[])
                  ..sort((a, b) => a.key.compareTo(b.key)))
              [entry.key, entry.value],
          ],
        ],
    ]);
    (grouped[signature] ??= []).add(option);
  }
  return [
    for (final options in grouped.values)
      _SituationColumnGroup(
        options: options,
        label: _situationOptionGroupLabel(options, opponent),
      ),
  ];
}

String _situationOptionGroupLabel(
  List<SituationOption> options,
  String character,
) {
  final labels = [
    for (final option in options)
      _situationOptionLabel(option, option.id, character, markTension: false),
  ];
  if (labels.isEmpty) return '';
  if (labels.length == 1) return labels.first;
  final prefix = '$character ';
  final rest = labels.skip(1).map((label) =>
      label.startsWith(prefix) ? label.substring(prefix.length) : label);
  return '${labels.first}, ${rest.join(', ')}';
}

List<SituationMatrixCell> _situationCellsForGroup(
  SituationMatrixRow row,
  _SituationColumnGroup group,
) =>
    [
      for (final option in group.options)
        if (row.cells[option.id] case final cell?) cell,
    ];

int _situationGroupSeenCount(
  SituationMatrixRow row,
  _SituationColumnGroup group,
) =>
    group.options.where(_situationOptionWasSeen).fold(
        0, (total, option) => total + (row.cells[option.id]?.seen?.count ?? 0));

int _situationRowSeenCount(
  SituationMatrixRow row,
  List<_SituationColumnGroup> groups,
) =>
    groups.where((group) => group.hasSeenOption).fold(
        0, (total, group) => total + _situationGroupSeenCount(row, group));

SituationSummaryNote? _headline(SituationSpot spot) {
  for (final kind in ['answer', 'fast', 'mix', 'unproven', 'guess']) {
    for (final note in spot.notes) {
      if (note.kind == kind) return note;
    }
  }
  return null;
}

/// The plain reading of a card: per spot, the verdict and a who-beats-who table
/// (the player's answers down, the opponent's options across).
class _ReadSummaryView extends StatefulWidget {
  const _ReadSummaryView(
      {super.key,
      required this.summary,
      this.moves = const {},
      required this.player,
      required this.opponent,
      this.reference,
      required this.referencePlayer,
      required this.onWatch});

  final SituationSummary summary;
  final Map<String, MoveCard> moves;
  final String player;
  final String opponent;
  final CardReference? reference;
  final String referencePlayer;
  final void Function(List<String>, String, String) onWatch;

  @override
  State<_ReadSummaryView> createState() => _ReadSummaryViewState();
}

class _ReadSummaryViewState extends State<_ReadSummaryView> {
  int _spot = 0;
  bool _unseen = false;

  static String _times(int count) => count == 1 ? '1 time' : '$count times';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final spots = widget.summary.spots;
    final spot = spots[_spot.clamp(0, spots.length - 1)];
    final hidden = spot.opponentRows.where((row) => row.count <= 0).length +
        spot.playerRows.where((row) => !row.seen).length;
    return Padding(
      key: const ValueKey('read-summary'),
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (spots.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (var index = 0; index < spots.length; index++)
                    ChoiceChip(
                      key: ValueKey('spot-chip-$index'),
                      label: Text(
                          '${spots[index].title} · ${_times(spots[index].count)}'),
                      selected: index == _spot,
                      onSelected: (_) => setState(() => _spot = index),
                    ),
                  if ((widget.summary.unread?.count ?? 0) > 0)
                    Tooltip(
                        message: widget.summary.unread?.reason ?? '',
                        child: Padding(
                          padding: const EdgeInsets.only(top: 7),
                          child: UiPill(
                              key: const ValueKey('spot-unread'),
                              label:
                                  '${widget.summary.unread!.count} not read'),
                        )),
                ],
              ),
            ),
          if (spot.context case final text?)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(text, style: theme.textTheme.bodyMedium),
            ),
          if (spot.where.isNotEmpty)
            Text(
                'Where: ${spot.where.map((where) => where.replaceFirstMapped(RegExp(r'^(player|opponent)\b', caseSensitive: false), (match) => match[0]!.toLowerCase() == 'player' ? widget.player : widget.opponent)).join(' · ')}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: muted)),
          for (final note in spot.notes.where((n) => n.kind == 'route'))
            Text(note.text,
                style: theme.textTheme.bodySmall?.copyWith(color: muted)),
          if (spot.lines.isNotEmpty || spot.notes.isNotEmpty)
            _verdict(context, spot),
          if (spot.playerRows.isNotEmpty) ...[
            const SizedBox(height: 22),
            UiCaps('What ${widget.player} can do here'),
            const SizedBox(height: 10),
            UiPanel(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: OptionsTable(
                spot: spot,
                player: widget.referencePlayer,
                opponent: widget.opponent,
                moves: widget.moves,
                reference: widget.reference,
                recommended: {...?_headline(spot)?.rows},
                recommendedProven: _headline(spot)?.kind != 'unproven',
              ),
            ),
          ],
          if (spot.opponentRows.isNotEmpty && spot.playerRows.isNotEmpty) ...[
            const SizedBox(height: 22),
            const UiCaps('What beats what'),
          ],
          if (spot.opponentRows.isNotEmpty && spot.playerRows.isNotEmpty)
            _table(context, spot)
          else if (spot.playerRows.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                '${spot.player ?? 'Player'} did: ${[
                  for (final row in spot.playerRows.where((row) => row.seen))
                    '${row.name} ${row.count}'
                        '${row.hit > 0 ? ' (got hit ${row.hit})' : ''}'
                ].join(', ')}',
                style: theme.textTheme.bodyMedium,
              ),
            ),
          if (hidden > 0 && spot.opponentRows.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const ValueKey('toggle-unseen'),
                onPressed: () => setState(() => _unseen = !_unseen),
                child: Text(_unseen
                    ? 'Hide options not seen yet'
                    : 'Show options not seen yet ($hidden)'),
              ),
            ),
          if (widget.summary.note case final note?)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(note,
                  style: theme.textTheme.bodySmall?.copyWith(color: muted)),
            ),
        ],
      ),
    );
  }

  Widget _verdict(BuildContext context, SituationSpot spot) {
    final headline = _headline(spot);
    final (Color tone, IconData icon, String? label) = switch (headline?.kind) {
      'answer' || 'fast' || 'mix' => (
          Ui.good,
          Icons.check_circle_rounded,
          'Answer'
        ),
      'unproven' => (Ui.warn, Icons.science_outlined, 'On paper, not proven'),
      'guess' => (Ui.inkMid, Icons.casino_outlined, 'No single answer'),
      _ => (Ui.inkMid, Icons.info_outline_rounded, null),
    };
    const handled = {
      'answer',
      'fast',
      'mix',
      'unproven',
      'guess',
      'habit',
      'route',
      'disproved',
      'losses'
    };
    return Container(
      key: const ValueKey('spot-verdict'),
      margin: const EdgeInsets.only(top: 14),
      decoration: BoxDecoration(
        color: AfterimageTheme.panelRaised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 20, color: tone),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (label != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(label,
                        style: Ui.small.copyWith(
                            color: Ui.inkMid, fontWeight: FontWeight.w700)),
                  ),
                if (spot.notes.isEmpty)
                  for (final line in spot.lines)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(line, style: Ui.body),
                    ),
                if (headline != null)
                  Text(headline.text,
                      style: Ui.body.copyWith(
                          fontSize: 15.5, fontWeight: FontWeight.w600)),
                for (final note
                    in spot.notes.where((n) => !handled.contains(n.kind)))
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(note.text, style: Ui.small),
                  ),
                for (final note
                    in spot.notes.where((n) => n.kind == 'disproved'))
                  for (final row in note.rows)
                    Row(
                        key: ValueKey('disproved-$row|${note.versus}'),
                        children: [
                          const Icon(Icons.warning_amber_rounded,
                              size: 15, color: Ui.warn),
                          const SizedBox(width: 8),
                          Expanded(
                              child: Text(
                                  '$row lost to ${note.versus ?? 'opponent'} ${note.points.length} ${note.points.length == 1 ? 'time' : 'times'}, timing says it should win',
                                  style: Ui.small.copyWith(color: Ui.ink))),
                          TextButton(
                              style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact),
                              onPressed: () => widget.onWatch(
                                  note.points, row, note.versus ?? 'opponent'),
                              child: const Text('Watch')),
                        ]),
                for (final note in spot.notes.where((n) => n.kind == 'losses'))
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(note.text,
                        style: Ui.small.copyWith(color: Ui.inkLow)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _table(BuildContext context, SituationSpot spot) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final small = theme.textTheme.bodySmall;
    final player = spot.player ?? 'Player';
    final opponent = spot.opponent ?? 'Opponent';
    final columns = [
      for (final row in spot.opponentRows)
        if (row.count > 0 || _unseen) row
    ]..sort((a, b) => b.count.compareTo(a.count));
    final rows = [
      for (final row in spot.playerRows)
        if (row.seen ||
            _unseen ||
            (_headline(spot)?.rows.contains(row.name) ?? false))
          row
    ];

    Widget heading(SituationSummaryRow row, {required bool mine}) {
      final seen = row.count <= 0
          ? 'not seen'
          : mine && row.hit > 0
              ? '${row.count} of ${row.of} · hit ${row.hit}'
              : '${row.count} of ${row.of}';
      final move = row.moves
          .map((id) => widget.moves[id])
          .whereType<MoveCard>()
          .firstOrNull;
      if (mine) {
        return SizedBox(
            key: ValueKey('row-label-${row.name}'),
            height: 52,
            child: Row(children: [
              SizedBox(
                  width: 36,
                  height: 36,
                  child: move == null
                      ? null
                      : FittedBox(child: MoveThumb(move: move, size: 36))),
              const SizedBox(width: 10),
              Expanded(
                  child: Tooltip(
                      message: row.how,
                      child: Text(row.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              Ui.body.copyWith(fontWeight: FontWeight.w700)))),
            ]));
      }
      return Tooltip(
          message: row.how,
          child: Opacity(
            opacity: row.count > 0 ? 1 : 0.6,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Column(
                crossAxisAlignment:
                    mine ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                children: [
                  if (move != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: MoveThumb(move: move, size: 44),
                    ),
                  Text(row.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: mine ? TextAlign.start : TextAlign.center,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  Text(seen,
                      textAlign: mine ? TextAlign.start : TextAlign.center,
                      style: small?.copyWith(color: muted)),
                  LinearProgressIndicator(
                    key: ValueKey('opponent-bar-${row.name}'),
                    value: spot.count > 0
                        ? (row.count / spot.count).clamp(0.0, 1.0)
                        : 0,
                    minHeight: 3,
                  ),
                ],
              ),
            ),
          ));
    }

    Widget cell(SituationSummaryRow mine, SituationSummaryRow theirs) {
      final lost = mine.disproved[theirs.name];
      final proof = mine.proof[theirs.name];
      final seen = mine.seenVs[theirs.name];
      final (String state, IconData? icon, Color color, String tip) =
          lost != null
              ? (
                  'disproved',
                  Icons.warning_amber_rounded,
                  AfterimageTheme.blocked,
                  'Should win on timing, but lost here '
                      '${lost == 1 ? 'once' : '$lost times'}'
                )
              : mine.beats.contains(theirs.name)
                  ? (
                      'win',
                      proof == 'paper'
                          ? Icons.check_circle_outline_rounded
                          : Icons.check_circle_rounded,
                      AfterimageTheme.accentStrong,
                      '$player ${mine.name} beats $opponent ${theirs.name}'
                    )
                  : mine.losesTo.contains(theirs.name)
                      ? (
                          'lose',
                          proof == 'paper'
                              ? Icons.highlight_off_rounded
                              : Icons.cancel_rounded,
                          AfterimageTheme.failed,
                          '$player ${mine.name} loses to $opponent ${theirs.name}'
                        )
                      : ('open', null, muted, 'Not settled by the rules');
      final details = [
        if ((seen?.won ?? 0) > 0) 'won ${seen!.won}',
        if ((seen?.lost ?? 0) > 0) 'hit ${seen!.lost}',
        if ((seen?.pressure ?? 0) > 0) 'blocked ${seen!.pressure}',
        if ((seen?.neutral ?? 0) > 0) 'reset ${seen!.neutral}'
      ].join(' · ');
      return Tooltip(
        message: seen != null && seen.points.isNotEmpty
            ? 'Watch ${seen.points.length} ${seen.points.length == 1 ? 'clip' : 'clips'}'
            : mine.basis[theirs.name] ?? tip,
        child: InkWell(
            onTap: seen != null && seen.points.isNotEmpty
                ? () => widget.onWatch(seen.points, mine.name, theirs.name)
                : null,
            child: Container(
              key: ValueKey('cell-${mine.name}|${theirs.name}-$state'),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (icon != null)
                  Icon(icon,
                      key: proof == 'rule' || proof == 'paper'
                          ? ValueKey(
                              'cell-proof-${mine.name}|${theirs.name}-$proof')
                          : null,
                      size: 20,
                      color: proof == 'paper'
                          ? color.withValues(alpha: .75)
                          : color)
                else if (details.isEmpty)
                  const SizedBox(height: 20),
                if (details.isNotEmpty)
                  Text(details,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: small?.copyWith(color: muted)),
              ]),
            )),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: UiPanel(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(builder: (context, constraints) {
                final width = columns.isEmpty
                    ? 76.0
                    : ((constraints.maxWidth - 190) / columns.length)
                        .clamp(76.0, 150.0);
                final tableWidth = 190.0 + width * columns.length;
                final table = SizedBox(
                    width: tableWidth,
                    child: Table(
                      key: const ValueKey('rps-table'),
                      defaultColumnWidth: FixedColumnWidth(width),
                      columnWidths: const {0: FixedColumnWidth(190)},
                      defaultVerticalAlignment:
                          TableCellVerticalAlignment.middle,
                      border: const TableBorder(
                        horizontalInside:
                            BorderSide(color: AfterimageTheme.hairline),
                      ),
                      children: [
                        TableRow(children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                            child: Text('$player ↓   $opponent →'.toUpperCase(),
                                style: small?.copyWith(
                                    color: muted, letterSpacing: 0.6)),
                          ),
                          for (final column in columns)
                            heading(column, mine: false),
                        ]),
                        for (final row in rows)
                          TableRow(children: [
                            heading(row, mine: true),
                            for (final column in columns) cell(row, column),
                          ]),
                      ],
                    ));
                if (tableWidth <= constraints.maxWidth) {
                  return Align(alignment: Alignment.centerLeft, child: table);
                }
                return _HorizontalReadScroll(child: table);
              }),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 16,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _legend(
                        Icons.check_circle_rounded,
                        AfterimageTheme.accentStrong,
                        'proven win',
                        small,
                        muted),
                    _legend(Icons.cancel_rounded, AfterimageTheme.failed,
                        'proven loss', small, muted),
                    if (spot.playerRows.any((row) => row.proof.isNotEmpty)) ...[
                      _legend(
                          Icons.check_circle_outline_rounded,
                          AfterimageTheme.accentStrong,
                          'on paper win',
                          small,
                          muted),
                      _legend(
                          Icons.highlight_off_rounded,
                          AfterimageTheme.failed,
                          'on paper loss',
                          small,
                          muted),
                    ],
                    _legend(
                        Icons.warning_amber_rounded,
                        AfterimageTheme.blocked,
                        'should win, lost here',
                        small,
                        muted),
                    Text('empty: not settled',
                        style: small?.copyWith(color: muted)),
                  ],
                ),
              ),
            ],
          )),
    );
  }

  Widget _legend(IconData icon, Color color, String text, TextStyle? style,
          Color muted) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 5),
        Text(text, style: style?.copyWith(color: muted)),
      ]);
}

class _HorizontalReadScroll extends StatefulWidget {
  const _HorizontalReadScroll({required this.child});
  final Widget child;
  @override
  State<_HorizontalReadScroll> createState() => _HorizontalReadScrollState();
}

class _HorizontalReadScrollState extends State<_HorizontalReadScroll> {
  final controller = ScrollController();
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
      controller: controller,
      thumbVisibility: true,
      child: SingleChildScrollView(
          controller: controller,
          scrollDirection: Axis.horizontal,
          child: widget.child));
}

class _SituationReadPanel extends StatelessWidget {
  const _SituationReadPanel({
    required this.read,
    required this.player,
    required this.opponent,
  });

  final SituationRead read;
  final String? player;
  final String opponent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final matrix = read.matrix;
    final playerOptions = matrix?.playerOptions ?? read.playerOptions;
    final opponentOptions = matrix?.opponentOptions ?? read.opponentOptions;
    final columnGroups = matrix == null
        ? const <_SituationColumnGroup>[]
        : _situationColumnGroups(matrix, opponent);
    final additionalDetails = _visibleSituationAdditionalDetails(read);
    final observedOpponentOptions = _hasOpponentTurnOrWakeup(read)
        ? _observedOpponentOptionText(read, opponentOptions, opponent)
        : null;
    final fuzzyCandidateText =
        _situationFuzzyCandidateText(read, player, opponent);
    final throwSummary = _situationThrowSummary(read);
    final throwDetails = _situationThrowDetails(read, player, opponent);
    final showSeenMeteredOnly = _hasOpponentTurnOrWakeup(read);
    const mistakeKinds = [
      'knowledge',
      'execution',
      'guess',
      'unc check',
      'unclear',
    ];
    bool needsUnknownTension(SituationOption option) =>
        option.availability == 'tension unknown' ||
        (option.tensionUnknown ?? 0) > 0;
    final meterOptions = [
      for (final option in playerOptions)
        if (needsUnknownTension(option) &&
            (!showSeenMeteredOnly || _situationOptionWasSeen(option)))
          _situationOptionLabel(option, option.id, player ?? 'Player',
              markTension: false),
      for (final option in opponentOptions)
        if (needsUnknownTension(option) &&
            (!showSeenMeteredOnly || _situationOptionWasSeen(option)))
          _situationOptionLabel(option, option.id, opponent,
              markTension: false),
    ];

    return Padding(
      key: const ValueKey('situation-read'),
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _situationReadHeadline(read, player, opponent),
            key: const ValueKey('read-headline'),
            style: theme.textTheme.titleSmall?.copyWith(
              color: AfterimageTheme.accent,
              fontWeight: FontWeight.w800,
            ),
          ),
          if (read.scope != null && read.scope != read.kind)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text('Scope: ${read.scope}',
                  style: theme.textTheme.bodySmall?.copyWith(color: muted)),
            ),
          if (matrix != null) ...[
            const SizedBox(height: 5),
            Column(
              key: const ValueKey('read-rows'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final entry in _seenSituationRows(matrix, columnGroups))
                  _compactSituationMatrixRow(
                    entry.row,
                    entry.index,
                    entry.seenCount,
                    matrix,
                    player: player ?? 'Player',
                    opponent: opponent,
                    style: theme.textTheme.bodySmall,
                  ),
                if (matrix.neverWorksHere.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      'Never works here: ${_specialSituationOptions(matrix.neverWorksHere, matrix, player ?? 'Player')}',
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ),
              ],
            ),
          ],
          if (matrix == null &&
              (playerOptions.isNotEmpty || opponentOptions.isNotEmpty))
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                [
                  if (playerOptions.isNotEmpty)
                    'Options for ${player ?? 'Player'}: ${playerOptions.map((option) => _situationOptionLabel(option, option.id, player ?? 'Player')).join(', ')}',
                  if (opponentOptions.isNotEmpty)
                    'Options for $opponent: ${opponentOptions.map((option) => _situationOptionLabel(option, option.id, opponent)).join(', ')}',
                ].join('\n'),
                key: const ValueKey('read-options'),
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
          if (observedOpponentOptions != null &&
              observedOpponentOptions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                observedOpponentOptions,
                key: const ValueKey('read-opponent-options'),
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
          if (fuzzyCandidateText.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                fuzzyCandidateText,
                key: const ValueKey('read-fuzzy-candidates'),
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
          if (throwSummary.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                throwSummary,
                key: const ValueKey('read-throw-summary'),
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
          if (meterOptions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                'Tension unknown for: ${meterOptions.join(', ')}',
                key: const ValueKey('read-metered'),
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
          if (read.mistakes.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Mistakes · ${[
                for (final kind in mistakeKinds)
                  '$kind ${read.mistakes[kind]?.count ?? 0}',
                for (final entry in read.mistakes.entries)
                  if (!mistakeKinds.contains(entry.key))
                    '${entry.key} ${entry.value.count}',
              ].join(' · ')}',
              key: const ValueKey('read-mistakes'),
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
          ],
          if (matrix != null)
            ExpansionTile(
              key: const ValueKey('read-show-all'),
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              title: Text(
                'Show every option (${matrix.rows.length} ${player ?? 'Player'}, '
                '${matrix.opponentOptions.length} $opponent)',
                style: theme.textTheme.bodySmall,
              ),
              children: [
                Column(
                  key: const ValueKey('read-full-rows'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final entry in matrix.rows.asMap().entries)
                      Padding(
                        key: ValueKey('read-full-row-${entry.key}'),
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          _situationMatrixRowText(
                            entry.value,
                            matrix,
                            columnGroups: columnGroups,
                            player: player ?? 'Player',
                          ),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    if (matrix.rows.isEmpty)
                      Text(
                        'No collapsed matchup rows.',
                        style:
                            theme.textTheme.bodySmall?.copyWith(color: muted),
                      ),
                    if (read.points.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text('Spot details', style: theme.textTheme.labelMedium),
                      const SizedBox(height: 3),
                      Column(
                        key: const ValueKey('read-full-spots'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var index = 0;
                              index < read.points.length;
                              index++)
                            Padding(
                              key: ValueKey('read-full-spot-$index'),
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                _situationPointDetail(
                                  read.points[index],
                                  player: player ?? 'Player',
                                  opponent: opponent,
                                ),
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
                if (throwDetails.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      throwDetails,
                      key: const ValueKey('read-full-throws'),
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ),
                if (matrix.dominantRows.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      'Wins against every listed option: ${_specialSituationOptions(matrix.dominantRows, matrix, player ?? 'Player')}',
                      key: const ValueKey('read-dominant-rows'),
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ),
                if (matrix.note != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      matrix.note!,
                      key: const ValueKey('read-matrix-note'),
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ),
                if (additionalDetails.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      additionalDetails.join('\n'),
                      key: const ValueKey('read-additional-details'),
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ),
              ],
            )
          else if (additionalDetails.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                additionalDetails.join('\n'),
                key: const ValueKey('read-additional-details'),
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
        ],
      ),
    );
  }
}

List<({int index, SituationMatrixRow row, int seenCount})> _seenSituationRows(
  SituationMatrix matrix,
  List<_SituationColumnGroup> columnGroups,
) {
  final playerOptions = {
    for (final option in matrix.playerOptions) option.id: option,
  };
  final rows = <({int index, SituationMatrixRow row, int seenCount})>[];
  bool playerOptionWasSeen(String id) {
    final option = playerOptions[id];
    return option != null && _situationOptionWasSeen(option);
  }

  for (final entry in matrix.rows.asMap().entries) {
    if (!entry.value.options.any(playerOptionWasSeen)) {
      continue;
    }
    rows.add((
      index: entry.key,
      row: entry.value,
      seenCount: _situationRowSeenCount(entry.value, columnGroups),
    ));
  }
  rows.sort((left, right) {
    final countOrder = right.seenCount.compareTo(left.seenCount);
    return countOrder != 0 ? countOrder : left.index.compareTo(right.index);
  });
  return rows;
}

Widget _compactSituationMatrixRow(
  SituationMatrixRow row,
  int index,
  int seenCount,
  SituationMatrix matrix, {
  required String player,
  required String opponent,
  required TextStyle? style,
}) {
  final playerOptions = {
    for (final option in matrix.playerOptions) option.id: option,
  };
  final choices = _situationOptionGroupLabel(
    [
      for (final id in row.options)
        if (playerOptions[id] case final option?) option,
    ],
    player,
  );
  final wins = <String, Map<int, List<SituationOption>>>{};
  final losesTo = <String, Map<int, List<SituationOption>>>{};
  final sameFrame = <int, List<SituationOption>>{};
  final unresolved = <String, Map<int, List<SituationOption>>>{};

  for (final option in matrix.opponentOptions.where(_situationOptionWasSeen)) {
    final cell = row.cells[option.id];
    if (cell == null) continue;
    final optionSeen = cell.seen?.count ?? 0;
    if (cell.winner == 'player') {
      ((wins[cell.value] ??= <int, List<SituationOption>>{})[optionSeen] ??=
              <SituationOption>[])
          .add(option);
    } else if (cell.value == 'same frame') {
      (sameFrame[optionSeen] ??= <SituationOption>[]).add(option);
    } else if (cell.winner == 'opponent' ||
        _isLosingSituationValue(cell.value)) {
      ((losesTo[cell.value] ??= <int, List<SituationOption>>{})[optionSeen] ??=
              <SituationOption>[])
          .add(option);
    } else {
      ((unresolved[cell.value] ??=
                  <int, List<SituationOption>>{})[optionSeen] ??=
              <SituationOption>[])
          .add(option);
    }
  }

  String outcomeGroups(Map<String, Map<int, List<SituationOption>>> values) =>
      values.entries.map((entry) {
        final options = [
          for (final optionGroup in entry.value.entries)
            '${_situationOptionGroupLabel(optionGroup.value, opponent)}'
                '${optionGroup.key > 0 ? ' (seen ${optionGroup.key})' : ''}',
        ];
        return '${entry.key} vs ${options.join(', ')}';
      }).join('; ');

  String sameFrameGroups() => sameFrame.entries
      .map((entry) => '${_situationOptionGroupLabel(entry.value, opponent)}'
          '${entry.key > 0 ? ' (seen ${entry.key})' : ''}')
      .join('; ');

  return Padding(
    key: ValueKey('read-default-row-$index'),
    padding: const EdgeInsets.only(top: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
            '${choices.isEmpty ? 'Unknown option' : choices} · seen $seenCount',
            style: style),
        if (wins.isNotEmpty)
          Text('Wins vs: ${outcomeGroups(wins)}', style: style),
        if (losesTo.isNotEmpty)
          Text('Loses to: ${outcomeGroups(losesTo)}', style: style),
        if (sameFrame.isNotEmpty)
          Text('Same frame: ${sameFrameGroups()}', style: style),
        if (unresolved.isNotEmpty)
          Text('Unresolved: ${outcomeGroups(unresolved)}', style: style),
      ],
    ),
  );
}

const _situationReadKinds = <String>{
  'punish',
  "player's turn",
  "opponent's turn",
  'even',
  'mixed',
  'unclear',
};

List<String> _visibleSituationAdditionalDetails(SituationRead read) {
  if (!_situationReadKinds.contains(read.kind)) return read.additionalDetails;
  const renderedFields = {
    'active_frame',
    'active_frames',
    'guards',
    'fuzzy_candidates',
    'corner',
    'throw_range',
    'throw_range_bracket',
    'bracket',
    'fuzzy_note',
  };
  return [
    for (final detail in read.additionalDetails)
      if (!renderedFields.contains(_situationDetailKey(detail))) detail,
  ];
}

String _situationDetailKey(String detail) {
  final separator = detail.indexOf(':');
  final path = separator < 0 ? detail : detail.substring(0, separator);
  return path.split('.').last;
}

bool _hasOpponentTurnOrWakeup(SituationRead read) =>
    read.kind == "opponent's turn" ||
    read.points.any((point) =>
        point.kind == "opponent's turn" || point.raw['clock'] == 'wakeup');

String _observedOpponentOptionText(
  SituationRead read,
  List<SituationOption> options,
  String opponent,
) {
  final reactable = _reactableSituationOptions(read);
  final seen = options.where(_situationOptionWasSeen);
  return seen.map((option) {
    final label = _situationOptionLabel(
      option,
      option.id,
      opponent,
      markTension: false,
    );
    final guard = option.guard?.trim();
    final guardText = guard == null || guard.isEmpty ? 'guard unknown' : guard;
    final timings = _situationActiveFrameHistogram(option.activeFrames);
    final timingText = timings.isEmpty
        ? 'active frame unmeasured'
        : 'active at ${timings.map((timing) => '${timing.frame} (seen ${timing.count})').join(', ')}';
    return '$label: $guardText, $timingText'
        '${reactable.contains(option.id) ? ' (unc check)' : ''}';
  }).join('\n');
}

Set<String> _reactableSituationOptions(SituationRead read) {
  final matrix = _situationMap(read.raw['matrix']);
  final result = <String>{};
  for (final route in _situationMaps(matrix?['routes'])) {
    for (final timing in _situationMaps(route['timings'])) {
      if (timing['reactable'] != true) continue;
      for (final key in ['base_option', 'option']) {
        final option = timing[key];
        if (option is String && option.isNotEmpty) result.add(option);
      }
    }
  }
  return result;
}

List<({int frame, int count})> _situationActiveFrameHistogram(Object? value) {
  if (value is num && value.isFinite) {
    return [(frame: value.toInt(), count: 1)];
  }
  return [
    for (final item in value is List ? value : const [])
      if (_situationMap(item) case final entry?)
        if (_situationInteger(entry['frame']) case final frame?)
          (
            frame: frame,
            count: _situationInteger(entry['count']) ?? 1,
          ),
  ];
}

String _situationFuzzyCandidateText(
  SituationRead read,
  String? player,
  String opponent,
) {
  final matrix = _situationMap(read.raw['matrix']);
  final candidates = _situationMaps(
    matrix?['fuzzy_candidates'] ?? read.raw['fuzzy_candidates'],
  );
  return candidates.map((candidate) {
    final options = [
      for (final option in _situationMaps(candidate['options']))
        _situationFuzzyOptionText(option, player, opponent),
    ];
    final context = [
      if (_situationString(candidate['spacing']) case final spacing?) spacing,
      if (_situationCornerLabel(candidate['corner'], player, opponent)
          case final corner?)
        corner,
    ];
    final label = _situationString(candidate['label']) ?? 'Fuzzy pair';
    return '$label: ${options.join(' / ')}'
        '${context.isEmpty ? '' : ' · ${context.join(' · ')}'}';
  }).join('\n');
}

String _situationFuzzyOptionText(
  Map<String, Object?> option,
  String? player,
  String opponent,
) {
  final rawLabel = _situationString(option['option']) ?? 'Unknown option';
  final character = rawLabel.startsWith('${opponent.trim()} ')
      ? opponent
      : player ?? 'Player';
  final label = _situationNamedOption(rawLabel, character);
  final guard = _situationString(option['guard']) ?? 'guard unknown';
  final frame = _situationInteger(option['frame']);
  return '$label ($guard, ${frame == null ? 'frame unknown' : 'active at $frame'})';
}

String _situationNamedOption(String rawLabel, String character) {
  final label = rawLabel.trim();
  if (label.startsWith('${character.trim()} ')) return label;
  return '${character.trim()} $label';
}

String _situationThrowSummary(
  SituationRead read,
) {
  if (read.points.isEmpty) return '';
  final statusesBySpot = [
    for (final point in read.points) _situationThrowStatuses(point.raw),
  ];
  final inRange =
      statusesBySpot.where((statuses) => statuses.contains('in range')).length;
  if (inRange > 0) {
    return 'Throw in range at $inRange of ${read.points.length} spots';
  }
  final outOfRange = statusesBySpot
      .where((statuses) => statuses.contains('out of range'))
      .length;
  if (outOfRange > 0) {
    return 'Throw out of range at $outOfRange of ${read.points.length} spots';
  }
  final needsReachCheck = statusesBySpot
      .where((statuses) => statuses.contains('check reach'))
      .length;
  if (needsReachCheck > 0) {
    return 'Throw reach needs checking at $needsReachCheck of '
        '${read.points.length} spots';
  }
  final observed =
      statusesBySpot.where((statuses) => statuses.isNotEmpty).length;
  if (observed == 0) return '';
  return 'Throw reach unresolved at $observed of ${read.points.length} spots';
}

List<String> _situationThrowStatuses(Map<String, Object?> raw) {
  final result = <String>[];
  final throws = _situationMap(raw['throw']);
  for (final side in ['player', 'opponent']) {
    final value = _situationMap(throws?[side]);
    if (_situationString(value?['status']) case final status?) {
      result.add(status);
    }
  }
  final throwOptions = _situationMap(raw['throw_options']);
  for (final side in ['player', 'opponent']) {
    final sideOptions = _situationMap(throwOptions?[side]);
    for (final option in sideOptions?.values ?? const <Object?>[]) {
      final value = _situationMap(option);
      if (_situationString(value?['status']) case final status?) {
        result.add(status);
      }
    }
  }
  return result;
}

String _situationThrowDetails(
  SituationRead read,
  String? player,
  String opponent,
) {
  final groupedSpots = <String, int>{};
  for (final point in read.points) {
    final statuses = _situationThrowStatusLines(
      point.raw,
      player: player ?? 'Player',
      opponent: opponent,
    );
    if (statuses.isEmpty) continue;
    final context = <String>[
      if (read.kind == 'mixed')
        _situationShortKind(point.kind, player ?? 'Player', opponent),
      if (point.spacing case final spacing? when spacing.isNotEmpty) spacing,
      if (_situationCornerLabel(point.corner, player, opponent)
          case final corner?)
        corner,
    ];
    final label = '${context.join(' / ')}: '
        '${_compactSituationThrowStatuses(statuses, player ?? 'Player', opponent)}';
    groupedSpots.update(label, (count) => count + 1, ifAbsent: () => 1);
  }
  if (groupedSpots.isEmpty) return '';
  return 'Throws: ${groupedSpots.entries.map((entry) => '${entry.key}'
      '${entry.value > 1 ? ' ×${entry.value}' : ''}').join('; ')}';
}

String _compactSituationThrowStatuses(
  List<String> statuses,
  String player,
  String opponent,
) {
  if (statuses.length == 2) {
    final playerPrefix = '$player throw ';
    final opponentPrefix = '$opponent throw ';
    final playerStatuses = statuses
        .where((status) => status.startsWith(playerPrefix))
        .map((status) => status.substring(playerPrefix.length))
        .toList();
    final opponentStatuses = statuses
        .where((status) => status.startsWith(opponentPrefix))
        .map((status) => status.substring(opponentPrefix.length))
        .toList();
    final playerStatus = playerStatuses.isEmpty ? null : playerStatuses.first;
    final opponentStatus =
        opponentStatuses.isEmpty ? null : opponentStatuses.first;
    if (playerStatus != null && playerStatus == opponentStatus) {
      return '$player and $opponent throw $playerStatus';
    }
  }
  return statuses
      .map((status) => status
          .replaceFirst('$player throw ', '$player ')
          .replaceFirst('$opponent throw ', '$opponent '))
      .join('; ');
}

String _situationShortKind(String kind, String player, String opponent) =>
    switch (kind) {
      "player's turn" => '$player turn',
      "opponent's turn" => '$opponent turn',
      'mixed' => 'Mixed',
      _ => _situationKindHeadline(kind, player, opponent),
    };

List<String> _situationThrowStatusLines(
  Map<String, Object?> raw, {
  required String player,
  required String opponent,
}) {
  final result = <String>[];
  final throws = _situationMap(raw['throw']);
  for (final side in ['player', 'opponent']) {
    final value = _situationMap(throws?[side]);
    final status = _situationString(value?['status']);
    if (status != null) {
      result.add('${side == 'player' ? player : opponent} throw $status');
    }
  }
  final throwOptions = _situationMap(raw['throw_options']);
  for (final side in ['player', 'opponent']) {
    final sideOptions = _situationMap(throwOptions?[side]);
    for (final entry
        in sideOptions?.entries ?? const <MapEntry<String, Object?>>[]) {
      final value = _situationMap(entry.value);
      final status = _situationString(value?['status']);
      if (status != null) {
        final character = side == 'player' ? player : opponent;
        result.add(
          '${_situationNamedOption(entry.key, character)} $status',
        );
      }
    }
  }
  return result;
}

List<String> _situationPointContext(
  SituationRead point, {
  required String player,
  required String opponent,
}) {
  final context = <String>[];
  final clock = _situationString(point.raw['clock']);
  if (clock == 'wakeup') context.add('Wakeup');
  final kind = _situationKindHeadline(point.kind, player, opponent);
  if (kind.isNotEmpty && kind != 'Mixed situation') context.add(kind);
  if (point.spacing case final spacing? when spacing.isNotEmpty) {
    context.add(spacing);
  }
  if (_situationCornerLabel(point.corner, player, opponent)
      case final corner?) {
    context.add(corner);
  }
  return context;
}

String _situationPointDetail(
  SituationRead point, {
  required String player,
  required String opponent,
}) {
  final id = _situationString(point.raw['sequence_id']);
  final parts = <String>[
    if (id != null && id.isNotEmpty) id,
    ..._situationPointContext(point, player: player, opponent: opponent),
    ..._situationThrowEvidenceLines(
      point.raw,
      player: player,
      opponent: opponent,
    ),
  ];
  return parts.isEmpty ? 'Spot detail unavailable.' : parts.join(' · ');
}

List<String> _situationThrowEvidenceLines(
  Map<String, Object?> raw, {
  required String player,
  required String opponent,
}) {
  final result = <String>[];
  final throws = _situationMap(raw['throw']);
  for (final side in ['player', 'opponent']) {
    final value = _situationMap(throws?[side]);
    if (value != null) {
      result.add(_situationThrowEvidence(
        side == 'player' ? player : opponent,
        'throw',
        value,
      ));
    }
  }
  final throwOptions = _situationMap(raw['throw_options']);
  for (final side in ['player', 'opponent']) {
    final sideOptions = _situationMap(throwOptions?[side]);
    for (final entry
        in sideOptions?.entries ?? const <MapEntry<String, Object?>>[]) {
      final value = _situationMap(entry.value);
      if (value != null) {
        result.add(_situationThrowEvidence(
          side == 'player' ? player : opponent,
          entry.key,
          value,
        ));
      }
    }
  }
  return result;
}

String _situationThrowEvidence(
  String character,
  String option,
  Map<String, Object?> value,
) {
  final status = _situationString(value['status']) ?? 'status unknown';
  final bracket = _situationMap(value['bracket']);
  final evidence = <String>[];
  if (_situationInteger(bracket?['farthest_connect']) case final farthest?) {
    evidence.add('farthest connection distance ${_groupedNumber(farthest)}');
  }
  if (_situationInteger(bracket?['nearest_whiff']) case final nearest?) {
    evidence.add('nearest whiff distance ${_groupedNumber(nearest)}');
  }
  final connected = _situationInteger(bracket?['connected']);
  final whiffed = _situationInteger(bracket?['whiffed']);
  final unknown = _situationInteger(bracket?['unknown']);
  if (connected != null) evidence.add('$connected connected');
  if (whiffed != null) evidence.add('$whiffed whiffed');
  if (unknown != null) evidence.add('$unknown unknown');
  return '$character $option $status'
      '${evidence.isEmpty ? '' : ': ${evidence.join('; ')}'}';
}

Map<String, Object?>? _situationMap(Object? value) {
  if (value is! Map) return null;
  return {
    for (final entry in value.entries)
      if (entry.key is String) entry.key as String: entry.value,
  };
}

List<Map<String, Object?>> _situationMaps(Object? value) => value is List
    ? [
        for (final item in value)
          if (_situationMap(item) case final map?) map,
      ]
    : const [];

String? _situationString(Object? value) => value is String ? value : null;

int? _situationInteger(Object? value) =>
    value is num && value.isFinite ? value.toInt() : null;

String? _situationCornerLabel(
  Object? rawCorner,
  String? player,
  String opponent,
) {
  if (rawCorner == null) return null;
  final corner = rawCorner.toString().trim();
  if (corner.isEmpty) return null;
  return switch (corner) {
    'player cornered' => '${player ?? 'Player'} cornered',
    'opponent cornered' => '$opponent cornered',
    'none' => 'no corner',
    _ => corner,
  };
}

String _situationReadHeadline(
  SituationRead read,
  String? player,
  String opponent,
) {
  final playerName = player ?? 'Player';
  final isWakeup = read.points.isNotEmpty &&
      read.points.every((point) => point.raw['clock'] == 'wakeup');
  final label = _situationKindHeadline(read.kind, playerName, opponent);
  if (read.kind.isNotEmpty && !_situationReadKinds.contains(read.kind)) {
    return read.kind;
  }
  final corners = <String>{
    if (_situationCornerLabel(read.corner, playerName, opponent)
        case final corner?)
      corner,
    for (final point in read.points)
      if (_situationCornerLabel(point.corner, playerName, opponent)
          case final corner?)
        corner,
  };
  final cornerSuffix = corners.isEmpty ? '' : ' · ${corners.join(', ')}';
  final wakeupPrefix = isWakeup ? 'Wakeup · ' : '';
  if (read.kind == 'mixed' && read.points.isNotEmpty) {
    final kinds = <String, int>{};
    for (final point in read.points) {
      final kind = _situationKindHeadline(point.kind, playerName, opponent);
      kinds.update(kind, (count) => count + 1, ifAbsent: () => 1);
    }
    final spotKinds = kinds.entries
        .map((entry) => '${entry.key} ×${entry.value}')
        .join(' · ');
    return '$wakeupPrefix$label: $spotKinds$cornerSuffix';
  }
  if (read.adv != null && read.kind != 'even') {
    final adv = read.adv!;
    return '$wakeupPrefix$label (${adv > 0 ? '+' : ''}$adv)$cornerSuffix';
  }
  if (read.kind.isEmpty) return '${wakeupPrefix}Situation read$cornerSuffix';
  if (read.advCounts.isNotEmpty) {
    final counts = read.advCounts.map((item) =>
        '${item.adv == null ? 'unclear' : '${item.adv! > 0 ? '+' : ''}${item.adv}'} ×${item.count}');
    return '$wakeupPrefix$label (adv varies: ${counts.join(', ')})$cornerSuffix';
  }
  return '$wakeupPrefix$label$cornerSuffix';
}

String _situationKindHeadline(
  String kind,
  String player,
  String opponent,
) =>
    switch (kind) {
      "player's turn" => "$player's turn",
      "opponent's turn" => "$opponent's turn",
      'punish' => 'Punish',
      'even' => 'Even',
      'mixed' => 'Mixed situation',
      'unclear' => 'Unclear',
      _ => kind,
    };

String _situationMatrixRowText(
  SituationMatrixRow row,
  SituationMatrix matrix, {
  required List<_SituationColumnGroup> columnGroups,
  required String player,
}) {
  final playerOptions = {
    for (final option in matrix.playerOptions) option.id: option,
  };
  final choices = _situationOptionGroupLabel([
    for (final id in row.options)
      if (playerOptions[id] case final option?) option,
  ], player);
  final activeFirst = <String>[];
  final losesTo = <String>[];
  final unresolved = <String>[];
  final otherWins = <String>[];
  final sameFrame = <String>[];

  for (final group in columnGroups) {
    final cells = _situationCellsForGroup(row, group);
    if (cells.isEmpty) continue;
    final cell = cells.first;
    final seenCount = cells.fold<int>(
      0,
      (total, current) => total + (current.seen?.count ?? 0),
    );
    final values = <String, int>{};
    if (cell.value == 'varies') {
      for (final current in cells) {
        for (final entry in current.values.entries) {
          values.update(entry.key, (count) => count + entry.value,
              ifAbsent: () => entry.value);
        }
      }
    }
    final outcomes = cell.value == 'varies' && values.isNotEmpty
        ? values.entries
        : [MapEntry(cell.value, 0)];
    for (final outcome in outcomes) {
      final value = outcome.key;
      final countText = cell.value == 'varies' && outcome.value > 0
          ? ', ${outcome.value} spots'
          : '';
      final seenText = seenCount > 0 ? ', seen $seenCount' : '';
      final detail = ' ($value$countText$seenText)';
      if (value == 'same frame') {
        sameFrame.add('${group.label}$detail');
      } else if (value == 'active first' && cell.winner != 'opponent') {
        activeFirst.add('${group.label}$detail');
      } else if (cell.winner == 'opponent' ||
          (cell.winner != 'player' && _isLosingSituationValue(value))) {
        losesTo.add('${group.label}$detail');
      } else if (_isUnresolvedSituationValue(value) || cell.winner == null) {
        unresolved.add('${group.label}$detail');
      } else if (cell.winner == 'player') {
        otherWins.add('${group.label}$detail');
      } else {
        unresolved.add('${group.label}$detail');
      }
    }
  }

  final outcomes = <String>[
    if (activeFirst.isNotEmpty)
      'Active first against ${activeFirst.join(', ')}',
    if (losesTo.isNotEmpty) 'Loses to ${losesTo.join(', ')}',
    if (unresolved.isNotEmpty) 'Unresolved: ${unresolved.join(', ')}',
    if (sameFrame.isNotEmpty) 'Same frame with ${sameFrame.join(', ')}',
    if (otherWins.isNotEmpty) 'Beats by rule: ${otherWins.join(', ')}',
  ];
  return '${choices.isEmpty ? 'Unknown option' : choices} — '
      '${outcomes.isEmpty ? 'No matchup cells' : outcomes.join('; ')}';
}

bool _isUnresolvedSituationValue(String value) =>
    value == 'check reach' ||
    value == 'check anti-air' ||
    value == 'seen only' ||
    value == 'unavailable' ||
    value == 'varies';

bool _isLosingSituationValue(String value) =>
    value == 'active after' ||
    value == 'throw whiffs' ||
    value == 'gives up turn';

String _situationOptionLabel(
  SituationOption? option,
  String id,
  String character, {
  bool markTension = true,
}) {
  var label = option?.label.trim() ?? '';
  if (label.isEmpty) {
    label =
        id.startsWith('$character ') ? id.substring(character.length + 1) : id;
  }
  if (character.isNotEmpty && !label.startsWith('$character ')) {
    label = '$character $label';
  }
  if (markTension &&
      (option?.availability == 'tension unknown' ||
          (option?.tensionUnknown ?? 0) > 0)) {
    label = '$label (tension unknown)';
  }
  return label;
}

String _specialSituationOptions(
  List<Object?> values,
  SituationMatrix matrix,
  String player,
) {
  final options = {
    for (final option in matrix.playerOptions) option.id: option
  };
  final labels = <String>[];
  for (final value in values) {
    if (value is String) {
      labels.add(_situationOptionLabel(options[value], value, player));
    } else if (value is Map) {
      final json = <String, Object?>{
        for (final entry in value.entries)
          if (entry.key is String) entry.key as String: entry.value,
      };
      final rowOptions = json['options'];
      if (rowOptions is List) {
        labels.addAll(rowOptions.map((item) {
          final id = item?.toString() ?? '';
          return _situationOptionLabel(options[id], id, player);
        }));
      } else {
        final id = (json['option'] ?? json['id'] ?? json['label'])?.toString();
        if (id != null) {
          labels.add(_situationOptionLabel(options[id], id, player));
        }
      }
    } else if (value != null) {
      labels.add(value.toString());
    }
  }
  return labels.join(', ');
}
