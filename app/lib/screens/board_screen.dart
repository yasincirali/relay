import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/connection.dart';
import '../data/lines.dart';
import '../data/models.dart';
import '../data/sync.dart';
import '../data/source.dart';
import '../labels.dart';
import '../theme.dart';
import '../widgets/connect_sheet.dart';
import '../widgets/desk_light.dart';
import '../widgets/project_menu.dart';
import '../widgets/office_stage.dart';

/// Pano satırı: proje özeti + o projenin sunucu anlık görüntüsü (alınamadıysa null).
typedef BoardEntry = ({String id, String name, Snapshot? snap});

/// Projeler arası sprint panosu (yasin 2026-12-03): hangi uygulamada hangi ajan hangi işte,
/// ne push'landı, TestFlight'ta ne denenebilir. Karar kaydı: sunucuya yeni uç eklenmedi; her projenin
/// mevcut snapshot'ı okunur ve yalnız sayılır. İkinci reducer yok, durum yorumlanmaz.
final boardProvider = FutureProvider<List<BoardEntry>>((ref) async {
  final c = ref.watch(connectionProvider);
  if (c == null || c.demo) {
    // Örnek veride tek proje: ofisin kullandığı kaynağın aynısı.
    final s = await ref.watch(sourceProvider).snapshot();
    return [(id: s.projectId, name: s.projectName, snap: s)];
  }
  final projects = [for (final p in await RelayApi(c.baseUrl, c.token).projects()) if (!p.hidden) p];
  return Future.wait(
    projects.map((p) async {
      try {
        return (
          id: p.id,
          name: p.name,
          snap: await ApiSource(c.baseUrl, p.id, c.token).snapshot(),
        );
      } catch (_) {
        return (id: p.id, name: p.name, snap: null);
      }
    }),
  );
});

/// Sayımlar tek yerde: kart ve üst şerit aynı tanımı kullanır.
/// Şu an üzerinde çalışılıyor mu (yasin 2026-12-06: "aktif üstünde çalışılan uygulamaları görebilmeliyim").
/// Kanıt: çalışan/bekleyen ajan, son 20 dk'da bir araç sinyali ya da açık karar. Sinyal yoksa "sakin".
List<Actor> workingActors(Snapshot s, DateTime now) => [
      for (final a in s.actors)
        if (a.role != 'owner' &&
            (a.waiting != null ||
                s.agentStates[a.key]?.state == 'active' ||
                (a.activityAt != null && now.difference(a.activityAt!) < const Duration(minutes: 20))))
          a,
    ];

bool isWorkedOn(Snapshot? s, DateTime now) => s != null && (workingActors(s, now).isNotEmpty || s.openDecision != null);

/// Projenin son hareketi: en yeni ajan sinyali ya da olay.
DateTime? lastMove(Snapshot? s) => s == null
    ? null
    : [?s.lastVerifiedAt, for (final a in s.actors) ?a.activityAt].fold<DateTime?>(null, (m, t) => m == null || t.isAfter(m) ? t : m);

class BoardCounts {
  BoardCounts(Snapshot s)
    : working = s.agentStates.values.where((a) => a.state == 'active').length,
      decisions = s.decisions.where((d) => d.status == 'open').length,
      waiting = s.actors.where((a) => a.waiting != null).length,
      awaitingMerge = mergeWaiting(s).length,
      // Push'landı = PR'ı olan, henüz teste hazır olmayan zincir. CI başarısı teste hazır değildir.
      pushed = s.releases.where((r) => r.pr != null && !r.readyForTest).length,
      testFlight = s.releases.where((r) => r.readyForTest).length,
      byStatus = {
        for (final w in s.workItems.where((w) => w.inSprint)) w.status: 0,
      } {
    for (final w in s.workItems.where((w) => w.inSprint)) {
      byStatus[w.status] = byStatus[w.status]! + 1;
    }
  }
  final int working, decisions, waiting, awaitingMerge, pushed, testFlight;
  final Map<String, int> byStatus;
}

