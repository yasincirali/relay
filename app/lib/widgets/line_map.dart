import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../data/lines.dart';
import '../data/models.dart';
import '../labels.dart';
import '../theme.dart';
import 'cards.dart';

/// Hat haritası (yasin 2026-12-04, yön A). Katı ızgara: her satırda aynı beş durak aynı x'te;
/// başlık üstte, hat altta tam genişlik — Dynamic Type büyüdüğünde başlık sarar, hat kaymaz.
/// Durum ikon + kelime + renk; Hareketi Azalt'ta nabız ve akış durur, anlam aynı kalır.

Look lineLook(LineState s) => switch (s) {
      LineState.waiting => const Look('Seni bekliyor', Icons.front_hand_outlined, RC.amber),
      LineState.stuck => const Look('Takıldı', Icons.error_outline_rounded, RC.danger),
      LineState.active => const Look('İlerliyor', Icons.play_circle_outline_rounded, RC.mint),
      LineState.done => const Look('Bitti', Icons.check_circle_outline_rounded, RC.textMuted),
    };

/// Durağın yatay konumu (0..1, iç boşluk dahil). Başlık satırı ve hat aynı fonksiyonu kullanır.
double stopX(int i) => 0.04 + 0.92 * i / (lineStops.length - 1);

/// Durak etiketleri: listenin başında bir kez, hatlarla aynı hizada.
class LineStopsHeader extends StatelessWidget {
  const LineStopsHeader({super.key});
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: RS.lg),
          child: SizedBox(
            height: 20,
            child: Stack(children: [
              for (final (i, s) in lineStops.indexed)
                Align(
                  alignment: Alignment(stopX(i) * 2 - 1, 0),
                  child: Text(s, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: RC.textMuted)),
                ),
            ]),
          ),
        ),
      );
}

