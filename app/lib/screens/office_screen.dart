import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/models.dart';
import '../data/sync.dart';
import '../labels.dart';
import '../theme.dart';
import '../widgets/cards.dart';
import '../widgets/office_stage.dart';

/// Ofis: bir proje, bir aktif rota (§03). Hareket yalnız kaynağı olan anlamlı olaydan.
class OfficeScreen extends ConsumerStatefulWidget {
  const OfficeScreen({super.key, required this.onOpenFeed, required this.onOpenDecision});
  final VoidCallback onOpenFeed, onOpenDecision;
  @override
  ConsumerState<OfficeScreen> createState() => _OfficeScreenState();
}

class _OfficeScreenState extends ConsumerState<OfficeScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _walk = AnimationController(vsync: this)..addListener(() => setState(() {}));
  List<RelayEvent> _queue = const [];
  int _index = 0;
  bool _replaying = false, _paused = false, _arrived = false;
  double _speed = 1;
  Timer? _gap;

  @override
  void dispose() {
    _gap?.cancel();
    _walk.dispose();
    super.dispose();
  }

  void _startReplay(List<RelayEvent> missed) {
    setState(() {
      _queue = missed;
      _index = 0;
      _replaying = true;
      _paused = false;
    });
    _play();
  }

  Future<void> _play() async {
    if (!_replaying || _index >= _queue.length) return _finish();
    final s = ref.read(relayProvider).snapshot!;
    final e = _queue[_index];
    _announce(s, e);
    setState(() => _arrived = false);
    final from = seatOf(s, e.from);
    final to = targetOf(s, e);
    final rm = RM.of(context);
    final dist = from == null || to == null ? 0.0 : (from - to).distance;
    _walk.duration = Duration(milliseconds: (rm.walk(dist).inMilliseconds / _speed).round());
    if (_walk.duration! > Duration.zero) {
      await _walk.forward(from: 0).orCancel.catchError((_) {});
    } else {
      _walk.value = 1;
    }
    if (!mounted || _paused || !_replaying) return;
    setState(() => _arrived = true);
    // Hareket tamamlandı: görüldü sayılır. Yarım kalan hareket sayılmaz, bir sonraki açılışta yeniden sunulur (§08).
    ref.read(relayProvider.notifier).markViewed(e.seq);
    // Hareketi Azalt açıkken yürüme yok; metin okunsun diye kısa durak.
    final hold = rm.reduce ? const Duration(milliseconds: 1600) : const Duration(milliseconds: 700);
    _gap = Timer(Duration(milliseconds: (hold.inMilliseconds / _speed).round()), () {
      if (!mounted || _paused) return;
      _index++;
      _play();
    });
  }

  void _announce(Snapshot s, RelayEvent e) {
    // Ekran okuyucu her kareyi değil, anlamlı olayı bir kez okur (§04).
    final who = [s.actorName(e.from), if (e.to != null) s.actorName(e.to)].join(' → ');
    SemanticsService.sendAnnouncement(View.of(context), '${hhmm(e.occurredAt)} ${verb(e.type)}, $who', TextDirection.ltr);
  }

  void _togglePause() {
    setState(() => _paused = !_paused);
    if (_paused) {
      _walk.stop();
      _gap?.cancel();
    } else if (_arrived) {
      _index++;
      _play();
    } else {
      _play();
    }
  }

  void _step(int delta) {
    _gap?.cancel();
    _walk.stop();
    setState(() {
      _index = (_index + delta).clamp(0, _queue.length - 1);
      _paused = false;
    });
    _play();
  }

  void _finish() {
    _gap?.cancel();
    _walk.stop();
    setState(() {
      _replaying = false;
      _queue = const [];
    });
  }

  void _skipToLatest() {
    ref.read(relayProvider.notifier).skipToLatest();
    _finish();
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(relayProvider);
    final s = st.snapshot;
    final t = Theme.of(context).textTheme;
    if (s == null) return _EmptyOrLoading(state: st);
    final missed = st.missed;
    final current = _replaying && _index < _queue.length ? _queue[_index] : null;
    final move = current == null ? null : StageMove(event: current, progress: _walk.value, arrived: _arrived);
    final lastMeaningful = st.events.reversed.where((e) => e.meaningful).firstOrNull;
    final bigText = MediaQuery.textScalerOf(context).scale(1) > 1.5;
    final decision = s.openDecision;

    return CustomScrollView(slivers: [
      SliverToBoxAdapter(child: ProjectHeader(state: st, title: 'Takım ofisi')),
      if (decision != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(RS.lg, 0, RS.lg, RS.sm),
            child: Semantics(
              button: true,
              label: 'Karar gerekiyor: ${decision.question}',
              excludeSemantics: true,
              child: Material(
                color: RC.amber,
                borderRadius: BorderRadius.circular(RS.radius),
                child: InkWell(
                  borderRadius: BorderRadius.circular(RS.radius),
                  onTap: widget.onOpenDecision,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: RS.minTouch),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: RS.md, vertical: RS.sm),
                      child: Row(children: [
                        const Icon(Icons.gavel_rounded, color: RC.onAccent, size: 20),
                        const SizedBox(width: RS.sm),
                        Expanded(
                          child: Text('Karar gerekiyor · ${decision.question}',
                              style: t.titleSmall?.copyWith(color: RC.onAccent, fontWeight: FontWeight.w600)),
                        ),
                        const Icon(Icons.chevron_right_rounded, color: RC.onAccent),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: RS.lg),
          child: Semantics(
            label: 'Ofis haritası. ${s.actors.length} kişi. Masaya dokununca ayrıntı açılır.',
            child: Center(
              child: ConstrainedBox(
                // Büyük yazıda harita küçülür, liste korunur (kılavuz s.3 "Sahne ne kadar büyük?").
                constraints: BoxConstraints(maxWidth: bigText ? 300 : 520),
                child: OfficeStage(
                  snapshot: s,
                  move: move,
                  onActorTap: (a) => showAgentSheet(context, s, a, st.events),
                ),
              ),
            ),
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(RS.lg, RS.md, RS.lg, RS.sm),
          child: _replaying
              ? _ReplayTray(
                  snapshot: s,
                  event: current,
                  position: '${math.min(_index + 1, _queue.length)}/${_queue.length}',
                  paused: _paused,
                  speed: _speed,
                  onPause: _togglePause,
                  onPrev: _index > 0 ? () => _step(-1) : null,
                  onNext: _index < _queue.length - 1 ? () => _step(1) : null,
                  onSpeed: () => setState(() => _speed = _speed == 1 ? 2 : 1),
                  onLatest: _skipToLatest,
                )
              : _LastEvent(
                  snapshot: s,
                  event: lastMeaningful,
                  missed: missed.length,
                  onReplay: () => _startReplay(missed),
                  onFeed: widget.onOpenFeed,
                ),
        ),
      ),
      if (bigText || MediaQuery.accessibleNavigationOf(context))
        SliverList.list(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(RS.lg, RS.md, RS.lg, RS.xs),
            child: Semantics(header: true, child: Text('Masalar', style: t.titleMedium?.copyWith(color: RC.text))),
          ),
          for (final a in s.actors)
            ListTile(
              minTileHeight: RS.minTouch,
              leading: a.waiting != null
                  ? const Icon(Icons.front_hand_outlined, color: RC.amber)
                  : Icon(agentLook((s.agentStates[a.key] ?? AgentState.unknown).state).icon,
                      color: agentLook((s.agentStates[a.key] ?? AgentState.unknown).state).color),
              title: Text(a.name),
              subtitle: Text([
                ?a.waitingLabel,
                a.note ?? '${roleTr(a.role)} · ${agentLook((s.agentStates[a.key] ?? AgentState.unknown).state).label}',
              ].join(' · ')),
              onTap: () => showAgentSheet(context, s, a, st.events),
            ),
        ]),
      const SliverToBoxAdapter(child: SizedBox(height: RS.xl)),
    ]);
  }
}

