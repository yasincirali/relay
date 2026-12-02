import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../data/models.dart';
import '../labels.dart';
import '../theme.dart';

/// Masa yerleri, 0..1 koordinatta (§04 Render). Sahne değişirse yalnız bu tablo.
const deskPositions = <String, Offset>{
  'lead': Offset(0.17, 0.47),
  'owner': Offset(0.83, 0.47),
  'dev': Offset(0.17, 0.83),
  'review': Offset(0.50, 0.83),
  'release': Offset(0.83, 0.83),
};
const presentationRoom = Rect.fromLTRB(0.36, 0.33, 0.64, 0.56);
const corridorY = 0.66;

/// Ofiste çalan tek hareket. Aynı anda bir rota (§04 Tempo).
class StageMove {
  const StageMove({required this.event, required this.progress, required this.arrived});
  final RelayEvent event;
  final double progress; // 0..1 yürüyüş
  final bool arrived; // varış vurgusu
}

/// Rota: masadan koridora, koridor boyunca, alıcı masaya. Açık koridor; perspektif kayması yok.
Path routeBetween(Offset a, Offset b, Size s) {
  final p = Path()..moveTo(a.dx * s.width, a.dy * s.height);
  final y = corridorY * s.height;
  p.lineTo(a.dx * s.width, y);
  p.lineTo(b.dx * s.width, y);
  p.lineTo(b.dx * s.width, b.dy * s.height);
  return p;
}

String? deskOf(Snapshot s, String? actorKey) {
  if (actorKey == null) return null;
  if (actorKey == 'owner') return 'owner';
  return s.actor(actorKey)?.desk;
}

Offset? targetOf(Snapshot s, RelayEvent e) {
  // Demo sunum odasına gider; karar iş sahibi masasına (§04 Karar, Demo).
  if (e.type == 'demo.ready') return presentationRoom.center;
  final d = deskOf(s, e.to);
  return d == null ? null : deskPositions[d];
}

/// Ofis sahnesi. Statik katman (pencere, mobilya) RepaintBoundary içinde bir kez çizilir;
/// rota ve aktörler üstte ayrı katman (§04 Render). Metin ve dokunma alanları widget ağacında.
class OfficeStage extends StatelessWidget {
  const OfficeStage({super.key, required this.snapshot, this.move, required this.onActorTap});
  final Snapshot snapshot;
  final StageMove? move;
  final void Function(Actor) onActorTap;

  @override
  Widget build(BuildContext context) {
    final decisionOpen = snapshot.openDecision != null;
    final demoLit = move?.event.type == 'demo.ready' ? move!.arrived : snapshot.readyDemo != null;
    // Aynı anda en fazla altı görünür rol; kalanı +N listesinde (§02 A).
    final visible = snapshot.actors.where((a) => a.desk != null && deskPositions.containsKey(a.desk)).take(6).toList();
    final hidden = snapshot.actors.length - visible.length;

    return AspectRatio(
      aspectRatio: 10 / 7,
      child: LayoutBuilder(builder: (context, c) {
        final size = Size(c.maxWidth, c.maxHeight);
        final pin = (size.width * 0.13).clamp(36.0, 52.0);
        return ClipRRect(
          borderRadius: BorderRadius.circular(RS.radius),
          child: Stack(children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: ExcludeSemantics(
                  child: CustomPaint(painter: _StudioPainter(decisionOpen: decisionOpen, demoLit: demoLit)),
                ),
              ),
            ),
            if (move != null) Positioned.fill(child: ExcludeSemantics(child: CustomPaint(painter: _RoutePainter(snapshot, move!)))),
            for (final a in visible)
              _positioned(size, deskPositions[a.desk]!, pin, _ActorPin(
                actor: a,
                state: snapshot.agentStates[a.key] ?? AgentState.unknown,
                size: pin,
                highlight: move != null && move!.arrived && deskOf(snapshot, move!.event.to) == a.desk,
                walking: move != null && !move!.arrived && move!.event.from == a.key,
                onTap: () => onActorTap(a),
              )),
            if (move != null && !move!.arrived) _walker(size, pin),
            Positioned(
              left: presentationRoom.left * size.width,
              top: presentationRoom.bottom * size.height + 2,
              width: presentationRoom.width * size.width,
              child: ExcludeSemantics(
                child: Text(demoLit ? 'Sunum hazır' : 'Sunum odası',
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: demoLit ? RC.mint : RC.textMuted)),
              ),
            ),
            if (hidden > 0)
              Positioned(
                right: RS.sm,
                top: RS.sm,
                child: Chip(label: Text('+$hidden'), visualDensity: VisualDensity.compact),
              ),
          ]),
        );
      }),
    );
  }

  Widget _positioned(Size s, Offset at, double pin, Widget child) => Positioned(
        left: at.dx * s.width - RS.minTouch,
        top: at.dy * s.height - pin / 2 - 4,
        width: RS.minTouch * 2,
        child: child,
      );

  Widget _walker(Size s, double pin) {
    final from = deskPositions[deskOf(snapshot, move!.event.from)];
    final to = targetOf(snapshot, move!.event);
    if (from == null || to == null) return const SizedBox.shrink();
    final path = routeBetween(from, to, s);
    final metric = path.computeMetrics().first;
    final tan = metric.getTangentForOffset(metric.length * move!.progress)!;
    final actor = snapshot.actor(move!.event.from);
    final r = pin * 0.42;
    return Positioned(
      left: tan.position.dx - r,
      top: tan.position.dy - r,
      width: r * 2,
      height: r * 2,
      child: ExcludeSemantics(child: CustomPaint(painter: AvatarPainter(actor?.silhouette, actor?.role ?? 'agent', ring: RC.mint))),
    );
  }
}