class LineTile extends StatelessWidget {
  const LineTile({super.key, required this.line, required this.pulse, this.onTap, this.large = false});
  final WorkLine line;
  final Animation<double> pulse;
  final VoidCallback? onTap;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final look = lineLook(line.state);
    final done = line.state == LineState.done;
    return Semantics(
      button: onTap != null,
      label: '${look.label}. ${line.sentence}',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: RS.minTouch),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(RS.lg, RS.md, RS.lg, RS.sm),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(line.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.titleSmall?.copyWith(color: done ? RC.textMuted : RC.text, fontWeight: FontWeight.w600)),
              if (line.subtitle.isNotEmpty)
                Text(line.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall?.copyWith(color: RC.textMuted)),
              const SizedBox(height: RS.sm),
              SizedBox(
                height: large ? 36 : 28,
                child: RepaintBoundary(child: CustomPaint(painter: LinePainter(line, pulse), size: Size.infinite)),
              ),
              // Kelime durağın altında; kenar duraklarda ekran içinde kalır (Align sınırı).
              Align(
                alignment: Alignment(stopX(line.stop) * 2 - 1, 0),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(look.icon, size: 14, color: look.color),
                  const SizedBox(width: RS.xs),
                  Flexible(child: Text(line.word, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.labelMedium?.copyWith(color: look.color))),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Metro hattı: taban çizgisi, geçilen yol durum renginde, geçilen duraklar dolu, mevcut durak halkalı.
class LinePainter extends CustomPainter {
  LinePainter(this.line, this.pulse) : super(repaint: pulse);
  final WorkLine line;
  final Animation<double> pulse;

  @override
  void paint(Canvas canvas, Size size) {
    final look = lineLook(line.state);
    final c = line.state == LineState.done ? RC.textMuted : look.color;
    final y = size.height / 2;
    final h = (size.height / 28).clamp(1.0, 1.4);
    Offset at(int i) => Offset(stopX(i) * size.width, y);
    final stroke = 4.0 * h;
    final round = Paint()
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(at(0), at(lineStops.length - 1), round..color = RC.inkLine);
    if (line.stop > 0) canvas.drawLine(at(0), at(line.stop), round..color = c);

    // Çalışan işte bir sonraki durağa akan kesikli yol: "yolda" hissi, ama durak ilerlemiş sayılmaz.
    if (line.state == LineState.active && line.stop < lineStops.length - 1) {
      final a = at(line.stop), b = at(line.stop + 1);
      const dash = 5.0, gap = 7.0;
      final p = Paint()
        ..color = c.withValues(alpha: 0.75)
        ..strokeWidth = stroke * 0.6
        ..strokeCap = StrokeCap.round;
      final len = b.dx - a.dx;
      for (var x = -(dash + gap) + (pulse.value * (dash + gap)); x < len; x += dash + gap) {
        final s = math.max(0.0, x), e = math.min(len, x + dash);
        if (e > s) canvas.drawLine(Offset(a.dx + s, y), Offset(a.dx + e, y), p);
      }
    }

    for (var i = 0; i < lineStops.length; i++) {
      if (i == line.stop) continue;
      canvas.drawCircle(at(i), 4.2 * h, Paint()..color = i < line.stop ? c : RC.inkLine);
      if (i > line.stop) canvas.drawCircle(at(i), 2.0 * h, Paint()..color = RC.ink);
    }

    final o = at(line.stop);
    final r = 9.0 * h;
    final wave = math.sin(pulse.value * math.pi); // 0→1→0
    if (line.state == LineState.waiting || line.state == LineState.active) {
      canvas.drawCircle(o, r + 5 * h * wave, Paint()..color = c.withValues(alpha: 0.28 * (1 - wave) + 0.08));
    }
    if (line.state == LineState.done) {
      canvas.drawCircle(o, r, Paint()..color = c);
      final check = Path()
        ..moveTo(o.dx - r * 0.45, o.dy + r * 0.02)
        ..lineTo(o.dx - r * 0.1, o.dy + r * 0.38)
        ..lineTo(o.dx + r * 0.5, o.dy - r * 0.35);
      canvas.drawPath(check, Paint()..color = RC.ink..style = PaintingStyle.stroke..strokeWidth = 2.2 * h..strokeCap = StrokeCap.round);
      return;
    }
    canvas.drawCircle(o, r, Paint()..color = RC.ink);
    canvas.drawCircle(o, r, Paint()..color = c..style = PaintingStyle.stroke..strokeWidth = 2.6 * h);
    final g = Paint()
      ..color = c
      ..strokeWidth = 2.2 * h
      ..strokeCap = StrokeCap.round;
    switch (line.state) {
      case LineState.active:
        canvas.drawCircle(o, r * (0.32 + 0.1 * wave), Paint()..color = c);
      case LineState.waiting:
        canvas.drawLine(o.translate(0, -r * 0.45), o.translate(0, r * 0.12), g);
        canvas.drawCircle(o.translate(0, r * 0.45), 1.3 * h, Paint()..color = c);
      case LineState.stuck:
        final k = r * 0.38;
        canvas.drawLine(o.translate(-k, -k), o.translate(k, k), g);
        canvas.drawLine(o.translate(k, -k), o.translate(-k, k), g);
      case LineState.done:
        break;
    }
  }

  @override
  bool shouldRepaint(LinePainter old) => old.line != line;
}

/// Hatta dokununca: büyük hat, bağlı olaylar, kanıt; thread'se thread sayfasına geçiş.
void showLineSheet(BuildContext context, Snapshot s, WorkLine line, List<RelayEvent> events, Animation<double> pulse) {
  final related = events.reversed
      .where((e) =>
          (line.evidenceRef != null && e.evidenceRef == line.evidenceRef) ||
          e.workItemId == line.id ||
          (line.actorKey != null && (e.from == line.actorKey || e.to == line.actorKey)))
      .take(30)
      .toList();
  final ev = line.evidenceRef == null ? null : s.evidence[line.evidenceRef];
  final actor = s.actor(line.actorKey);
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    sheetAnimationStyle: AnimationStyle(duration: RM.of(context).sheet),
    builder: (c) {
      final t = Theme.of(c).textTheme;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.85),
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: RS.lg), children: [
            const LineStopsHeader(),
            LineTile(line: line, pulse: pulse, large: true),
            if (ev?.url != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: RS.lg),
                child: Row(children: [
                  const Icon(Icons.link_rounded, size: 18, color: RC.textMuted),
                  const SizedBox(width: RS.sm),
                  Expanded(child: SelectableText(ev!.url!, style: t.bodySmall?.copyWith(color: RC.mint))),
                ]),
              ),
            if (actor != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(RS.lg, RS.sm, RS.lg, 0),
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.chat_bubble_outline_rounded),
                  label: const Text("Thread'i aç, not yaz"),
                  onPressed: () {
                    Navigator.pop(c);
                    showAgentSheet(context, s, actor, events);
                  },
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(RS.lg, RS.lg, RS.lg, RS.xs),
              child: Semantics(header: true, child: Text('Tüm olaylar · ${related.length}', style: t.titleSmall?.copyWith(color: RC.text))),
            ),
            if (related.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: RS.lg),
                child: Text('Bu işe bağlı olay henüz yok.', style: t.bodyMedium?.copyWith(color: RC.textMuted)),
              ),
            for (final e in related) EventCard(event: e, snapshot: s, dense: true),
          ]),
        ),
      );
    },
  );
}
