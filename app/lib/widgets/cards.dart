import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/connection.dart';
import '../data/models.dart';
import '../data/sync.dart';
import '../labels.dart';
import '../theme.dart';
import 'project_menu.dart';

/// Üst şerit: proje, son güvenilir kaydın saati, bağlantı durumu (§03 390×844).
class ProjectHeader extends StatelessWidget {
  const ProjectHeader({super.key, required this.state, required this.title});
  final RelayState state;
  final String title;

  @override
  Widget build(BuildContext context) {
    final s = state.snapshot;
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(RS.lg, RS.sm, RS.lg, RS.sm),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: RS.sm, runSpacing: RS.xs, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Semantics(
            button: true,
            label: 'Proje: ${s?.projectName ?? 'yükleniyor'}. Proje değiştir',
            excludeSemantics: true,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _projects(context),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: RS.minTouch),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(
                    child: Text(
                      [s?.projectName.toUpperCase() ?? '…', if (s?.sprintLabel != null) s!.sprintLabel!].join('  /  '),
                      style: t.labelLarge?.copyWith(color: RC.textMuted, letterSpacing: 0.4),
                    ),
                  ),
                  const Icon(Icons.expand_more_rounded, color: RC.textMuted, size: 20),
                ]),
              ),
            ),
          ),
          FreshnessBadge(state: state),
          if (state.isDemo)
            Semantics(
              label: 'Örnek veri gösteriliyor',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: RS.sm, vertical: 2),
                decoration: BoxDecoration(border: Border.all(color: RC.lavender), borderRadius: BorderRadius.circular(6)),
                child: Text('Örnek veri', style: t.labelSmall?.copyWith(color: RC.lavender)),
              ),
            ),
        ]),
        Text(title, style: t.headlineSmall?.copyWith(color: RC.text, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  void _projects(BuildContext context) => showProjectMenu(context);
}

class FreshnessBadge extends StatelessWidget {
  const FreshnessBadge({super.key, required this.state});
  final RelayState state;

  @override
  Widget build(BuildContext context) {
    final at = state.snapshot?.lastVerifiedAt;
    final now = DateTime.now();
    final (IconData icon, String label, Color color) = switch (state.freshness) {
      Freshness.loading => (Icons.hourglass_empty_rounded, 'Bağlanıyor', RC.textMuted),
      Freshness.updating => (Icons.sync_rounded, 'Güncelleniyor', RC.textMuted),
      Freshness.live => (Icons.verified_outlined, 'Son doğrulama ${ago(at, now)}', RC.mint),
      Freshness.offline => (Icons.cloud_off_rounded, 'Çevrimdışı · son senkron ${ago(state.lastSyncAt, now)}', RC.amber),
      Freshness.unauthorized => (Icons.lock_outline_rounded, 'Bağlantı izni bitti', RC.danger),
    };
    return Semantics(
      label: label,
      excludeSemantics: true,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: RS.xs),
        Flexible(child: Text(label, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: color))),
      ]),
    );
  }
}

/// Akış satırı: Zaman · açık fiil · gönderen → alıcı + roller · görev · kaynak (§03 Akış).
/// İkon yüklenmese de tek başına okunur (Ek A).
class EventCard extends StatelessWidget {
  const EventCard({super.key, required this.event, required this.snapshot, this.onEvidence, this.dense = false});
  final RelayEvent event;
  final Snapshot snapshot;
  final void Function(String ref)? onEvidence;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final look = eventLook(event);
    final from = event.from == null ? null : snapshot.actor(event.from);
    final to = event.to == null ? null : snapshot.actor(event.to);
    String who(String? key, Actor? a) => key == null ? '' : a == null ? snapshot.actorName(key) : '${a.name} (${roleTr(a.role)})';
    final actors = [if (event.from != null) who(event.from, from), if (event.to != null) who(event.to, to)].join(' → ');
    final work = event.workItemId == null ? null : snapshot.workItems.where((w) => w.id == event.workItemId).firstOrNull;
    final ev = event.evidenceRef == null ? null : snapshot.evidence[event.evidenceRef];
    final summary = event.metadata['summary'] as String?;

