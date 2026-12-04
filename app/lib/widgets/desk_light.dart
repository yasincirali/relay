import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme.dart';
import 'office_stage.dart' show Pose;

// Işıklı ofis (yasin 2026-12-04, görsel yön B): masalarda insan yok. Her thread bir masa; açık
// dizüstünün ekranı işin durumunu ışıkla söyler, zemine aynı renkte ışık düşer. Oda ve boş masa
// yasin'in stil sayfasındaki görsel (masa_bos.png); ekran ve ışık kodla, aynı düz/konturlu dille çizilir.
// Renk tek sinyal değil: ekrandaki işaret (satırlar, !, ×, kapalı ekran) ve masanın rozeti de anlam taşır.

Color moodColor(Pose p) => switch (p) {
      Pose.typing => RC.mint,
      Pose.raisingHand => RC.amber,
      Pose.stopped => RC.danger,
      Pose.resting || Pose.unknown => RC.textMuted,
    };

/// Masa karesinin (512×512 boş masa görseli) koordinatında çizer. Dizüstü görselde (0.50, 0.785).
class DeskLightPainter extends CustomPainter {
  DeskLightPainter({required this.pose, required this.loop, this.highlight = false, this.paperCount = 0}) : super(repaint: loop);
  final Pose pose;
  final Animation<double> loop;
  final bool highlight;

  /// Onay masası: bekleyen kararlar ekranın yanında kâğıt yığını olarak durur (en çok 3 çizilir).
  final int paperCount;

  @override
  void paint(Canvas canvas, Size s) {
    final w = s.width;
    final c = moodColor(pose);
    final lit = pose == Pose.typing || pose == Pose.raisingHand || pose == Pose.stopped;
    final t = loop.value;

    // Zemine düşen ışık: masanın altında yumuşak elips. Kapalı ekranda yok.
    if (lit || highlight) {
      final pool = Rect.fromCenter(center: Offset(w * 0.5, w * 0.9), width: w * 0.95, height: w * 0.22);
      canvas.drawOval(
          pool,
          Paint()
            ..shader = RadialGradient(colors: [c.withValues(alpha: highlight ? 0.5 : 0.34), c.withValues(alpha: 0)])
                .createShader(pool));
    }

    // Ekran: dizüstünün arka kenarında dikilen kapak. Kontur mürekkep, çerçeve açık gri (stil sayfası).
    // Dizüstünden geniş monitör: ekran sahnenin okunan yüzü, işaret küçük ekranda da seçilsin.
    final screen = Rect.fromLTWH(w * 0.355, w * 0.6, w * 0.29, w * 0.18);
    final outline = Paint()
      ..color = RC.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.008
      ..strokeJoin = StrokeJoin.round;
    if (lit) {
      final halo = screen.inflate(w * 0.12);
      canvas.drawOval(
          halo,
          Paint()
            ..shader = RadialGradient(colors: [c.withValues(alpha: 0.38 + 0.08 * math.sin(t * math.pi * 2)), c.withValues(alpha: 0)])
                .createShader(halo));
    }
    final bezel = RRect.fromRectAndRadius(screen, Radius.circular(w * 0.014));
    canvas.drawRRect(bezel, Paint()..color = RC.laptop);
    canvas.drawRRect(bezel, outline);
    final panel = screen.deflate(w * 0.013);
    final panelR = RRect.fromRectAndRadius(panel, Radius.circular(w * 0.006));
    canvas.drawRRect(panelR, Paint()..color = pose == Pose.raisingHand ? RC.amber : RC.ink);

    final ink = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = w * 0.011;
    canvas.save();
    canvas.clipRRect(panelR);
    switch (pose) {
      case Pose.typing:
        // Kod satırları yukarı akar: satır uzunlukları sabit desen, saat yalnız kaydırır.
        const lens = [0.55, 0.8, 0.4, 0.7, 0.3, 0.62];
        final step = panel.height / 4;
        final off = (t * lens.length * step) % (lens.length * step);
        for (var i = 0; i < lens.length * 2; i++) {
          final y = panel.top + step * 0.7 + i * step - off;
          if (y < panel.top - step || y > panel.bottom + step) continue;
          final x0 = panel.left + panel.width * (i % 3 == 1 ? 0.2 : 0.1);
          canvas.drawLine(Offset(x0, y), Offset(x0 + panel.width * lens[i % lens.length] * 0.75, y), ink..color = c);
        }
      case Pose.raisingHand:
        final m = panel.center;
        final k = panel.height * (0.28 + 0.04 * math.sin(t * math.pi * 2));
        canvas.drawLine(m.translate(0, -k), m.translate(0, k * 0.35), ink..color = RC.ink..strokeWidth = w * 0.014);
        canvas.drawCircle(m.translate(0, k * 0.85), w * 0.008, Paint()..color = RC.ink);
      case Pose.stopped:
        final m = panel.center, k = panel.height * 0.24;
        ink
          ..color = c
          ..strokeWidth = w * 0.013;
        canvas.drawLine(m.translate(-k, -k), m.translate(k, k), ink);
        canvas.drawLine(m.translate(k, -k), m.translate(-k, k), ink);
      case Pose.resting:
        // Bitti: ekran uykuda, tek soluk onay işareti.
        final m = panel.center, k = panel.height * 0.2;
        canvas.drawPath(
            Path()
              ..moveTo(m.dx - k, m.dy)
              ..lineTo(m.dx - k * 0.2, m.dy + k * 0.8)
              ..lineTo(m.dx + k * 1.1, m.dy - k * 0.7),
            ink
              ..color = c.withValues(alpha: 0.7)
              ..style = PaintingStyle.stroke);
      case Pose.unknown:
        break;
    }
    canvas.restore();

    // Onay masası: bekleyen her karar ekranın sağında bir kâğıt; en üstteki kehribar.
    for (var i = 0; i < math.min(paperCount, 3); i++) {
      final r = Rect.fromLTWH(w * 0.665, w * (0.74 - i * 0.022), w * 0.11, w * 0.05);
      final p = RRect.fromRectAndRadius(r, Radius.circular(w * 0.006));
      canvas.drawRRect(p, Paint()..color = i == math.min(paperCount, 3) - 1 ? RC.amber : RC.text);
      canvas.drawRRect(p, outline);
    }
  }