class _LastEvent extends StatelessWidget {
  const _LastEvent({required this.snapshot, required this.event, required this.missed, required this.onReplay, required this.onFeed});
  final Snapshot snapshot;
  final RelayEvent? event;
  final int missed;
  final VoidCallback onReplay, onFeed;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final e = event;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (missed > 0)
        Row(children: [
          const Icon(Icons.fiber_new_outlined, size: 18, color: RC.mint),
          const SizedBox(width: RS.xs),
          Expanded(child: Text('$missed yeni olay', style: t.labelLarge?.copyWith(color: RC.mint))),
        ]),
      if (e != null) ...[
        const SizedBox(height: RS.xs),
        Text(
          [snapshot.actorName(e.from), if (e.to != null) snapshot.actorName(e.to)].join(' → '),
          style: t.titleMedium?.copyWith(color: RC.text, fontWeight: FontWeight.w600),
        ),
        Text('${verb(e.type)} · ${hhmm(e.occurredAt)}', style: t.bodyMedium?.copyWith(color: RC.textMuted)),
      ] else
        Text('Henüz anlamlı olay yok. İlk devir ya da danışma geldiğinde burada görünür.',
            style: t.bodyMedium?.copyWith(color: RC.textMuted)),
      const SizedBox(height: RS.md),
      // Tek ana eylem (§03 390×844).
      missed > 0
          ? FilledButton.icon(onPressed: onReplay, icon: const Icon(Icons.play_arrow_rounded), label: const Text('Kaçırdıklarını izle'))
          : OutlinedButton.icon(onPressed: onFeed, icon: const Icon(Icons.view_list_rounded), label: const Text('Akışı aç')),
    ]);
  }
}