    return Semantics(
      container: true,
      label: '${hhmm(event.occurredAt)}, ${verb(event.type)}${actors.isEmpty ? '' : ', $actors'}'
          '${work == null ? '' : ', iş: ${work.title}'}${ev == null ? '' : ', kaynak: ${ev.label}'}'
          '${event.late ? ', geç ulaştı' : ''}',
      child: ExcludeSemantics(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: RS.lg, vertical: dense ? RS.xs : RS.sm),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 52,
              child: Text(hhmm(event.occurredAt), style: t.labelLarge?.copyWith(color: RC.textMuted, fontFeatures: const [FontFeature.tabularFigures()])),
            ),
            Padding(padding: const EdgeInsets.only(top: 2, right: RS.sm), child: Icon(look.icon, size: 18, color: look.color)),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(verb(event.type), style: t.titleSmall?.copyWith(color: RC.text, fontWeight: FontWeight.w600)),
                if (actors.isNotEmpty) Text(actors, style: t.bodyMedium?.copyWith(color: RC.text)),
                if (work != null) Text(work.title, style: t.bodySmall?.copyWith(color: RC.textMuted)),
                // Ajan özeti güvenilmeyen içerik: düz metin, bağlantı ya da komut değil (§09).
                if (summary != null && !dense) Text('“$summary”', style: t.bodySmall?.copyWith(color: RC.textMuted, fontStyle: FontStyle.italic)),
                Wrap(spacing: RS.xs, runSpacing: RS.xs, children: [
                  if (ev != null)
                    ActionChip(
                      avatar: const Icon(Icons.link_rounded, size: 16),
                      label: Text(ev.label),
                      visualDensity: VisualDensity.compact,
                      onPressed: onEvidence == null ? null : () => onEvidence!(ev.ref),
                    ),
                  if (event.late) const _Tag('Geç ulaştı', Icons.schedule_rounded),
                  if (event.manuallyMatched) const _Tag('Elle eşlendi', Icons.link_rounded),
                  if (event.verified && !dense) const _Tag('Doğrulandı', Icons.verified_outlined),
                ]),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.label, this.icon);
  final String label;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: RC.textMuted),
          const SizedBox(width: 2),
          Flexible(child: Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: RC.textMuted))),
        ]),
      );
}

