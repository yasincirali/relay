// Hat haritası verisi (yasin 2026-12-04, görsel yön A). Her iş bir hat, beş sabit durak.
// Karar kaydı: hat yalnız sunucunun projection'ından türetilir (ikinci reducer değil, okuma eşlemesi);
// kanıt yoksa durak ilerlemez. Sıra sabit: seni bekleyen, takılan, çalışan, biten.
import 'models.dart';

/// Kod · PR · CI · Onay · Test. Hiçbir ekranda sırası ya da sayısı değişmez.
const lineStops = ['Kod', 'PR', 'CI', 'Onay', 'Test'];

/// Dört durum; her biri ikon + kelime + renkle gösterilir (renk tek sinyal değil).
enum LineState { waiting, stuck, active, done }

class WorkLine {
  const WorkLine({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.stop,
    required this.state,
    required this.word,
    this.actorKey,
    this.evidenceRef,
  });
  final String id, title, subtitle;

  /// 0..4, [lineStops] içindeki durak.
  final int stop;
  final LineState state;

  /// Durağın altındaki tek kelime/kısa ifade: "yazıyor", "CI kırmızı", "TestFlight'ta".
  final String word;
  final String? actorKey, evidenceRef;

  String get sentence => '$title: ${lineStops[stop]} aşamasında, $word';
}

/// "PR #12 · Başlık" → "Başlık". Eski etiketlerde başlık yok; numara kalır.
String prTitle(String label) {
  final i = label.indexOf(' · ');
  return i < 0 ? label : label.substring(i + 3);
}

List<WorkLine> workLinesOf(Snapshot s, {int doneLimit = 4, DateTime? now}) {
  final lines = <WorkLine>[];
  final state = (s.raw['state'] as Map?)?.cast<String, dynamic>() ?? const {};
  final prs = (state['prs'] as Map?)?.cast<String, dynamic>() ?? const {};
  final chains = {for (final r in s.releases) r.sha: r};
  final linked = <String>{}; // hatta temsil edilen iş kalemleri: tekrar çizilmez

  Decision? decisionFor(String? workItemId) =>
      workItemId == null ? null : s.decisions.where((d) => d.isOpen && d.workItemId == workItemId).firstOrNull;

  // 1) PR'lar: GitHub ve CI kanıtı olan işler.
  final done = <(int, WorkLine)>[];
  for (final e in prs.entries) {
    final pr = (e.value as Map).cast<String, dynamic>();
    final wi = pr['work_item_id'] as String?;
    if (wi != null) linked.add(wi);
    final label = s.evidence[e.key]?.label ?? e.key;
    final title = wi != null ? (s.workItems.where((w) => w.id == wi).firstOrNull?.title ?? prTitle(label)) : prTitle(label);
    final sub = label.split(' · ').first;
    final merged = pr['state'] == 'merged';
    final chain = chains[merged ? pr['merge_sha'] : pr['head_sha']];
    final decision = decisionFor(wi);
    WorkLine at(int stop, LineState st, String word) =>
        WorkLine(id: e.key, title: title, subtitle: sub, stop: stop, state: st, word: word, evidenceRef: e.key);

    if (decision != null) {
      lines.add(at(3, LineState.waiting, 'kararını bekliyor'));
    } else if (!merged) {
      lines.add(switch (chain?.ci) {
        'queued' || 'running' => at(2, LineState.active, 'CI çalışıyor'),
        'failure' => at(2, LineState.stuck, 'CI kırmızı'),
        'success' => at(3, LineState.waiting, 'birleştirme bekliyor'),
        _ => at(1, LineState.active, 'PR açık'),
      });
    } else if (chain == null) {
      done.add((0, at(3, LineState.done, 'birleştirildi')));
    } else if (chain.ci == 'failure' || chain.apple == 'failed') {
      lines.add(at(chain.ci == 'failure' ? 2 : 4, LineState.stuck, chain.ci == 'failure' ? 'CI kırmızı' : 'Apple reddetti'));
    } else if (chain.readyForTest) {
      done.add((chain.lastSeq, at(4, LineState.done, "TestFlight'ta")));
    } else if (chain.apple == 'none' && chain.ci == 'success') {
      done.add((chain.lastSeq, at(3, LineState.done, 'birleştirildi')));
    } else if (chain.apple == 'none') {
      lines.add(at(2, LineState.active, 'CI çalışıyor'));
    } else {
      // Apple bir saati geçince süresi yazılır (tur 21): uzun işleme kişinin bakması gereken şey; kısası gürültü.
      final h = chain.appleAt == null ? 0 : (now ?? DateTime.now()).difference(chain.appleAt!).inHours;
      lines.add(at(4, LineState.active, chain.apple == 'valid' ? 'test grubu bekleniyor' : h >= 1 ? 'Apple işliyor · $h sa' : 'Apple işliyor'));
    }
  }

  // 2) İş kalemleri (sprint panosu olan projeler). PR'a bağlı olanlar yukarıda.
  for (final w in s.workItems) {
    if (linked.contains(w.id) || w.status == 'backlog' || w.status == 'planned') continue;
    final d = decisionFor(w.id);
    final holder = w.holder ?? w.assignee;
    WorkLine at(int stop, LineState st, String word) => WorkLine(
        id: w.id, title: w.title, subtitle: holder != null ? s.actorName(holder) : 'Atanmadı', stop: stop, state: st, word: word, actorKey: holder);
    final line = d != null
        ? at(3, LineState.waiting, 'kararını bekliyor')
        : switch (w.status) {
            'in_progress' => at(0, LineState.active, 'yazılıyor'),
            'review' => at(1, LineState.active, 'incelemede'),
            'blocked' => at(0, LineState.stuck, 'engelli'),
            'accepted' => at(4, LineState.done, 'kabul edildi'),
            _ => null,
          };
    if (line == null) continue;
    line.state == LineState.done ? done.add((0, line)) : lines.add(line);
    linked.add(w.id);
  }

  // 3) Çalışan thread'ler: henüz PR'ı olmayan iş Kod durağında.
  for (final a in s.actors) {
    if (a.role == 'owner' || a.desk == null) continue;
    if (s.workItems.any((w) => linked.contains(w.id) && (w.holder ?? w.assignee) == a.key)) continue;
    final st = s.agentStates[a.key]?.state ?? 'unknown';
    final waiting = a.waitingLong;
    // Kanıtsız masa iş hattı değildir: sinyal yoksa "ilerliyor" denmez (Kanıt yoksa "bilinmiyor" kuralı).
    if (st != 'active' && st != 'interrupted' && a.activityAt == null && waiting == null) continue;
    final target = a.activity['target'] as String?;
    lines.add(WorkLine(
      id: 'actor:${a.key}',
      title: a.note ?? a.name,
      subtitle: [if (a.note != null) a.name, if (target != null) target.split('/').last].join(' · '),
      stop: 0,
      state: waiting != null ? LineState.waiting : st == 'interrupted' ? LineState.stuck : LineState.active,
      word: waiting ?? (st == 'interrupted' ? 'durdu' : 'yazıyor'),
      actorKey: a.key,
    ));
  }

  // 4) Hiçbir işe bağlı olmayan açık karar: kendi hattı, Onay durağında.
  for (final d in s.decisions.where((d) => d.isOpen && (d.workItemId == null || !linked.contains(d.workItemId)))) {
    lines.add(WorkLine(id: 'decision:${d.id}', title: d.question, subtitle: 'Karar', stop: 3, state: LineState.waiting, word: 'kararını bekliyor'));
  }

  lines.sort((a, b) => a.state.index.compareTo(b.state.index));
  done.sort((a, b) => b.$1.compareTo(a.$1));
  return [...lines, ...done.take(doneLimit).map((d) => d.$2)];
}

