import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/models.dart';
import '../data/sync.dart';
import '../labels.dart';
import '../theme.dart';
import '../data/lines.dart';
import '../widgets/cards.dart';
import '../widgets/line_map.dart';

enum FeedFilter { all, handoff, mine, release }

/// Akış (§03). Yaşam döngüsü olayları gruplanır; devir ve karar asla gruplanmaz.
class FeedScreen extends ConsumerWidget {
  const FeedScreen({super.key, required this.filter, required this.onFilter});
  final FeedFilter filter;
  final void Function(FeedFilter) onFilter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(relayProvider);
    final s = st.snapshot;
    if (s == null) return const Center(child: CircularProgressIndicator());
    final events = st.events.reversed.where((e) => switch (filter) {
          FeedFilter.all => true,
          FeedFilter.handoff => e.type == 'work.handoff_confirmed' || e.type.startsWith('work.consult') || e.type.startsWith('review.'),
          FeedFilter.mine => e.to == 'owner' || e.type.startsWith('owner.') || e.type.startsWith('demo.'),
          FeedFilter.release => e.type.startsWith('pr.') || e.type.startsWith('ci.') || e.type.startsWith('build.') || e.type.startsWith('beta.'),
        }).toList();

    final rows = <Widget>[];
    var i = 0;
    while (i < events.length) {
      if (events[i].lifecycle) {
        final group = <RelayEvent>[];
        while (i < events.length && events[i].lifecycle) {
          group.add(events[i++]);
        }
        rows.add(group.length == 1 ? EventCard(event: group.first, snapshot: s, dense: true) : _LifecycleGroup(group, s));
      } else {
        rows.add(EventCard(event: events[i++], snapshot: s, onEvidence: (r) => _evidence(context, s, r, st.events)));
      }
    }

    return CustomScrollView(slivers: [
      SliverToBoxAdapter(child: ProjectHeader(state: st, title: 'Olay akışı')),
      SliverToBoxAdapter(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: RS.lg),
          child: Row(children: [
            for (final (f, label) in [
              (FeedFilter.all, 'Tümü'),
              (FeedFilter.handoff, 'Devir'),
              (FeedFilter.mine, 'Senden beklenen'),
              (FeedFilter.release, 'Yayın'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: RS.sm),
                child: ChoiceChip(
                  label: Text(label),
                  selected: filter == f,
                  onSelected: (_) => onFilter(f),
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                ),
              ),
          ]),
        ),
      ),
      if (filter == FeedFilter.mine) ...[
        for (final d in s.decisions.where((d) => d.status != 'applied'))
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(RS.lg, RS.md, RS.lg, 0),
              child: DecisionCard(
                decision: d,
                canDecide: s.role == 'owner',
                pending: st.pendingDecision == d.id,
                onChoose: (o) async {
                  final msg = await ref.read(relayProvider.notifier).respondDecision(d, o);
                  if (msg != null && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
                  }
                },
              ),
            ),
          ),
        if (s.readyDemo != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(RS.lg, RS.md, RS.lg, 0),
              child: DemoCard(demo: s.readyDemo!, snapshot: s),
            ),
          ),
      ],
      if (rows.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(RS.xl),
              child: Text(
                filter == FeedFilter.mine ? 'Senden beklenen bir şey yok.' : 'Bu filtrede olay yok. Beklenen sinyal: GitHub, Claude köprüsü ya da CI manifesti.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: RC.textMuted),
              ),
            ),
          ),
        )
      else
        SliverList.separated(
          itemCount: rows.length,
          itemBuilder: (_, i) => rows[i],
          separatorBuilder: (_, _) => const Divider(height: 1, indent: RS.lg, endIndent: RS.lg),
        ),
      const SliverToBoxAdapter(child: SizedBox(height: RS.xl)),
    ]);
  }

  void _evidence(BuildContext context, Snapshot s, String ref, List<RelayEvent> all) {
    // Kaynak bağlantısı aynı işin ayrıntısına götürür (§03): haritadan da listeden de aynı kanıt.
    final ev = s.evidence[ref];
    showModalBottomSheet<void>(
      context: context,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(RS.lg, 0, RS.lg, RS.lg),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(ev?.label ?? ref, style: Theme.of(c).textTheme.titleLarge),
            const SizedBox(height: RS.sm),
            Text('Tür: ${ev?.kind ?? 'bilinmiyor'}'),
            if (ev?.url != null) SelectableText(ev!.url!, style: const TextStyle(color: RC.mint)),
            const SizedBox(height: RS.md),
            Text('Bu kanıta bağlı olaylar', style: Theme.of(c).textTheme.titleSmall),
            for (final e in all.where((e) => e.evidenceRef == ref))
              Text('${hhmm(e.occurredAt)} · ${verb(e.type)}', style: const TextStyle(color: RC.textMuted)),
          ]),
        ),
      ),
    );
  }
}