/// Karar kartı: soru + öneri + etki + bekleyen adım + dayanak, iki görünür eylem (§03).
/// Kaydedildi, iletildi, uygulandı ayrı gösterilir.
class DecisionCard extends StatelessWidget {
  const DecisionCard({super.key, required this.decision, required this.canDecide, required this.pending, required this.onChoose});
  final Decision decision;
  final bool canDecide, pending;
  final void Function(String optionId) onChoose;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final look = decisionLook(decision.status);
    final chosen = decision.options.where((o) => o.id == decision.chosen).firstOrNull;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(RS.radius),
        side: BorderSide(color: decision.isOpen ? RC.amber : RC.inkLine, width: decision.isOpen ? 1.5 : 1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(RS.lg),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(look.icon, size: 18, color: look.color),
            const SizedBox(width: RS.xs),
            Expanded(child: Text(decision.isOpen ? 'Karar gerekiyor' : look.label, style: t.labelLarge?.copyWith(color: look.color))),
          ]),
          const SizedBox(height: RS.sm),
          Semantics(header: true, child: Text(decision.question, style: t.titleLarge?.copyWith(color: RC.text, fontWeight: FontWeight.w600))),
          const SizedBox(height: RS.xs),
          Text('Ekip önerisi: ${decision.recommendation}', style: t.bodyMedium?.copyWith(color: RC.text)),
          if (decision.impact != null) _line(t, Icons.timelapse_rounded, decision.impact!),
          if (decision.pendingStep != null) _line(t, Icons.hourglass_bottom_rounded, 'Bekleyen adım: ${decision.pendingStep}'),
          if (decision.basis != null) _line(t, Icons.description_outlined, 'Kaynak: ${decision.basis}'),
          const SizedBox(height: RS.md),
          if (decision.isOpen)
            LayoutBuilder(builder: (context, c) {
              final buttons = [
                for (final (i, o) in decision.options.indexed)
                  i == 0
                      ? FilledButton(
                          style: FilledButton.styleFrom(backgroundColor: RC.amber, foregroundColor: RC.onAccent),
                          onPressed: canDecide && !pending ? () => _choose(o.id) : null,
                          child: Text(o.label, textAlign: TextAlign.center),
                        )
                      : OutlinedButton(
                          onPressed: canDecide && !pending ? () => _choose(o.id) : null,
                          child: Text(o.label, textAlign: TextAlign.center),
                        ),
              ];
              // Dar ekran ya da büyük yazı: düğmeler alt alta, metin kısalmaz.
              final stack = c.maxWidth < 340 || MediaQuery.textScalerOf(context).scale(1) > 1.3;
              return stack
                  ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      for (final b in buttons) Padding(padding: const EdgeInsets.only(bottom: RS.sm), child: b),
                    ])
                  : Row(children: [
                      for (final (i, b) in buttons.indexed) ...[if (i > 0) const SizedBox(width: RS.sm), Expanded(child: b)],
                    ]);
            })
          else
            _progress(t, chosen?.label),
          if (decision.isOpen && !canDecide)
            Padding(
              padding: const EdgeInsets.only(top: RS.xs),
              child: Text('Bu kararı iş sahibi verir.', style: t.bodySmall?.copyWith(color: RC.textMuted)),
            ),
        ]),
      ),
    );
  }

  void _choose(String id) {
    HapticFeedback.mediumImpact();
    onChoose(id);
  }

  Widget _line(TextTheme t, IconData i, String s) => Padding(
        padding: const EdgeInsets.only(top: RS.xs),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(i, size: 16, color: RC.textMuted),
          const SizedBox(width: RS.xs),
          Expanded(child: Text(s, style: t.bodySmall?.copyWith(color: RC.textMuted))),
        ]),
      );

  /// Üç adım ayrı: kaydedildi → iletildi → uygulandı. İş akışı tüketmedikçe "uygulandı" yanmaz.
  Widget _progress(TextTheme t, String? chosen) {
    const steps = ['recorded', 'forwarded', 'applied'];
    final reached = steps.indexOf(decision.status);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (chosen != null) Text('Seçimin: $chosen', style: t.bodyMedium?.copyWith(color: RC.text, fontWeight: FontWeight.w600)),
      const SizedBox(height: RS.xs),
      for (final (i, s) in steps.indexed)
        Row(children: [
          Icon(i <= reached ? Icons.check_circle_rounded : Icons.radio_button_unchecked, size: 16, color: i <= reached ? RC.mint : RC.textMuted),
          const SizedBox(width: RS.xs),
          Expanded(
            child: Text(decisionLook(s).label + (i <= reached ? '' : ' (bekliyor)'),
                style: t.bodySmall?.copyWith(color: i <= reached ? RC.text : RC.textMuted)),
          ),
        ]),
    ]);
  }
}