class BoardScreen extends ConsumerWidget {
  const BoardScreen({super.key, required this.onOpenProject, required this.onOpenDecision});
  final void Function(String projectId) onOpenProject;

  /// Hangi projeden gelirse gelsin açık karar panonun en üstünde; dokununca o projenin kararı.
  final void Function(String projectId) onOpenDecision;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final board = ref.watch(boardProvider);
    return RefreshIndicator(
      onRefresh: () => ref.refresh(boardProvider.future),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(RS.lg, RS.lg, RS.lg, RS.xl),
        children: [
          Row(children: [
            Expanded(
              child: Text(
                'Sprint panosu',
                style: t.headlineMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            // Pano artık açılış ekranı: örnek veri burada da açıkça etiketlenir, gerçek sanılmasın.
            if (ref.watch(connectionProvider)?.demo ?? true)
              Semantics(
                label: 'Örnek veri gösteriliyor',
                excludeSemantics: true,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: RS.sm, vertical: 2),
                  decoration: BoxDecoration(border: Border.all(color: RC.lavender), borderRadius: BorderRadius.circular(6)),
                  child: Text('Örnek veri', style: t.labelSmall?.copyWith(color: RC.lavender)),
                ),
              ),
            // Bağlama gizli menüde değil, açılış ekranında (yasin 2026-12-04: "ux olarak kolaylık sunmalıyız").
            if (ref.watch(apiProvider) != null)
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(minimumSize: const Size(RS.minTouch, RS.minTouch)),
                icon: const Icon(Icons.link_rounded),
                label: const Text('Bağla'),
                onPressed: () => showConnectSheet(context),
              ),
          ]),
          const SizedBox(height: RS.xs),
          Text(
            'Tüm uygulamalarda ajanlar, işler ve test edilebilir build\'ler.',
            style: t.bodyMedium?.copyWith(color: RC.textMuted),
          ),
          // Proje ekle/kaldır/gizle Pano'nun kendisinde, etiketli (yasin 2026-12-05): menüde bulunmuyordu.
          if (ref.watch(apiProvider) != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.tune_rounded),
                label: const Text('Projeleri düzenle: ekle, gizle, kaldır'),
                onPressed: () async {
                  await showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const BoardProjectsSheet());
                  ref.invalidate(boardProvider);
                },
              ),
            ),
          const SizedBox(height: RS.lg),
          const PendingClientsBanner(),
          ...board.when(
            loading: () => [
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(RS.xl),
                  child: CircularProgressIndicator(),
                ),
              ),
            ],
            error: (e, _) => [
              Text(
                'Projeler alınamadı. Bağlantını ve anahtarını kontrol et.',
                style: t.bodyLarge?.copyWith(color: RC.textMuted),
              ),
            ],
            data: (list) {
              final counts = [
                for (final e in list)
                  if (e.snap != null) BoardCounts(e.snap!),
              ];
              int sum(int Function(BoardCounts) f) =>
                  counts.fold(0, (a, c) => a + f(c));
              final now = DateTime.now();
              final active = [for (final e in list) if (isWorkedOn(e.snap, now)) e]
                ..sort((a, b) => (lastMove(b.snap) ?? DateTime(0)).compareTo(lastMove(a.snap) ?? DateTime(0)));
              final quiet = [for (final e in list) if (!isWorkedOn(e.snap, now)) e];
              final merges = [
                for (final e in list)
                  for (final (l, since) in e.snap == null ? const <(WorkLine, DateTime?)>[] : mergeWaiting(e.snap!)) (e, l, since)
              ]..sort((x, y) => (x.$3 ?? DateTime(9999)).compareTo(y.$3 ?? DateTime(9999)));
              return [
                for (final e in list)
                  if (e.snap?.openDecision case final d?) ...[
                    _DecisionStrip(project: e.name, question: d.question, onTap: () => onOpenDecision(e.id)),
                    const SizedBox(height: RS.sm),
                  ],
                // Bekleyen thread'ler karar şeridiyle aynı dilde, en üstte (tur 1, 2026-12-05): en değerli sinyal.
                // En uzun bekleyen en üstte (tur 3).
                for (final (e, a) in [
                  for (final e in list)
                    for (final a in e.snap?.actors.where((a) => a.waiting != null) ?? const <Actor>[]) (e, a)
                ]..sort((x, y) => (x.$2.activityAt ?? DateTime(9999)).compareTo(y.$2.activityAt ?? DateTime(9999)))) ...[
                    _DecisionStrip(
                      project: e.name,
                      title: '${a.name} ${a.waitingLong}',
                      question: a.note ?? (a.activity['target'] as String?) ?? 'Cevabı thread\'in kendisinde verirsin.',
                      onTap: () => onOpenProject(e.id),
                    ),
                    const SizedBox(height: RS.sm),
                  ],
                // Ajan bitirdi, CI yeşil, birleştirme senin elinde (tur 16, 2026-12-08): "benden ne bekliyor"un üçüncü yüzü.
                // En uzun bekleyen üstte, projeler arası (tur 19): eskiyen PR çakışma riski taşır. Süresi bilinmeyen en altta.
                // En fazla 3 şerit (tur 22): gece birikmiş PR'lar Pano'yu itmesin; kalanı tek satırda sayılır.
                for (final (e, l, since) in merges.take(3)) ...[
                    _DecisionStrip(project: e.name, title: ['birleştirmeni bekliyor', if (since != null) ago(since, now)].join(' · '), question: '${l.subtitle} · ${l.title}', onTap: () => onOpenProject(e.id)),
                    const SizedBox(height: RS.sm),
                  ],
                if (merges.length > 3) ...[
                  Text('ve ${merges.length - 3} PR daha birleştirmeni bekliyor', style: t.bodyMedium?.copyWith(color: RC.textMuted)),
                  const SizedBox(height: RS.sm),
                ],
                Wrap(
                  spacing: RS.sm,
                  runSpacing: RS.sm,
                  children: [
                    _Stat(
                      Icons.front_hand_outlined,
                      '${sum((c) => c.decisions + c.waiting + c.awaitingMerge)} seni bekliyor',
                      RC.amber,
                    ),
                    _Stat(
                      Icons.apps_rounded,
                      '${active.length} uygulamada çalışılıyor',
                      RC.mint,
                    ),
                    _Stat(
                      Icons.play_circle_outline_rounded,
                      '${sum((c) => c.working)} ajan çalışıyor',
                      RC.mint,
                    ),
                    _Stat(
                      Icons.merge_rounded,
                      '${list.fold(0, (n, e) => n + (e.snap == null ? 0 : mergedToday(e.snap!, now).length))} PR bugün birleşti',
                      RC.lavender,
                    ),
                    _Stat(
                      Icons.call_split_rounded,
                      '${sum((c) => c.pushed)} push\'landı',
                      RC.lavender,
                    ),
                    _Stat(
                      Icons.phone_iphone_rounded,
                      '${sum((c) => c.testFlight)} TestFlight\'ta',
                      RC.mint,
                    ),
                  ],
                ),
                const SizedBox(height: RS.lg),
                // Üzerinde çalışılan uygulamalar tam kartla, en son hareket eden üstte; sakin olanlar tek satırda altta.
                for (final e in active) ...[
                  _ProjectCard(entry: e, onOpen: () => onOpenProject(e.id)),
                  const SizedBox(height: RS.md),
                ],
                if (active.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: RS.md),
                    child: Text('Şu an üzerinde çalışılan uygulama yok. Bir thread araç kullanınca burada görünür.',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: RC.textMuted)),
                  ),
                if (quiet.isNotEmpty) ...[
                  Text('Sakin', style: Theme.of(context).textTheme.titleSmall),
                  for (final e in quiet)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      minTileHeight: 48,
                      leading: const Icon(Icons.bedtime_outlined, color: RC.textMuted),
                      title: Text(e.name),
                      subtitle: Text(e.snap == null ? 'Durumu alınamadı' : 'Son hareket ${ago(lastMove(e.snap), now)}'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => onOpenProject(e.id),
                    ),
                ],
              ];
            },
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.icon, this.label, this.color);
  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: RS.minTouch),
    padding: const EdgeInsets.symmetric(horizontal: RS.md),
    decoration: BoxDecoration(
      color: RC.inkRaised,
      borderRadius: BorderRadius.circular(RS.radius),
      border: Border.all(color: RC.inkLine),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: RS.sm),
        Flexible(
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelLarge
                ?.copyWith(color: RC.text),
          ),
        ),
      ],
    ),
  );
}