class _LifecycleGroup extends StatelessWidget {
  const _LifecycleGroup(this.group, this.s);
  final List<RelayEvent> group;
  final Snapshot s;
  @override
  Widget build(BuildContext context) => Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: RS.lg),
          leading: const Icon(Icons.layers_outlined, color: RC.textMuted, size: 18),
          title: Text('${group.length} teknik kayıt',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: RC.textMuted)),
          subtitle: Text('${hhmm(group.last.occurredAt)}–${hhmm(group.first.occurredAt)}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: RC.textMuted)),
          children: [for (final e in group) EventCard(event: e, snapshot: s, dense: true)],
        ),
      );
}

/// İşler (yasin 2026-12-04): önce hat haritası — her iş bir hat, beş sabit durak. Sprint panosu olan
/// projede Sprint ve Backlog kardeş sekme olarak kalır (§03); olmayan projede boş sekme gösterilmez.
class WorksScreen extends ConsumerStatefulWidget {
  const WorksScreen({super.key});
  @override
  ConsumerState<WorksScreen> createState() => _WorksScreenState();
}

class _WorksScreenState extends ConsumerState<WorksScreen> with SingleTickerProviderStateMixin {
  // Tek saat bütün hatların nabzını sürer; Hareketi Azalt'ta durur (son kare sabit).
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    RM.of(context).reduce ? _pulse.stop() : _pulse.repeat();
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(relayProvider);
    final s = st.snapshot;
    if (s == null) return const Center(child: CircularProgressIndicator());
    final lines = LinesView(snapshot: s, events: st.events, pulse: _pulse);
    if (s.workItems.isEmpty && s.sprint == null) {
      return ListView(padding: const EdgeInsets.only(bottom: RS.xl), children: [ProjectHeader(state: st, title: 'İşler'), lines]);
    }
    return DefaultTabController(
      length: 3,
      child: NestedScrollView(
        headerSliverBuilder: (_, _) => [
          SliverToBoxAdapter(child: ProjectHeader(state: st, title: 'İşler')),
          const SliverToBoxAdapter(child: TabBar(tabs: [Tab(text: 'Hatlar'), Tab(text: 'Sprint'), Tab(text: 'Backlog')])),
        ],
        body: TabBarView(children: [
          ListView(padding: const EdgeInsets.only(bottom: RS.xl), children: [lines]),
          _SprintTab(s),
          _BacklogTab(s),
        ]),
      ),
    );
  }
}

/// Özet cümlesi + durak başlığı + hatlar. Pano ve ofis de aynı bileşeni kullanır: tek görsel dil.
class LinesView extends StatelessWidget {
  const LinesView({super.key, required this.snapshot, required this.events, required this.pulse, this.limit});
  final Snapshot snapshot;
  final List<RelayEvent> events;
  final Animation<double> pulse;
  final int? limit;

  @override
  Widget build(BuildContext context) {
    final all = workLinesOf(snapshot);
    final shown = limit == null ? all : all.take(limit!).toList();
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(RS.lg, RS.sm, RS.lg, RS.md),
        child: Semantics(liveRegion: true, child: Text(linesSummary(all), style: t.titleMedium?.copyWith(color: RC.text))),
      ),
      if (shown.isNotEmpty) const LineStopsHeader(),
      for (final (i, l) in shown.indexed) ...[
        if (i > 0) const Divider(height: 1, indent: RS.lg, endIndent: RS.lg),
        LineTile(line: l, pulse: pulse, onTap: () => showLineSheet(context, snapshot, l, events, pulse)),
      ],
    ]);
  }
}