/// Demo kartı: ne değişti / 30 sn test / build ve grup / PR. Kabul yayına izin vermez (§03).
class DemoCard extends StatelessWidget {
  const DemoCard({super.key, required this.demo, required this.snapshot, this.onAccept, this.onRevise});
  final Demo demo;
  final Snapshot snapshot;
  final VoidCallback? onAccept, onRevise;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final release = snapshot.releases.firstOrNull;
    final buildLine = release != null && release.readyForTest
        ? '${release.version} (${release.build}) · ${release.groupName ?? 'test grubu'} hazır'
        : 'Build henüz teste hazır değil';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(RS.lg),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.co_present_outlined, size: 18, color: RC.mint),
            const SizedBox(width: RS.xs),
            Expanded(
              child: Text(demo.status == 'ready' ? 'Demo hazır' : demo.status == 'accepted' ? 'Demo kabul edildi' : 'Revizyon istendi',
                  style: t.labelLarge?.copyWith(color: RC.mint)),
            ),
          ]),
          const SizedBox(height: RS.sm),
          Text('Ne değişti', style: t.labelMedium?.copyWith(color: RC.textMuted)),
          Text(demo.whatChanged, style: t.bodyMedium?.copyWith(color: RC.text)),
          const SizedBox(height: RS.sm),
          Text('30 sn test', style: t.labelMedium?.copyWith(color: RC.textMuted)),
          Text(demo.testSteps, style: t.bodyMedium?.copyWith(color: RC.text)),
          const SizedBox(height: RS.sm),
          Row(children: [
            Icon(release?.readyForTest == true ? Icons.verified_outlined : Icons.hourglass_empty_rounded, size: 16, color: RC.textMuted),
            const SizedBox(width: RS.xs),
            Expanded(child: Text(buildLine, style: t.bodySmall?.copyWith(color: RC.textMuted))),
          ]),
          if (demo.prRef != null) Text(snapshot.evidence[demo.prRef]?.label ?? demo.prRef!, style: t.bodySmall?.copyWith(color: RC.textMuted)),
          if (demo.status == 'ready' && onAccept != null) ...[
            const SizedBox(height: RS.md),
            Wrap(spacing: RS.sm, runSpacing: RS.sm, children: [
              FilledButton(onPressed: onAccept, child: const Text('Kabul et')),
              OutlinedButton(onPressed: onRevise, child: const Text('Revizyon iste')),
            ]),
            const SizedBox(height: RS.xs),
            Text('Kabul, yayına izin vermez.', style: t.bodySmall?.copyWith(color: RC.textMuted)),
          ],
        ]),
      ),
    );
  }
}

/// PR → merge commit → CI → Apple build → test grubu (§03 Yayınlar). Her halka kendi ekseniyle.
class ReleaseChainView extends StatelessWidget {
  const ReleaseChainView({super.key, required this.chain});
  final ReleaseChain chain;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = chain;
    final steps = <(String, Look, String?)>[
      ('PR', c.pr == null ? const Look('Bağlı PR yok', Icons.link_off_rounded, RC.textMuted) : const Look('Birleştirildi', Icons.merge_rounded, RC.mint),
          c.pr?.replaceFirst('pr:', '#')),
      ('Commit', const Look('Merge commit', Icons.commit_rounded, RC.text), c.sha.substring(0, c.sha.length.clamp(0, 7))),
      ('CI', switch (c.ci) {
        'success' => const Look('CI başarılı', Icons.check_circle_outline_rounded, RC.mint),
        'failure' => const Look('CI hatalı', Icons.error_outline_rounded, RC.danger),
        'running' => const Look('CI çalışıyor', Icons.autorenew_rounded, RC.text),
        'queued' => const Look('CI sırada', Icons.schedule_rounded, RC.text),
        _ => const Look('CI bilinmiyor', Icons.help_outline_rounded, RC.textMuted),
      }, c.ciRunId == null ? null : 'koşu ${c.ciRunId}'),
      ('Apple', switch (c.apple) {
        'uploaded' => const Look('CI yükledi', Icons.upload_rounded, RC.text),
        'processing' => const Look('Apple işliyor', Icons.hourglass_top_rounded, RC.amber),
        'valid' => const Look('Apple geçerli', Icons.check_circle_outline_rounded, RC.mint),
        'failed' => const Look('Apple hatalı', Icons.error_outline_rounded, RC.danger),
        _ => const Look('Build yok', Icons.remove_circle_outline_rounded, RC.textMuted),
      }, [
        if (c.build != null) '${c.version ?? ''} (${c.build})',
        // Apple'ın kendi sözü mü, CI'ın beyanı mı: ikisi zinciri ilerletir ama aynı kanıt değildir (§06).
        if (c.apple != 'none') c.appleVerified ? 'Apple API ile doğrulandı' : 'CI beyanı, Apple ile doğrulanmadı',
      ].join(' · ')),
      ('Grup', switch (c.group) {
        'ready' when c.groupExternal && c.betaReview != 'approved' => const Look('Dış test onayı bekliyor', Icons.hourglass_top_rounded, RC.amber),
        'ready' => Look('${c.groupName ?? 'İç Test'} grubuna hazır', Icons.groups_outlined, RC.mint),
        'waiting' => const Look('Grup bekliyor', Icons.hourglass_top_rounded, RC.amber),
        _ => const Look('Grup bilinmiyor', Icons.help_outline_rounded, RC.textMuted),
      }, null),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(RS.lg),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(c.readyForTest ? Icons.verified_outlined : Icons.pending_outlined, color: c.readyForTest ? RC.mint : RC.textMuted, size: 18),
            const SizedBox(width: RS.xs),
            Expanded(
              child: Text(c.readyForTest ? 'Teste hazır' : 'Teste hazır değil',
                  style: t.titleSmall?.copyWith(color: c.readyForTest ? RC.mint : RC.text, fontWeight: FontWeight.w600)),
            ),
          ]),
          const SizedBox(height: RS.sm),
          for (final (i, s) in steps.indexed)
            Semantics(
              label: '${s.$1}: ${s.$2.label}${s.$3 == null ? '' : ', ${s.$3}'}',
              excludeSemantics: true,
              child: IntrinsicHeight(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  SizedBox(
                    width: 24,
                    child: Column(children: [
                      Icon(s.$2.icon, size: 18, color: s.$2.color),
                      if (i < steps.length - 1) Expanded(child: Container(width: 2, color: RC.inkLine)),
                    ]),
                  ),
                  const SizedBox(width: RS.sm),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: RS.md),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(s.$2.label, style: t.bodyMedium?.copyWith(color: RC.text)),
                        Text([s.$1, if (s.$3 != null) s.$3!].join(' · '), style: t.bodySmall?.copyWith(color: RC.textMuted)),
                      ]),
                    ),
                  ),
                ]),
              ),
            ),
          // Grup hazırlığı kişinin davetli olduğu anlamına gelmez (§03).
          if (c.group == 'ready')
            Text('Grup hazır olması, cihazının ya da davetinin uygun olduğu anlamına gelmez.',
                style: t.bodySmall?.copyWith(color: RC.textMuted)),
        ]),
      ),
    );
  }
}