/// Replay: 1×/2×, duraklat, önceki/sonraki, en yeniye dön (§04 Tempo). Saatler korunur.
class _ReplayTray extends StatelessWidget {
  const _ReplayTray({
    required this.snapshot,
    required this.event,
    required this.position,
    required this.paused,
    required this.speed,
    required this.onPause,
    required this.onPrev,
    required this.onNext,
    required this.onSpeed,
    required this.onLatest,
  });
  final Snapshot snapshot;
  final RelayEvent? event;
  final String position;
  final bool paused;
  final double speed;
  final VoidCallback onPause, onSpeed, onLatest;
  final VoidCallback? onPrev, onNext;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final e = event;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(RS.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Kaçırdıkların · $position', style: t.labelMedium?.copyWith(color: RC.textMuted)),
          if (e != null) EventCard(event: e, snapshot: snapshot, dense: true),
          Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
            IconButton(onPressed: onPrev, tooltip: 'Önceki', icon: const Icon(Icons.skip_previous_rounded)),
            IconButton(
              onPressed: onPause,
              tooltip: paused ? 'Sürdür' : 'Duraklat',
              icon: Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
            ),
            IconButton(onPressed: onNext, tooltip: 'Sonraki', icon: const Icon(Icons.skip_next_rounded)),
            TextButton(onPressed: onSpeed, child: Text(speed == 1 ? '1×' : '2×', semanticsLabel: 'Hız ${speed == 1 ? 'bir' : 'iki'} kat')),
            TextButton(onPressed: onLatest, child: const Text('En yeniye dön')),
          ]),
        ]),
      ),
    );
  }
}

class _EmptyOrLoading extends StatelessWidget {
  const _EmptyOrLoading({required this.state});
  final RelayState state;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final (IconData i, String title, String body) = switch (state.freshness) {
      Freshness.unauthorized => (Icons.lock_outline_rounded, 'Bağlantı izni bitti', 'Projeye erişimin kalktı ya da oturum süresi doldu. Yeniden bağlan.'),
      Freshness.offline => (Icons.cloud_off_rounded, 'Çevrimdışı', 'Sunucuya ulaşılamadı ve cihazda kayıt yok. Bağlantı gelince otomatik denenir.'),
      _ => (Icons.hourglass_empty_rounded, 'Bağlanıyor', 'Proje durumu getiriliyor.'),
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(RS.xl),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(i, size: 40, color: RC.textMuted),
          const SizedBox(height: RS.md),
          Text(title, style: t.titleLarge?.copyWith(color: RC.text)),
          const SizedBox(height: RS.xs),
          Text(body, textAlign: TextAlign.center, style: t.bodyMedium?.copyWith(color: RC.textMuted)),
        ]),
      ),
    );
  }
}