class _ActorPin extends StatelessWidget {
  const _ActorPin({
    required this.actor,
    required this.state,
    required this.size,
    required this.highlight,
    required this.walking,
    required this.onTap,
  });
  final Actor actor;
  final AgentState state;
  final double size;
  final bool highlight, walking;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final look = agentLook(state.state);
    final rm = RM.of(context);
    return Semantics(
      button: true,
      label: '${actor.name}, ${roleTr(actor.role)}, ${look.label}',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(RS.radius),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: RS.minTouch, minWidth: RS.minTouch),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            AnimatedOpacity(
              opacity: walking ? 0.25 : 1,
              duration: rm.arrive,
              child: Stack(clipBehavior: Clip.none, children: [
                AnimatedContainer(
                  duration: rm.arrive,
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: highlight ? [BoxShadow(color: RC.mint.withValues(alpha: 0.6), blurRadius: 16, spreadRadius: 2)] : null,
                  ),
                  child: CustomPaint(painter: AvatarPainter(actor.silhouette, actor.role, ring: highlight ? RC.mint : null)),
                ),
                Positioned(
                  right: -4,
                  bottom: -2,
                  child: Container(
                    decoration: const BoxDecoration(color: RC.ink, shape: BoxShape.circle),
                    padding: const EdgeInsets.all(1),
                    child: Icon(look.icon, size: 15, color: look.color),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 2),
            // Ad etiketi kendi koyu zemininde: masa (kehribar dahil) arkada kalsa da kontrast korunur.
            ExcludeSemantics(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(color: RC.ink.withValues(alpha: 0.9), borderRadius: BorderRadius.circular(6)),
                child: Text(actor.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(color: RC.text, fontWeight: FontWeight.w600)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Avatar: saç/siluet ve rol şekli renkten bağımsız ayrışır (24 px'te de, §02 Görsel brief).
class AvatarPainter extends CustomPainter {
  AvatarPainter(this.silhouette, this.role, {this.ring});
  final String? silhouette;
  final String role;
  final Color? ring;

  static Color body(String role) => switch (role) {
        'owner' => RC.amber,
        'lead' => RC.lavender,
        'reviewer' => const Color(0xFF9FD3F5),
        'release' => RC.mint,
        _ => const Color(0xFFE8C8B0),
      };

  @override
  void paint(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    final r = s.shortestSide / 2;
    canvas.drawCircle(c, r, Paint()..color = RC.inkRaised);
    canvas.drawCircle(c, r - 1, Paint()..color = (ring ?? RC.inkLine)..style = PaintingStyle.stroke..strokeWidth = ring == null ? 1.5 : 2.5);
    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: c, radius: r - 2)));
    // Omuz: rol şekli (üçgen yaka = iş sahibi, kare = yayın, yuvarlak = diğerleri).
    final shoulders = Paint()..color = body(role);
    final top = c.dy + r * 0.35;
    switch (role) {
      case 'owner':
        canvas.drawPath(Path()
          ..moveTo(c.dx - r, c.dy + r)
          ..lineTo(c.dx - r * 0.55, top)
          ..lineTo(c.dx, top + r * 0.3)
          ..lineTo(c.dx + r * 0.55, top)
          ..lineTo(c.dx + r, c.dy + r)
          ..close(), shoulders);
      case 'release':
        canvas.drawRect(Rect.fromLTRB(c.dx - r * 0.7, top, c.dx + r * 0.7, c.dy + r), shoulders);
      default:
        canvas.drawOval(Rect.fromCenter(center: Offset(c.dx, c.dy + r * 0.95), width: r * 1.6, height: r * 1.3), shoulders);
    }
    canvas.restore();
    final skin = Paint()..color = const Color(0xFFF1D3BC);
    final hair = Paint()..color = const Color(0xFF2B2440);
    final head = Offset(c.dx, c.dy - r * 0.12);
    final hr = r * 0.34;
    switch (silhouette) {
      case 'bun':
        canvas.drawCircle(Offset(head.dx, head.dy - hr * 1.15), hr * 0.5, hair);
      case 'curly':
        for (final dx in [-0.8, 0.0, 0.8]) {
          canvas.drawCircle(Offset(head.dx + dx * hr, head.dy - hr * 0.75), hr * 0.5, hair);
        }
    }
    canvas.drawCircle(head, hr, skin);
    switch (silhouette) {
      case 'cap':
        canvas.drawArc(Rect.fromCircle(center: head, radius: hr * 1.02), math.pi, math.pi, true, hair);
        canvas.drawRect(Rect.fromLTWH(head.dx, head.dy - hr * 0.12, hr * 1.25, hr * 0.22), hair);
      case 'beanie':
        canvas.drawArc(Rect.fromCircle(center: head, radius: hr * 1.08), math.pi, math.pi, true, hair);
        canvas.drawRect(Rect.fromLTWH(head.dx - hr * 1.08, head.dy - hr * 0.2, hr * 2.16, hr * 0.28), Paint()..color = RC.lavender);
      case 'glasses':
        canvas.drawArc(Rect.fromCircle(center: head, radius: hr * 1.02), math.pi * 1.05, math.pi * 0.9, true, hair);
        final g = Paint()..color = hair.color..style = PaintingStyle.stroke..strokeWidth = math.max(1.2, hr * 0.14);
        canvas.drawCircle(Offset(head.dx - hr * 0.42, head.dy + hr * 0.1), hr * 0.3, g);
        canvas.drawCircle(Offset(head.dx + hr * 0.42, head.dy + hr * 0.1), hr * 0.3, g);
      case 'bun' || 'curly':
        canvas.drawArc(Rect.fromCircle(center: head, radius: hr * 1.02), math.pi, math.pi, true, hair);
    }
  }

  @override
  bool shouldRepaint(AvatarPainter o) => o.silhouette != silhouette || o.role != role || o.ring != ring;
}

class _StudioPainter extends CustomPainter {
  _StudioPainter({required this.decisionOpen, required this.demoLit});
  final bool decisionOpen, demoLit;

  @override
  void paint(Canvas canvas, Size s) {
    Offset p(double x, double y) => Offset(x * s.width, y * s.height);
    // Zemin ve gece penceresi.
    canvas.drawRect(Offset.zero & s, Paint()..color = const Color(0xFF1A1C36));
    final win = Rect.fromLTRB(0, 0, s.width, s.height * 0.28);
    canvas.drawRect(win, Paint()..shader = ui.Gradient.linear(win.topCenter, win.bottomCenter, [const Color(0xFF332862), RC.window]));
    // Şehir silüeti: sabit, sakin; dekor metni itmez.
    final city = Path()..moveTo(0, win.bottom);
    final rnd = math.Random(7);
    var x = 0.0;
    while (x < s.width) {
      final w = s.width * (0.04 + rnd.nextDouble() * 0.06);
      final h = win.height * (0.25 + rnd.nextDouble() * 0.5);
      city
        ..lineTo(x, win.bottom - h)
        ..lineTo(x + w, win.bottom - h);
      x += w;
    }
    city
      ..lineTo(s.width, win.bottom)
      ..close();
    canvas.drawPath(city, Paint()..color = const Color(0xFF1F1A40));
    canvas.drawRect(Rect.fromLTWH(0, win.bottom, s.width, 3), Paint()..color = RC.inkLine);
    // Ay: tek ışık kaynağı, yumuşak.
    canvas.drawCircle(p(0.9, 0.08), s.height * 0.035, Paint()..color = const Color(0x55F2F1F8));

    // Koridor: açık, okunur bant.
    canvas.drawRect(Rect.fromLTRB(0, (corridorY - 0.035) * s.height, s.width, (corridorY + 0.035) * s.height),
        Paint()..color = const Color(0xFF22254A));

    // Sunum odası.
    final room = Rect.fromLTRB(presentationRoom.left * s.width, presentationRoom.top * s.height,
        presentationRoom.right * s.width, presentationRoom.bottom * s.height);
    canvas.drawRRect(RRect.fromRectAndRadius(room, const Radius.circular(8)),
        Paint()..color = demoLit ? RC.mint.withValues(alpha: 0.20) : const Color(0xFF20234A));
    canvas.drawRRect(RRect.fromRectAndRadius(room, const Radius.circular(8)),
        Paint()..color = demoLit ? RC.mint : RC.inkLine..style = PaintingStyle.stroke..strokeWidth = 1.5);
    final screen = Rect.fromCenter(center: room.center.translate(0, -room.height * 0.12), width: room.width * 0.6, height: room.height * 0.34);
    canvas.drawRRect(RRect.fromRectAndRadius(screen, const Radius.circular(3)), Paint()..color = demoLit ? RC.mint.withValues(alpha: 0.7) : RC.inkLine);

    // Masalar: aynı açı, gölge yumuşak. İş sahibi masası açık kararda kehribar.
    for (final e in deskPositions.entries) {
      final c = p(e.value.dx, e.value.dy + 0.085);
      final desk = Rect.fromCenter(center: c, width: s.width * 0.2, height: s.height * 0.06);
      final amber = e.key == 'owner' && decisionOpen;
      canvas.drawRRect(RRect.fromRectAndRadius(desk.shift(const Offset(0, 3)), const Radius.circular(5)), Paint()..color = const Color(0x55000000));
      canvas.drawRRect(RRect.fromRectAndRadius(desk, const Radius.circular(5)),
          Paint()..color = amber ? RC.amber.withValues(alpha: 0.85) : const Color(0xFF2E3260));
      if (amber) {
        canvas.drawCircle(c, s.width * 0.14, Paint()..color = RC.amber.withValues(alpha: 0.10));
      }
    }
  }

  @override
  bool shouldRepaint(_StudioPainter o) => o.decisionOpen != decisionOpen || o.demoLit != demoLit;
}

class _RoutePainter extends CustomPainter {
  _RoutePainter(this.snap, this.move);
  final Snapshot snap;
  final StageMove move;

  @override
  void paint(Canvas canvas, Size s) {
    final from = deskPositions[deskOf(snap, move.event.from)];
    final to = targetOf(snap, move.event);
    if (from == null || to == null) return;
    final color = switch (move.event.type) {
      'owner.decision_requested' => RC.amber,
      'work.consult_requested' => RC.lavender,
      _ => RC.mint,
    };
    final path = routeBetween(from, to, s);
    final metric = path.computeMetrics().first;
    // Kalan yol soluk, katedilen yol dolu: yön okunur.
    _dashed(canvas, path, Paint()..color = color.withValues(alpha: 0.35)..strokeWidth = 2..style = PaintingStyle.stroke);
    canvas.drawPath(metric.extractPath(0, metric.length * (move.arrived ? 1 : move.progress)),
        Paint()..color = color..strokeWidth = 3..style = PaintingStyle.stroke..strokeCap = StrokeCap.round);
    // Varış ucu: teslim rozeti için ok.
    final end = metric.getTangentForOffset(metric.length)!;
    final a = end.position;
    final dir = end.vector;
    final n = Offset(-dir.dy, dir.dx);
    canvas.drawPath(
        Path()
          ..moveTo(a.dx, a.dy)
          ..lineTo(a.dx - dir.dx * 9 + n.dx * 5, a.dy - dir.dy * 9 + n.dy * 5)
          ..lineTo(a.dx - dir.dx * 9 - n.dx * 5, a.dy - dir.dy * 9 - n.dy * 5)
          ..close(),
        Paint()..color = color.withValues(alpha: move.arrived ? 1 : 0.5));
  }

  void _dashed(Canvas c, Path p, Paint paint) {
    for (final m in p.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 10) {
        c.drawPath(m.extractPath(d, math.min(d + 5, m.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_RoutePainter o) => o.move.progress != move.progress || o.move.arrived != move.arrived || o.move.event.id != move.event.id;
}