class _SprintTab extends StatelessWidget {
  const _SprintTab(this.s);
  final Snapshot s;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final sp = s.sprint;
    if (sp == null) {
      return Center(child: Text('Aktif sprint yok.', style: t.bodyMedium?.copyWith(color: RC.textMuted)));
    }
    final items = s.workItems.where((w) => w.inSprint).toList();
    final done = items.where((w) => w.status == 'accepted').length;
    final planned = sp.planned ?? items.length;
    int count(String st) => items.where((w) => w.status == st).length;
    return ListView(padding: const EdgeInsets.all(RS.lg), children: [
      Text(sp.goal, style: t.titleLarge?.copyWith(color: RC.text, fontWeight: FontWeight.w600)),
      Text('${sp.label} · ${dayMonth(sp.startsOn)} – ${dayMonth(sp.endsOn)}', style: t.bodyMedium?.copyWith(color: RC.textMuted)),
      const SizedBox(height: RS.lg),
      // Adet ve sade çubuk; yüzde/ETA/trend yok (§03 Görsel sunum kuralı).
      Semantics(
        label: '$done / $planned planlanan iş tamamlandı',
        excludeSemantics: true,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('$done/$planned planlanan iş tamamlandı', style: t.titleMedium?.copyWith(color: RC.text)),
          const SizedBox(height: RS.sm),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: planned == 0 ? 0 : done / planned,
              minHeight: 8,
              color: RC.mint,
              backgroundColor: RC.inkLine,
            ),
          ),
        ]),
      ),
      const SizedBox(height: RS.lg),
      Wrap(spacing: RS.lg, runSpacing: RS.sm, children: [
        for (final st in ['review', 'blocked', 'in_progress'])
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(workLook(st).icon, size: 18, color: workLook(st).color),
            const SizedBox(width: RS.xs),
            Flexible(child: Text('${workLook(st).label}: ${count(st)}', style: t.bodyMedium?.copyWith(color: RC.text))),
          ]),
      ]),
      if (sp.history.length > 1) ...[
        const SizedBox(height: RS.lg),
        Semantics(header: true, child: Text('Kapsam değişikliği', style: t.titleSmall?.copyWith(color: RC.text))),
        for (final h in sp.history)
          Padding(
            padding: const EdgeInsets.only(top: RS.xs),
            child: Text('${h.at == null ? '' : dayMonth(h.at!)} · ${h.planned} iş · ${h.reason}',
                style: t.bodySmall?.copyWith(color: RC.textMuted)),
          ),
      ],
    ]);
  }
}

class _BacklogTab extends StatelessWidget {
  const _BacklogTab(this.s);
  final Snapshot s;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    const order = ['blocked', 'review', 'in_progress', 'planned', 'backlog', 'accepted'];
    return ListView(padding: const EdgeInsets.only(bottom: RS.xl), children: [
      for (final st in order)
        if (s.workItems.any((w) => w.status == st)) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(RS.lg, RS.lg, RS.lg, RS.xs),
            child: Semantics(
              header: true,
              child: Row(children: [
                Icon(workLook(st).icon, size: 18, color: workLook(st).color),
                const SizedBox(width: RS.xs),
                Expanded(child: Text(workLook(st).label, style: t.titleSmall?.copyWith(color: RC.text))),
              ]),
            ),
          ),
          for (final w in s.workItems.where((w) => w.status == st))
            ListTile(
              minTileHeight: RS.minTouch,
              leading: Text('P${w.priority}', style: t.labelLarge?.copyWith(color: w.priority == 1 ? RC.amber : RC.textMuted)),
              title: Text(w.title),
              subtitle: Text([
                w.holder != null ? s.actorName(w.holder) : w.assignee != null ? s.actorName(w.assignee) : 'Atanmadı',
                if (w.size != null) 'Boyut ${w.size}',
                if (w.dependsOn.isNotEmpty) 'Bekliyor: ${w.dependsOn.map((d) => s.workItems.where((x) => x.id == d).firstOrNull?.title ?? d).join(', ')}',
              ].join(' · ')),
            ),
        ],
    ]);
  }
}

class ReleasesScreen extends ConsumerWidget {
  const ReleasesScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(relayProvider);
    final s = st.snapshot;
    if (s == null) return const Center(child: CircularProgressIndicator());
    return ListView(padding: const EdgeInsets.only(bottom: RS.xl), children: [
      ProjectHeader(state: st, title: 'Yayınlar'),
      if (s.readyDemo != null)
        Padding(padding: const EdgeInsets.fromLTRB(RS.lg, 0, RS.lg, RS.md), child: DemoCard(demo: s.readyDemo!, snapshot: s)),
      if (s.releases.isEmpty)
        Padding(
          padding: const EdgeInsets.all(RS.xl),
          child: Text('Henüz yayın zinciri yok. Beklenen sinyal: birleştirilen PR ve CI koşusu.',
              textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: RC.textMuted)),
        ),
      for (final r in s.releases)
        Padding(padding: const EdgeInsets.fromLTRB(RS.lg, 0, RS.lg, RS.md), child: ReleaseChainView(chain: r)),
    ]);
  }
}