/// Kehribar karar şeridi: ikon + proje + soru, rengin tek başına anlam taşımadığı satır.
class _DecisionStrip extends StatelessWidget {
  const _DecisionStrip({required this.project, required this.question, required this.onTap, this.title = 'karar bekliyor'});
  final String project, question, title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      label: '$project, $title: $question',
      excludeSemantics: true,
      child: Material(
        color: RC.amber,
        borderRadius: BorderRadius.circular(RS.radius),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(RS.radius),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: RS.minTouch),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: RS.md, vertical: RS.sm),
              child: Row(children: [
                const Icon(Icons.front_hand_outlined, color: RC.ink),
                const SizedBox(width: RS.sm),
                Expanded(
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(text: '$project · $title\n', style: const TextStyle(fontWeight: FontWeight.w600)),
                      TextSpan(text: question),
                    ]),
                    style: t.bodyMedium?.copyWith(color: RC.ink),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, color: RC.ink),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProjectCard extends StatelessWidget {
  const _ProjectCard({required this.entry, required this.onOpen});
  final BoardEntry entry;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final s = entry.snap;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(RS.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    [
                      entry.name,
                      if (s?.sprintLabel != null) s!.sprintLabel!,
                    ].join(' · '),
                    style: t.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                TextButton.icon(
                  onPressed: onOpen,
                  icon: const Icon(Icons.apartment_outlined),
                  label: const Text('Ofise git'),
                ),
              ],
            ),
            if (s == null)
              Text(
                'Bu projenin durumu alınamadı.',
                style: t.bodyMedium?.copyWith(color: RC.textMuted),
              )
            else ...[
              if (s.sprint?.goal case final g? when g.isNotEmpty)
                Text(g, style: t.bodyMedium?.copyWith(color: RC.textMuted)),
              const SizedBox(height: RS.md),
              // Mini ofis: aynı sahne, aynı kanıt kuralı. Masaya dokunmak o projenin ofisine götürür.
              OfficeStage(snapshot: s, onActorTap: (_) => onOpen()),
              const SizedBox(height: RS.md),
              _Flow(BoardCounts(s)),
              if (mergedToday(s, DateTime.now()) case final done when done.isNotEmpty) ...[
                const SizedBox(height: RS.sm),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Icon(Icons.check_circle_outline_rounded, size: 20, color: RC.mint),
                  const SizedBox(width: RS.sm),
                  Expanded(
                    child: Text('Bugün biten: ${done.take(3).join(', ')}${done.length > 3 ? ' ve ${done.length - 3} PR daha' : ''}',
                        style: t.bodyMedium),
                  ),
                ]),
              ],
              const SizedBox(height: RS.md),
              Text('Ajanlar', style: t.titleSmall),
              for (final a in s.actors.where((a) => a.role != 'owner'))
                _AgentRow(snap: s, actor: a),
              ..._testable(context, s),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _testable(BuildContext context, Snapshot s) {
    final t = Theme.of(context).textTheme;
    final ready = s.releases.where((r) => r.readyForTest).toList();
    final demos = s.demos
        .where((d) => d.status != 'withdrawn')
        .take(3)
        .toList();
    if (ready.isEmpty && demos.isEmpty) return const [];
    return [
      const SizedBox(height: RS.md),
      Text('TestFlight\'ta dene', style: t.titleSmall),
      for (final r in ready)
        ListTile(
          contentPadding: EdgeInsets.zero,
          minTileHeight: RS.minTouch,
          leading: const Icon(Icons.phone_iphone_rounded, color: RC.mint),
          title: Text('Sürüm ${r.version ?? '?'} (${r.build ?? '?'})'),
          subtitle: Text(
            r.appleVerified
                ? 'Apple ile doğrulandı · ${r.groupName ?? 'test grubu'}'
                : 'CI beyanı, Apple ile doğrulanmadı',
          ),
        ),
      for (final d in demos)
        ListTile(
          contentPadding: EdgeInsets.zero,
          minTileHeight: RS.minTouch,
          leading: const Icon(Icons.auto_awesome_outlined, color: RC.lavender),
          title: Text(
            d.whatChanged,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: d.testSteps.isEmpty
              ? null
              : Text(d.testSteps, maxLines: 3, overflow: TextOverflow.ellipsis),
        ),
    ];
  }
}