  @override
  bool shouldRepaint(DeskLightPainter o) => o.pose != pose || o.highlight != highlight || o.paperCount != paperCount || o.loop != loop;
}

/// Devir rotasında uçan paket (insan yürümez): olayın renginde zarf, gölgesi zeminde.
class PacketPainter extends CustomPainter {
  PacketPainter(this.color, this.phase);
  final Color color;
  final double phase;

  @override
  void paint(Canvas canvas, Size s) {
    final w = s.width, h = s.height;
    final lift = math.sin(phase * math.pi * 2).abs() * h * 0.08;
    canvas.drawOval(Rect.fromCenter(center: Offset(w / 2, h * 0.9), width: w * 0.6, height: h * 0.12), Paint()..color = RC.shadow);
    final body = Rect.fromCenter(center: Offset(w / 2, h * 0.5 - lift), width: w * 0.8, height: h * 0.52);
    final r = RRect.fromRectAndRadius(body, Radius.circular(w * 0.06));
    final glow = body.inflate(w * 0.2);
    canvas.drawOval(glow, Paint()..shader = RadialGradient(colors: [color.withValues(alpha: 0.45), color.withValues(alpha: 0)]).createShader(glow));
    canvas.drawRRect(r, Paint()..color = color);
    final stroke = Paint()
      ..color = RC.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.05
      ..strokeJoin = StrokeJoin.round;
    canvas.drawRRect(r, stroke);
    canvas.drawPath(
        Path()
          ..moveTo(body.left + w * 0.04, body.top + h * 0.04)
          ..lineTo(body.center.dx, body.center.dy + h * 0.02)
          ..lineTo(body.right - w * 0.04, body.top + h * 0.04),
        stroke);
  }

  @override
  bool shouldRepaint(PacketPainter o) => o.phase != phase || o.color != color;
}

/// Panodaki küçük masa simgesi: aynı ekran dili, hareketsiz.
class MiniScreenPainter extends CustomPainter {
  MiniScreenPainter(this.pose);
  final Pose pose;

  @override
  void paint(Canvas canvas, Size s) {
    // Masa karesinin dizüstü bölgesini kutuya büyütür: aynı çizim, tek kaynak.
    final scale = s.width / 0.36;
    canvas.save();
    canvas.translate(-0.32 * scale, -0.57 * scale);
    DeskLightPainter(pose: pose, loop: kAlwaysDismissedAnimation).paint(canvas, Size(scale, scale));
    canvas.restore();
  }

  @override
  bool shouldRepaint(MiniScreenPainter o) => o.pose != pose;
}