/// Bugün birleşen PR'lar (tur 6, 2026-12-06: "ajan neyi bitirdi"), en yeni önce: "PR #12 · Başlık".
/// Kanıt GitHub'ın birleştirme anı; anı olmayan (eski) kayıt sayılmaz.
List<String> mergedToday(Snapshot s, DateTime now) {
  final prs = ((s.raw['state'] as Map?)?['prs'] as Map?)?.cast<String, dynamic>() ?? const {};
  final today = <(DateTime, String)>[];
  for (final e in prs.entries) {
    final pr = (e.value as Map).cast<String, dynamic>();
    final at = pr['state'] == 'merged' ? DateTime.tryParse(pr['merged_at'] as String? ?? '')?.toLocal() : null;
    if (at != null && at.year == now.year && at.month == now.month && at.day == now.day) {
      today.add((at, s.evidence[e.key]?.label ?? e.key));
    }
  }
  today.sort((a, b) => b.$1.compareTo(a.$1));
  return [for (final t in today) t.$2];
}

/// Ekranın başındaki tek cümle (kural: önce cümle, sonra sayı).
String linesSummary(List<WorkLine> lines) {
  int n(LineState st) => lines.where((l) => l.state == st).length;
  final parts = [
    if (n(LineState.waiting) > 0) '${n(LineState.waiting)} iş seni bekliyor',
    if (n(LineState.stuck) > 0) '${n(LineState.stuck)} iş takıldı',
    if (n(LineState.active) > 0) '${n(LineState.active)} iş ilerliyor',
  ];
  if (parts.isEmpty) return lines.isEmpty ? 'Henüz hat yok. İlk sinyal bir thread, PR ya da CI koşusu olacak.' : 'Her şey yolunda, bekleyen iş yok.';
  return '${parts.join(', ')}.';
}

/// Açık PR, CI yeşil, karar yok: birleştirme kişinin elinde (tur 16). Hat haritasıyla aynı kanıt.
/// İkinci değer CI'nın yeşile döndüğü an (tur 17); eski projection'da yok, süre yazılmaz.
List<(WorkLine, DateTime?)> mergeWaiting(Snapshot s) {
  final prs = ((s.raw['state'] as Map?)?['prs'] as Map?)?.cast<String, dynamic>() ?? const {};
  final chains = {for (final r in s.releases) r.sha: r};
  return [
    for (final l in workLinesOf(s))
      if (l.word == 'birleştirme bekliyor') (l, chains[(prs[l.id] as Map?)?['head_sha']]?.ciAt),
  ];
}