/// Ajan detay sheet'i: rol, son doğrulanmış durum, bağlı görev, son sinyal, kanıt (§03 Ofis).
void showAgentSheet(BuildContext context, Snapshot s, Actor a, List<RelayEvent> events) {
  final st = s.agentStates[a.key] ?? AgentState.unknown;
  final look = agentLook(st.state);
  final wiId = st.workItemId ?? s.workItems.where((w) => w.holder == a.key).firstOrNull?.id;
  final wi = s.workItems.where((w) => w.id == wiId).firstOrNull;
  final last = events.reversed.where((e) => e.from == a.key || e.to == a.key).firstOrNull;
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    sheetAnimationStyle: AnimationStyle(duration: RM.of(context).sheet),
    builder: (c) {
      final t = Theme.of(c).textTheme;
      return SafeArea(
        child: SingleChildScrollView(
          // Not alanı açılınca klavye sayfayı örtmesin.
          padding: EdgeInsets.fromLTRB(RS.lg, 0, RS.lg, RS.lg + MediaQuery.viewInsetsOf(c).bottom),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Semantics(header: true, child: Text(a.name, style: t.headlineSmall?.copyWith(color: RC.text))),
            Text(roleTr(a.role), style: t.bodyMedium?.copyWith(color: RC.textMuted)),
            const SizedBox(height: RS.md),
            _row(t, look.icon, look.color, 'Son doğrulanmış durum', look.label),
            _row(t, Icons.assignment_outlined, RC.textMuted, 'Bağlı görev', wi?.title ?? 'Bağlı görev yok'),
            _row(t, Icons.sensors_rounded, RC.textMuted, 'Son sinyal',
                st.lastSignalAt == null ? 'Bilinmiyor' : '${hhmm(st.lastSignalAt!)} · ${last == null ? '' : verb(last.type)}'),
            if (last?.evidenceRef != null)
              _row(t, Icons.link_rounded, RC.textMuted, 'Kanıt', s.evidence[last!.evidenceRef]?.label ?? last.evidenceRef!),
            // Canlı iş: thread'in kendi notu, son aracı ve son commit'i (konuşma metni gelmez).
            if (a.waitingLabel != null) _row(t, Icons.front_hand_outlined, RC.amber, 'Senden', "Thread ${a.waitingLabel}. Cevabı thread'in kendisinde verirsin."),
            if (a.note != null) _row(t, Icons.chat_bubble_outline_rounded, RC.mint, 'Şu an', a.note!),
            if (a.activity['tool'] != null)
              _row(t, Icons.build_outlined, RC.textMuted, 'Son adım',
                  [a.activity['tool'], a.activity['target'], if (a.activityAt != null) hhmm(a.activityAt!)].whereType<String>().join(' · ')),
            if (a.activity['commit'] != null) _row(t, Icons.commit_rounded, RC.textMuted, 'Son commit', a.activity['commit'] as String),
            if (a.role == 'agent' && s.role == 'owner') NoteComposer(project: s.projectId, actor: a),
          ]),
        ),
      );
    },
  );
}

