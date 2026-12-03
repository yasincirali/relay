import 'package:flutter/material.dart';

import 'data/models.dart';
import 'theme.dart';

/// Durum görünümü: ikon + Türkçe etiket + renk, her zaman birlikte (renk tek sinyal değil, §04).
class Look {
  const Look(this.label, this.icon, this.color);
  final String label;
  final IconData icon;
  final Color color;
}

/// Olay türünün açık fiili (§03 Akış: "İncelemeye devretti").
String verb(String type) => switch (type) {
      'session.started' => 'Oturum açtı',
      'session.ended' => 'Oturumu kapattı',
      'agent.started' => 'Çalışmaya başladı',
      'agent.stopped' => 'Durdu',
      'work.consult_requested' => 'Danıştı',
      'work.consult_answered' => 'Yanıtladı',
      'work.handoff_confirmed' => 'İşi devretti',
      'review.requested' => 'İnceleme istedi',
      'review.completed' => 'İnceledi',
      'owner.decision_requested' => 'Karar istedi',
      'owner.decision_recorded' => 'Kararı kaydetti',
      'owner.decision_applied' => 'Karar uygulandı',
      'demo.ready' => 'Demoyu sundu',
      'demo.accepted' => 'Demoyu kabul etti',
      'demo.revision_requested' => 'Revizyon istedi',
      'pr.opened' => 'PR açtı',
      'pr.merged' => 'PR birleştirildi',
      'ci.queued' => 'CI sırada',
      'ci.running' => 'CI çalışıyor',
      'ci.completed' => 'CI bitti',
      'build.uploaded' => 'CI yükledi',
      'build.processing' => 'Apple işliyor',
      'beta.group_ready' => 'Test grubu',
      _ => type,
    };

/// Akışta tür bazlı vurgu. Devir nane, danışma lavanta, karar kehribar (kılavuz s.2).
Look eventLook(RelayEvent e) => switch (e.type) {
      'work.handoff_confirmed' => const Look('Devir', Icons.swap_horiz_rounded, RC.mint),
      'work.consult_requested' || 'work.consult_answered' => const Look('Danışma', Icons.forum_outlined, RC.lavender),
      'owner.decision_requested' || 'owner.decision_recorded' || 'owner.decision_applied' =>
        const Look('Karar', Icons.gavel_rounded, RC.amber),
      'demo.ready' || 'demo.accepted' || 'demo.revision_requested' => const Look('Demo', Icons.co_present_outlined, RC.mint),
      'review.requested' || 'review.completed' => const Look('İnceleme', Icons.rate_review_outlined, RC.lavender),
      'ci.completed' when e.metadata['conclusion'] != 'success' => const Look('Yayın', Icons.error_outline_rounded, RC.danger),
      String t when t.startsWith('pr.') || t.startsWith('ci.') || t.startsWith('build.') || t.startsWith('beta.') =>
        const Look('Yayın', Icons.rocket_launch_outlined, RC.textMuted),
      _ => const Look('Kayıt', Icons.radio_button_unchecked, RC.textMuted),
    };

Look agentLook(String state) => switch (state) {
      'active' => const Look('Aktif', Icons.play_circle_outline_rounded, RC.mint),
      'completed' => const Look('Tamamladı', Icons.check_circle_outline_rounded, RC.textMuted),
      'interrupted' => const Look('Kesildi', Icons.pause_circle_outline_rounded, RC.danger),
      _ => const Look('Bilinmiyor', Icons.help_outline_rounded, RC.textMuted),
    };

Look workLook(String s) => switch (s) {
      'backlog' => const Look('Backlog', Icons.inbox_outlined, RC.textMuted),
      'planned' => const Look('Planlandı', Icons.event_note_outlined, RC.textMuted),
      'in_progress' => const Look('Yürütülüyor', Icons.play_circle_outline_rounded, RC.mint),
      'review' => const Look('İncelemede', Icons.rate_review_outlined, RC.lavender),
      'blocked' => const Look('Blokeli', Icons.block_rounded, RC.danger),
      'accepted' => const Look('Kabul edildi', Icons.check_circle_outline_rounded, RC.mint),
      _ => Look(s, Icons.circle_outlined, RC.textMuted),
    };

Look decisionLook(String s) => switch (s) {
      'open' => const Look('Karar bekliyor', Icons.gavel_rounded, RC.amber),
      'recorded' => const Look('Kaydedildi', Icons.bookmark_added_outlined, RC.text),
      'forwarded' => const Look('İş akışına iletildi', Icons.send_outlined, RC.text),
      'applied' => const Look('Uygulandı', Icons.check_circle_outline_rounded, RC.mint),
      _ => const Look('Süresi doldu', Icons.timer_off_outlined, RC.textMuted),
    };

const _roleTr = {
  'owner': 'İş sahibi',
  'lead': 'Lider',
  'developer': 'Geliştirici',
  'reviewer': 'İnceleyen',
  'qa': 'QA',
  'release': 'Yayın',
  'agent': 'Ajan',
};
String roleTr(String r) => _roleTr[r] ?? r;

String hhmm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

String dayMonth(DateTime t) {
  const m = ['Oca', 'Şub', 'Mar', 'Nis', 'May', 'Haz', 'Tem', 'Ağu', 'Eyl', 'Eki', 'Kas', 'Ara'];
  return '${t.day} ${m[t.month - 1]}';
}

String ago(DateTime? t, DateTime now) {
  if (t == null) return 'hiç';
  final d = now.difference(t);
  if (d.inMinutes < 1) return 'az önce';
  if (d.inMinutes < 60) return '${d.inMinutes} dk önce';
  if (d.inHours < 24) return '${d.inHours} sa önce';
  return '${dayMonth(t)} ${hhmm(t)}';
}