/// Akış sütunları: sayı + ikon + etiket. Sıra iş akışının kendisi.
class _Flow extends StatelessWidget {
  const _Flow(this.c);
  final BoardCounts c;

  @override
  Widget build(BuildContext context) {
    final cells = <(String, IconData, Color, int)>[
      (
        'Yürütülüyor',
        Icons.play_circle_outline_rounded,
        RC.mint,
        c.byStatus['in_progress'] ?? 0,
      ),
      (
        'İncelemede',
        Icons.rate_review_outlined,
        RC.lavender,
        c.byStatus['review'] ?? 0,
      ),
      ('Push\'landı', Icons.call_split_rounded, RC.lavender, c.pushed),
      ('TestFlight\'ta', Icons.phone_iphone_rounded, RC.mint, c.testFlight),
      ('Blokeli', Icons.block_rounded, RC.danger, c.byStatus['blocked'] ?? 0),
    ];
    final t = Theme.of(context).textTheme;
    // Dar ekranda 3, genişte 5 sütun; hücreler satırı doldurur, boşluk kalmaz.
    return LayoutBuilder(
      builder: (context, box) {
        final perRow = box.maxWidth >= 520 ? 5 : 3;
        final cellW = (box.maxWidth - RS.sm * (perRow - 1)) / perRow;
        return Wrap(
          spacing: RS.sm,
          runSpacing: RS.sm,
          children: [
            for (final (label, icon, color, n) in cells)
              Semantics(
                label: '$label: $n',
                excludeSemantics: true,
                child: Container(
                  width: cellW,
                  padding: const EdgeInsets.all(RS.sm),
                  decoration: BoxDecoration(
                    color: RC.ink,
                    borderRadius: BorderRadius.circular(RS.sm),
                    border: Border.all(color: RC.inkLine),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            icon,
                            size: 16,
                            color: n > 0 ? color : RC.textMuted,
                          ),
                          const SizedBox(width: RS.xs),
                          Text(
                            '$n',
                            style: t.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.labelMedium?.copyWith(color: RC.textMuted),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _AgentRow extends StatelessWidget {
  const _AgentRow({required this.snap, required this.actor});
  final Snapshot snap;
  final Actor actor;

  @override
  Widget build(BuildContext context) {
    final st = snap.agentStates[actor.key] ?? AgentState.unknown;
    final look = agentLook(st.state);
    WorkItem? work;
    for (final w in snap.workItems) {
      if (w.id == st.workItemId) work = w;
    }
    final phase = work == null ? null : workLook(work.status).label;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      minTileHeight: RS.minTouch,
      // Panoda masa ekranı durağan: hareket ofiste, burada tarama hızı önemli.
      leading: SizedBox(
        width: 44,
        height: 40,
        child: ExcludeSemantics(
          child: CustomPaint(
            painter: MiniScreenPainter(poseFor(st.state)),
          ),
        ),
      ),
      title: Text('${actor.name} · ${roleTr(actor.role)}'),
      subtitle: Row(
        children: [
          Icon(look.icon, size: 14, color: look.color),
          const SizedBox(width: RS.xs),
          Flexible(
            child: Text(
              [look.label, if (work != null) work.title, ?phase].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