Widget _row(TextTheme t, IconData i, Color c, String k, String v) => Padding(
      padding: const EdgeInsets.only(bottom: RS.md),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(i, color: c, size: 20),
        const SizedBox(width: RS.sm),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(k, style: t.labelMedium?.copyWith(color: RC.textMuted)),
            Text(v, style: t.bodyLarge?.copyWith(color: RC.text)),
          ]),
        ),
      ]),
    );


/// Thread'e araya girme (yasin 2026-12-04): not kuyruğa girer, thread sıradaki adımında okur.
/// Thread'i yarıda kesmez; "iletildi" uygulandı demek değildir.
class NoteComposer extends ConsumerStatefulWidget {
  const NoteComposer({super.key, required this.project, required this.actor});
  final String project;
  final Actor actor;
  @override
  ConsumerState<NoteComposer> createState() => _NoteComposerState();
}

class _NoteComposerState extends ConsumerState<NoteComposer> {
  final _text = TextEditingController();
  bool _busy = false;
  String? _status;
  bool _error = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final body = _text.text.trim();
    if (body.isEmpty) return;
    setState(() { _busy = true; _status = null; });
    try {
      await ref.read(apiProvider)!.sendNote(widget.project, widget.actor.key, body);
      _text.clear();
      HapticFeedback.lightImpact();
      if (mounted) setState(() { _status = 'Gönderildi. Thread sıradaki adımında okuyacak.'; _error = false; });
    } catch (_) {
      if (mounted) setState(() { _status = 'Gönderilemedi. Bağlantını kontrol edip yeniden dene.'; _error = true; });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Divider(),
      Text('Thread\'e not yaz', style: t.titleSmall?.copyWith(color: RC.text)),
      Text('Yön değiştir ya da yeni bilgi ver. Thread yarıda kesilmez, sıradaki adımından önce okur.',
          style: t.bodySmall?.copyWith(color: RC.textMuted)),
      if (widget.actor.pendingNotes > 0)
        Text('${widget.actor.pendingNotes} not iletilmeyi bekliyor', style: t.bodySmall?.copyWith(color: RC.amber)),
      const SizedBox(height: RS.sm),
      TextField(
        controller: _text,
        minLines: 2,
        maxLines: 5,
        maxLength: 1000,
        textInputAction: TextInputAction.newline,
        decoration: const InputDecoration(hintText: 'Örn. önce iPad yerleşimini bitir'),
      ),
      if (_status != null)
        Semantics(liveRegion: true, child: Text(_status!, style: t.bodySmall?.copyWith(color: _error ? RC.danger : RC.mint))),
      const SizedBox(height: RS.xs),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: const Size(RS.minTouch, RS.minTouch)),
          onPressed: _busy ? null : _send,
          icon: const Icon(Icons.send_rounded),
          label: Text(_busy ? 'Gönderiliyor…' : 'Gönder'),
        ),
      ),
    ]);
  }
}
