import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';

import '../data/models.dart';
import '../labels.dart';
import '../theme.dart';
import 'sprite_anim.dart';

/// Masa yerleri, 0..1 koordinatta (§04 Render). Sahne değişirse yalnız bu tablo.
const deskPositions = <String, Offset>{
  'lead': Offset(0.17, 0.42),
  'owner': Offset(0.83, 0.42),
  'dev': Offset(0.17, 0.80),
  'review': Offset(0.50, 0.80),
  'release': Offset(0.83, 0.80),
};
const presentationRoom = Rect.fromLTRB(0.36, 0.30, 0.64, 0.52);
const corridorY = 0.62;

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

/// İzometrik izdüşüm (yön A, yasin 2026-12-03): zemin ızgarası (gx, gy) 0..1 → sahne 0..1.
/// Eğim 2:1 dimetrik; arka köşe üstte ortada, duvarlar iki arka kenardan yükselir.
// _isoY = 0.31 × en/boy oranı (1,25): pikselde 2:1 eğim.
const _stageAspect = 1.25;
const _isoX = 0.62, _isoY = 0.3875, _backY = 0.12, _wallH = 0.2;
Offset isoPoint(double gx, double gy) => Offset(0.5 + (gx - gy) * _isoX, _backY + (gx + gy) * _isoY);

/// Masa geometrisi aktör kutusu ve boş masa için ortak: kutu genişliğine oranla.
const _deskHalfW = 0.40, _deskTopY = 0.70, _deskDepth = 0.08;

Size figureBox(double pin) => Size(pin * 1.7, pin * 1.55);

/// Ofis sahnesi. Statik katman (duvar, pencere, pano, zemin, boş masalar) RepaintBoundary içinde
/// bir kez çizilir; aktörler kendi RepaintBoundary'lerinde döngüyle canlanır (§04 Render).
/// Metin ve dokunma alanları widget ağacında; sahne ekran okuyucuya kapalı, liste açık.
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
    final occupied = {for (final a in visible) a.desk!};

    return AspectRatio(
      aspectRatio: _stageAspect,
      child: LayoutBuilder(builder: (context, c) {
        final size = Size(c.maxWidth, c.maxHeight);
        final pin = (size.width * 0.13).clamp(36.0, 52.0);
        return ClipRRect(
          borderRadius: BorderRadius.circular(RS.radius),
          child: Stack(children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: ExcludeSemantics(
                  child: CustomPaint(
                      painter: _StudioPainter(decisionOpen: decisionOpen, demoLit: demoLit, occupied: occupied, pin: pin)),
                ),
              ),
            ),
            if (move != null) Positioned.fill(child: ExcludeSemantics(child: CustomPaint(painter: _RoutePainter(snapshot, move!)))),
            // Anahtar şart: rota katmanı araya girince eleman sırası kayıyor, anahtarsız pin başka ajanın
            // kare oynatıcısını devralıyordu (Ada'nın yerinde Efe).
            for (final a in visible)
              KeyedSubtree(key: ValueKey('pin-${a.key}'), child: _positioned(size, deskPositions[a.desk]!, pin, _ActorPin(
                actor: a,
                state: snapshot.agentStates[a.key] ?? AgentState.unknown,
                size: pin,
                highlight: move != null && move!.arrived && deskOf(snapshot, move!.event.to) == a.desk,
                walking: move != null && !move!.arrived && move!.event.from == a.key,
                askingOwner: a.desk == 'owner' && decisionOpen,
                onTap: () => onActorTap(a),
              ))),
            if (move != null && !move!.arrived) _walker(size, pin, RM.of(context).reduce),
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

  // Kutu, masa merkezi masa noktasına oturacak şekilde yerleşir; dokunma alanı en az 88 pt geniş.
  Widget _positioned(Size s, Offset at, double pin, Widget child) {
    final box = figureBox(pin);
    final w = math.max(RS.minTouch * 2, box.width);
    return Positioned(left: at.dx * s.width - w / 2, top: at.dy * s.height - box.height * _deskTopY, width: w, child: child);
  }

  Widget _walker(Size s, double pin, bool reduce) {
    final from = deskPositions[deskOf(snapshot, move!.event.from)];
    final to = targetOf(snapshot, move!.event);
    if (from == null || to == null) return const SizedBox.shrink();
    final path = routeBetween(from, to, s);
    final metric = path.computeMetrics().first;
    final tan = metric.getTangentForOffset(metric.length * move!.progress)!;
    final actor = snapshot.actor(move!.event.from);
    final sprites = spritesFor(actor);
    if (sprites != null) {
      // Desk karesiyle aynı ölçek (iki dizide tuval aynı); ayak bağlantısı rota noktasına oturur.
      final sz = figureBox(pin).width * _deskHalfW * 2 / 0.75;
      return Positioned(
        left: tan.position.dx - sz / 2,
        top: tan.position.dy - sz,
        width: sz,
        height: sz,
        child: ExcludeSemantics(
          child: SpritePlayer(
            json: sprites,
            state: 'walking',
            walking: true,
            reduce: reduce,
            // Kareler sağa yürür; sola giderken yatay aynala (OKU_BENI).
            child: (a) => Transform.flip(flipX: tan.vector.dx < 0, child: rimmed(a)),
          ),
        ),
      );
    }
    final w = pin * 0.95, h = pin * 1.25;
    // Ayaklar rota üstünde; adım evresi yürüyüş ilerlemesinden, ayrı saat yok.
    return Positioned(
      left: tan.position.dx - w / 2,
      top: tan.position.dy - h * 0.94,
      width: w,
      height: h,
      child: ExcludeSemantics(
        child: artFor(actor) != null
            ? _WalkerArt(asset: artFor(actor)!, phase: move!.progress * metric.length / (pin * 0.9), facingLeft: tan.vector.dx < 0, carry: _eventColor(move!.event.type))
            : CustomPaint(
          painter: WalkerPainter(
            silhouette: actor?.silhouette,
            role: actor?.role ?? 'agent',
            phase: move!.progress * metric.length / (pin * 0.9),
            facingLeft: tan.vector.dx < 0,
            carry: _eventColor(move!.event.type),
          ),
        ),
      ),
    );
  }
}

Color _eventColor(String type) => switch (type) {
      'owner.decision_requested' => RC.amber,
      'work.consult_requested' => RC.lavender,
      _ => RC.mint,
    };

/// Ajanın masadaki pozu. Kanıta bağlı: yalnız sunucudaki ajan durumu ve açık karar.
enum Pose { typing, resting, stopped, unknown, raisingHand }

Pose poseFor(String state, {bool askingOwner = false}) {
  if (askingOwner) return Pose.raisingHand;
  return switch (state) {
    'active' => Pose.typing,
    'completed' => Pose.resting,
    'interrupted' => Pose.stopped,
    _ => Pose.unknown,
  };
}

/// Poz → `animasyon.json` durumu. Bilinmeyen durum soluk sabit "idle" karesiyle gösterilir.
String spriteState(Pose p) => switch (p) {
      Pose.typing => 'typing',
      Pose.resting || Pose.unknown => 'idle',
      Pose.stopped => 'stopped',
      Pose.raisingHand => 'decision',
    };

class _ActorPin extends StatefulWidget {
  const _ActorPin({
    required this.actor,
    required this.state,
    required this.size,
    required this.highlight,
    required this.walking,
    required this.askingOwner,
    required this.onTap,
  });
  final Actor actor;
  final AgentState state;
  final double size;
  final bool highlight, walking, askingOwner;
  final VoidCallback onTap;

  @override
  State<_ActorPin> createState() => _ActorPinState();
}

class _ActorPinState extends State<_ActorPin> with SingleTickerProviderStateMixin {
  // Tek döngü: yazma, nefes, el sallama aynı saatten. Hareketi Azalt'ta ya da durağan pozda saat durur.
  late final AnimationController _loop = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));

  Pose get _pose => poseFor(widget.state.state, askingOwner: widget.askingOwner);

  void _sync() {
    final moving = !RM.of(context).reduce && !widget.walking && (_pose == Pose.typing || _pose == Pose.raisingHand);
    if (moving && !_loop.isAnimating) {
      _loop.repeat();
    } else if (!moving && _loop.isAnimating) {
      _loop.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_ActorPin old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  /// Masa karesi masayı da taşır: kod masası çizilmez. Masa genişliği kod masasıyla aynı ölçekte
  /// (karede masa tuvalin ~%60-75'i; baş boyu diğer çizimlerle denk kalsın diye 0.75), alt kenarı kutunun altına oturur.
  Widget _deskSprite(Size box, String json, bool reduce) {
    final s = box.width * _deskHalfW * 2 / 0.75;
    final p = _pose;
    return Positioned(
      left: (box.width - s) / 2,
      top: box.height - s,
      width: s,
      height: s,
      child: Opacity(
        // Kanıt yoksa soluk: bilinmeyen durumda karakter "dinleniyor" gibi okunmasın.
        opacity: p == Pose.unknown ? 0.5 : 1,
        child: SpritePlayer(json: json, state: spriteState(p), reduce: reduce || p == Pose.unknown, child: rimmed),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final look = agentLook(widget.state.state);
    final rm = RM.of(context);
    final box = figureBox(widget.size);
    final label = widget.askingOwner ? 'senden karar bekliyor' : look.label;
    final art = artFor(widget.actor);
    final sprites = spritesFor(widget.actor);
    return Semantics(
      button: true,
      label: '${widget.actor.name}, ${roleTr(widget.actor.role)}, $label',
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(RS.radius),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: RS.minTouch, minWidth: RS.minTouch),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Stack(clipBehavior: Clip.none, children: [
              RepaintBoundary(
                child: SizedBox(
                  width: box.width,
                  height: box.height,
                  child: Stack(clipBehavior: Clip.none, children: [
                    if (sprites != null && !widget.walking)
                      _deskSprite(box, sprites, rm.reduce)
                    else if (art != null && !widget.walking)
                      Positioned.fill(child: _DeskArt(asset: art, pose: _pose, loop: _loop, reduce: rm.reduce)),
                    Positioned.fill(
                      child: CustomPaint(
                        painter: DeskFigurePainter(
                          silhouette: widget.actor.silhouette,
                          role: widget.actor.role,
                          // Yürürken masa boş kalır: kişi rotada, sandalye bekliyor.
                          pose: widget.walking ? null : _pose,
                          highlight: widget.highlight,
                          loop: _loop,
                          reduce: rm.reduce,
                          drawFigure: art == null,
                          deskInArt: sprites != null,
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
              Positioned(
                right: 0,
                top: box.height * 0.18,
                child: Container(
                  decoration: const BoxDecoration(color: RC.ink, shape: BoxShape.circle),
                  padding: const EdgeInsets.all(1),
                  child: Icon(widget.askingOwner ? Icons.front_hand_outlined : look.icon,
                      size: 15, color: widget.askingOwner ? RC.amber : look.color),
                ),
              ),
            ]),
            // Ad etiketi kendi koyu zemininde: masa (kehribar dahil) arkada kalsa da kontrast korunur.
            ExcludeSemantics(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(color: RC.ink.withValues(alpha: 0.9), borderRadius: BorderRadius.circular(6)),
                child: Text(widget.actor.name,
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

Color roleColor(String role) => switch (role) {
      'owner' => RC.amber,
      'lead' => RC.lavender,
      'reviewer' => const Color(0xFF9FD3F5),
      'release' => RC.mint,
      _ => const Color(0xFFE8C8B0),
    };

/// Siluet → ten tonu: aynı ajan her ekranda aynı görünür, rastgele değil.
Color skinFor(String? silhouette) => RC.skin[(silhouette ?? '').length % RC.skin.length];

/// İzometrik masa: üst yüz + iki ön yüz (ışık soldan). [c] masa merkezi, [hw] yarım genişlik.
void paintDesk(Canvas canvas, Offset c, double hw, double depth, {Color top = RC.deskTop}) {
  final hh = hw * 0.5;
  final l = c.translate(-hw, 0), r = c.translate(hw, 0), f = c.translate(0, hh), b = c.translate(0, -hh);
  canvas.drawPath(Path()..addPolygon([l, f, f.translate(0, depth), l.translate(0, depth)], true), Paint()..color = RC.deskLit);
  canvas.drawPath(Path()..addPolygon([f, r, r.translate(0, depth), f.translate(0, depth)], true), Paint()..color = RC.deskShade);
  canvas.drawPath(Path()..addPolygon([l, b, r, f], true), Paint()..color = top);
}

void _paintHead(Canvas canvas, Offset head, double hr, String? silhouette, {required bool eyesOpen, bool smile = false, bool down = false}) {
  final hair = Paint()..color = RC.hair;
  switch (silhouette) {
    case 'bun':
      canvas.drawCircle(head.translate(0, -hr * 1.1), hr * 0.45, hair);
    case 'curly':
      for (final dx in [-0.8, 0.0, 0.8]) {
        canvas.drawCircle(head.translate(dx * hr, -hr * 0.72), hr * 0.48, hair);
      }
  }
  canvas.drawCircle(head, hr, Paint()..color = skinFor(silhouette));
  final top = Rect.fromCircle(center: head, radius: hr * 1.03);
  switch (silhouette) {
    case 'cap':
      canvas.drawArc(top, math.pi, math.pi, true, hair);
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(head.dx - hr * 0.2, head.dy - hr * 0.14, hr * 1.35, hr * 0.24), Radius.circular(hr * 0.1)), hair);
    case 'beanie':
      canvas.drawArc(Rect.fromCircle(center: head, radius: hr * 1.08), math.pi, math.pi, true, Paint()..color = RC.lavender);
      canvas.drawRect(Rect.fromLTWH(head.dx - hr * 1.08, head.dy - hr * 0.22, hr * 2.16, hr * 0.26), hair);
    case 'glasses':
      canvas.drawArc(top, math.pi * 1.05, math.pi * 0.9, true, hair);
    default:
      canvas.drawArc(top, math.pi * 1.02, math.pi * 0.96, true, hair);
  }
  final ey = head.dy + hr * (down ? 0.32 : 0.14);
  final ex = hr * 0.38;
  final eye = Paint()..color = RC.hair..strokeWidth = math.max(1.2, hr * 0.12)..strokeCap = StrokeCap.round;
  for (final sx in [-1.0, 1.0]) {
    final p = Offset(head.dx + sx * ex, ey);
    if (eyesOpen) {
      canvas.drawCircle(p, math.max(1.1, hr * 0.1), eye);
    } else {
      canvas.drawLine(p.translate(-hr * 0.1, 0), p.translate(hr * 0.1, 0), eye);
    }
  }
  if (silhouette == 'glasses') {
    final g = Paint()..color = RC.hair..style = PaintingStyle.stroke..strokeWidth = math.max(1.0, hr * 0.1);
    canvas.drawCircle(Offset(head.dx - ex, ey), hr * 0.27, g);
    canvas.drawCircle(Offset(head.dx + ex, ey), hr * 0.27, g);
  }
  if (smile) {
    canvas.drawArc(Rect.fromCenter(center: Offset(head.dx, head.dy + hr * 0.42), width: hr * 0.5, height: hr * 0.3), 0.2, math.pi - 0.4, false,
        Paint()..color = RC.hair..style = PaintingStyle.stroke..strokeWidth = math.max(1.0, hr * 0.09)..strokeCap = StrokeCap.round);
  }
}

/// Masadaki karakter: iri baş, kısa gövde, dizüstü önünde. Pozlar sunucu durumundan (Pose).
/// Saat [loop] ise repaint dinleyicisi: widget yeniden kurulmaz, yalnız bu katman boyanır.
class DeskFigurePainter extends CustomPainter {
  DeskFigurePainter(
      {this.silhouette, required this.role, required this.pose, this.highlight = false, required this.loop, this.reduce = false, this.drawFigure = true, this.deskInArt = false})
      : super(repaint: loop);
  /// true: kare dizisi masayı da çiziyor; burada yalnız vurgu (masa boşken kod masası durur).
  final bool deskInArt;
  /// false: karakter çizimi (ChatGPT stil sayfası) masanın arkasında ayrı katman; burada yalnız masa ve dizüstü.
  final bool drawFigure;
  final String? silhouette;
  final String role;
  final Pose? pose; // null = masa boş (ajan rotada)
  final bool highlight, reduce;
  final Animation<double> loop;

  @override
  void paint(Canvas canvas, Size s) {
    final t = loop.value;
    final w = s.width, h = s.height, cx = w / 2;
    final deskC = Offset(cx, h * _deskTopY);
    final hw = w * _deskHalfW;
    if (highlight) {
      canvas.drawOval(Rect.fromCenter(center: deskC.translate(0, h * 0.12), width: w * 0.98, height: h * 0.34),
          Paint()..color = RC.mint.withValues(alpha: 0.22));
    }
    final p = pose;
    if (p != null && deskInArt) return;
    if (p == null) {
      paintDesk(canvas, deskC, hw, h * _deskDepth);
      return;
    }
    if (!drawFigure) {
      paintDesk(canvas, deskC, hw, h * _deskDepth);
      if (p == Pose.typing) {
        canvas.drawOval(Rect.fromCenter(center: Offset(cx, h * 0.69), width: w * 0.44, height: h * 0.1), Paint()..color = RC.mint.withValues(alpha: 0.25));
      }
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, h * 0.585), width: w * 0.32, height: h * 0.16), Radius.circular(w * 0.02)),
          Paint()..color = p == Pose.stopped ? RC.inkLine : RC.laptop);
      return;
    }
    if (p == Pose.unknown) canvas.saveLayer(Offset.zero & s, Paint()..color = const Color(0x80FFFFFF));
    final wave = math.sin(t * math.pi * 2);
    final bob = p == Pose.typing && !reduce ? math.sin(t * math.pi * 4) * h * 0.008 : 0.0;
    final slump = p == Pose.stopped ? h * 0.03 : 0.0;
    final lean = p == Pose.resting ? -h * 0.015 : 0.0;
    final hr = w * 0.19;
    final head = Offset(cx, h * 0.22 + bob + slump + lean);
    final shoulderY = h * 0.42 + slump;
    final body = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, h * 0.52 + slump), width: w * 0.36, height: h * 0.30), Radius.circular(w * 0.12));
    final bodyPaint = Paint()..color = roleColor(role);
    canvas.drawRRect(body, bodyPaint);

    final armPaint = Paint()..color = roleColor(role)..strokeWidth = w * 0.075..strokeCap = StrokeCap.round;
    final skin = Paint()..color = skinFor(silhouette);
    // Yazarken eller sırayla iner (4 vuruş/döngü); dinlenirken eller masada sabit.
    final tap = p == Pose.typing && !reduce ? h * 0.018 : 0.0;
    final handL = Offset(cx - w * 0.21, h * 0.62 + (math.sin(t * math.pi * 8) > 0 ? tap : 0));
    final handR = Offset(cx + w * 0.21, h * 0.62 + (math.sin(t * math.pi * 8) <= 0 ? tap : 0));
    canvas.drawLine(Offset(cx - w * 0.16, shoulderY), handL, armPaint);
    if (p != Pose.raisingHand) canvas.drawLine(Offset(cx + w * 0.16, shoulderY), handR, armPaint);

    _paintHead(canvas, head, hr, silhouette,
        eyesOpen: p != Pose.stopped && !(t > 0.47 && t < 0.5), smile: p == Pose.resting || p == Pose.raisingHand, down: p == Pose.stopped);

    paintDesk(canvas, deskC, hw, h * _deskDepth);
    // Dizüstü: kapak sırtı izleyiciye dönük; açıkken ekran ışığı masaya düşer.
    final lid = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, h * 0.585), width: w * 0.32, height: h * 0.16), Radius.circular(w * 0.02));
    if (p == Pose.typing) {
      canvas.drawOval(Rect.fromCenter(center: Offset(cx, h * 0.69), width: w * 0.44, height: h * 0.1), Paint()..color = RC.mint.withValues(alpha: 0.25));
    }
    canvas.drawRRect(lid, Paint()..color = p == Pose.stopped ? RC.inkLine : RC.laptop);
    canvas.drawCircle(handL, w * 0.045, skin);
    if (p != Pose.raisingHand) canvas.drawCircle(handR, w * 0.045, skin);

    if (p == Pose.raisingHand) {
      // El kaldırma: iş sahibine soru var; hafif sallanma, Hareketi Azalt'ta sabit.
      final a = reduce ? 0.0 : wave * 0.18;
      final shoulder = Offset(cx + w * 0.16, shoulderY);
      final hand = shoulder + Offset(math.sin(0.5 + a) * h * 0.32, -math.cos(0.5 + a) * h * 0.32);
      canvas.drawLine(shoulder, hand, armPaint);
      canvas.drawCircle(hand, w * 0.05, skin);
    }
    if (p == Pose.unknown) canvas.restore();
  }

  @override
  bool shouldRepaint(DeskFigurePainter o) =>
      o.silhouette != silhouette || o.role != role || o.pose != pose || o.highlight != highlight || o.reduce != reduce || o.loop != loop || o.drawFigure != drawFigure || o.deskInArt != deskInArt;
}

/// Stil sayfası çizimi (yasin 2026-12-03, ChatGPT): aktör → `assets/ofis/<ad>.png`. Siluet anahtarı
/// koddaki figürle aynı; çizimi olmayan aktör kod figürüne düşer. Kare dizileri gelince masada poz kareleri.
String? artFor(Actor? a) {
  if (a == null) return null;
  if (a.role == 'owner') return 'assets/ofis/sen.png';
  return switch (a.silhouette) {
    'bun' => 'assets/ofis/ada.png',
    'curly' => 'assets/ofis/efe.png',
    'glasses' => 'assets/ofis/deniz.png',
    'beanie' => 'assets/ofis/mert.png',
    _ => null,
  };
}

/// Çizimin etrafına ince açık kenar: koyu saç ve pantolon lacivert zeminde kaybolmasın.
Widget rimmed(String asset, {BoxFit fit = BoxFit.contain, Alignment alignment = Alignment.topCenter}) => Stack(fit: StackFit.passthrough, children: [
      ImageFiltered(
        imageFilter: ui.ImageFilter.blur(sigmaX: 1.6, sigmaY: 1.6),
        child: Image.asset(asset, fit: fit, alignment: alignment, gaplessPlayback: true, color: RC.text.withValues(alpha: 0.55), colorBlendMode: BlendMode.srcIn),
      ),
      Image.asset(asset, fit: fit, alignment: alignment, gaplessPlayback: true),
    ]);

/// Masanın arkasındaki çizim: üst gövde masanın üstünde görünür, alt kısmı masa örter.
/// Poz kareleri gelene dek hareket yalnız nefes/yazma salınımı; durum rozeti ve dizüstü ışığı anlamı taşır.
class _DeskArt extends StatelessWidget {
  const _DeskArt({required this.asset, required this.pose, required this.loop, required this.reduce});
  final String asset;
  final Pose pose;
  final Animation<double> loop;
  final bool reduce;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final h = c.maxHeight;
        Widget img = rimmed(asset);
        if (pose == Pose.stopped || pose == Pose.unknown) {
          img = Opacity(opacity: pose == Pose.unknown ? 0.5 : 0.8, child: img);
        }
        return ClipRect(
          clipper: _AboveDesk(),
          child: AnimatedBuilder(
            animation: loop,
            child: img,
            builder: (context, child) {
              final t = loop.value;
              final dy = reduce ? 0.0 : switch (pose) {
                Pose.typing => math.sin(t * math.pi * 8).abs() * h * 0.012,
                Pose.raisingHand => -math.sin(t * math.pi * 2).abs() * h * 0.03,
                _ => 0.0,
              };
              final slump = pose == Pose.stopped ? h * 0.04 : 0.0;
              return Transform.translate(
                offset: Offset(0, h * 0.02 + dy + slump),
                child: Align(alignment: Alignment.topCenter, child: SizedBox(height: h * 1.25, child: child)),
              );
            },
          ),
        );
      });
}

/// Çizim masanın ön köşesinin altına taşmaz (bacaklar masa içinden görünmesin).
class _AboveDesk extends CustomClipper<Rect> {
  @override
  Rect getClip(Size s) => Rect.fromLTRB(-s.width, -s.height, s.width * 2, s.height * (_deskTopY + 0.05));
  @override
  bool shouldReclip(_AboveDesk old) => false;
}

/// Rotadaki çizim: adım evresinde hafif zıplama, olay renginde kart elde.
class _WalkerArt extends StatelessWidget {
  const _WalkerArt({required this.asset, required this.phase, required this.facingLeft, required this.carry});
  final String asset;
  final double phase;
  final bool facingLeft;
  final Color carry;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth, h = c.maxHeight;
        final hop = math.sin(phase * math.pi).abs() * h * 0.04;
        return Stack(clipBehavior: Clip.none, children: [
          Positioned(
            left: w * 0.2, right: w * 0.2, bottom: 0,
            child: Container(height: h * 0.06, decoration: const BoxDecoration(color: RC.shadow, borderRadius: BorderRadius.all(Radius.elliptical(40, 8)))),
          ),
          Positioned.fill(
            bottom: h * 0.03 + hop,
            top: -hop,
            child: Transform.flip(flipX: facingLeft, child: rimmed(asset, alignment: Alignment.bottomCenter)),
          ),
          Positioned(
            left: facingLeft ? 0 : null,
            right: facingLeft ? null : 0,
            top: h * 0.45 - hop,
            child: Container(
              width: w * 0.32,
              height: h * 0.16,
              decoration: BoxDecoration(color: carry, borderRadius: BorderRadius.circular(3), border: Border.all(color: RC.ink, width: 1.5)),
            ),
          ),
        ]);
      });
}

/// Rotadaki karakter: yürür ve olayın rengiyle bir kart taşır (devir = kartı teslim etmek).
class WalkerPainter extends CustomPainter {
  WalkerPainter({this.silhouette, required this.role, required this.phase, required this.facingLeft, required this.carry});
  final String? silhouette;
  final String role;
  final double phase; // adım sayısı
  final bool facingLeft;
  final Color carry;

  @override
  void paint(Canvas canvas, Size s) {
    final w = s.width, h = s.height, cx = w / 2;
    final swing = math.sin(phase * math.pi);
    canvas.drawOval(Rect.fromCenter(center: Offset(cx, h * 0.95), width: w * 0.6, height: h * 0.07), Paint()..color = RC.shadow);
    final leg = Paint()..color = RC.hair..strokeWidth = w * 0.11..strokeCap = StrokeCap.round;
    final hip = h * 0.70;
    canvas.drawLine(Offset(cx - w * 0.08, hip), Offset(cx - w * 0.08 + swing * w * 0.12, h * 0.92), leg);
    canvas.drawLine(Offset(cx + w * 0.08, hip), Offset(cx + w * 0.08 - swing * w * 0.12, h * 0.92), leg);
    final color = roleColor(role);
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(cx - w * 0.2, h * 0.40, cx + w * 0.2, h * 0.74), Radius.circular(w * 0.14)), Paint()..color = color);
    final arm = Paint()..color = color..strokeWidth = w * 0.09..strokeCap = StrokeCap.round;
    final dir = facingLeft ? -1.0 : 1.0;
    canvas.drawLine(Offset(cx - dir * w * 0.18, h * 0.46), Offset(cx - dir * w * 0.22 - swing * w * 0.08, h * 0.64), arm);
    // Kart taşıyan kol öne uzanır; kart yön gösterir.
    final hand = Offset(cx + dir * w * 0.3, h * 0.56);
    canvas.drawLine(Offset(cx + dir * w * 0.18, h * 0.46), hand, arm);
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: hand.translate(dir * w * 0.06, -h * 0.04), width: w * 0.26, height: h * 0.16), Radius.circular(w * 0.03)),
        Paint()..color = carry);
    _paintHead(canvas, Offset(cx, h * 0.25 + swing.abs() * h * -0.01), w * 0.24, silhouette, eyesOpen: true);
  }

  @override
  bool shouldRepaint(WalkerPainter o) => o.phase != phase || o.facingLeft != facingLeft || o.carry != carry || o.silhouette != silhouette;
}

class _StudioPainter extends CustomPainter {
  _StudioPainter({required this.decisionOpen, required this.demoLit, required this.occupied, required this.pin});
  final bool decisionOpen, demoLit;
  final Set<String> occupied;
  final double pin;

  @override
  void paint(Canvas canvas, Size s) {
    Offset px(Offset f) => Offset(f.dx * s.width, f.dy * s.height);
    final back = px(isoPoint(0, 0)), left = px(isoPoint(0, 1)), right = px(isoPoint(1, 0));
    final up = Offset(0, -_wallH * s.height);
    canvas.drawRect(Offset.zero & s, Paint()..color = RC.ink);

    // Zemin: duvarların altında kalan her yer; ızgara iki izometrik eksende, soluk.
    canvas.drawPath(Path()..addPolygon([back, right, Offset(right.dx, s.height * 1.2), Offset(left.dx, s.height * 1.2), left], true),
        Paint()..color = RC.floor);
    final grid = Paint()..color = RC.floorLine..strokeWidth = 1;
    for (var i = 1; i < 10; i++) {
      final a = Offset.lerp(back, left, i / 6)!, b = Offset.lerp(back, right, i / 6)!;
      canvas.drawLine(a, a + (right - back) * 2, grid);
      canvas.drawLine(b, b + (left - back) * 2, grid);
    }

    // Duvarlar: sol aydınlık, sağ gölgede; süpürgelik ince çizgi.
    canvas.drawPath(Path()..addPolygon([left, back, back + up, left + up], true), Paint()..color = RC.wallLit);
    canvas.drawPath(Path()..addPolygon([back, right, right + up, back + up], true), Paint()..color = RC.wallShade);
    final base = Paint()..color = RC.inkLine..strokeWidth = 2;
    canvas.drawLine(left, back, base);
    canvas.drawLine(back, right, base);

    Offset onWall(Offset from, Offset to, double a, double hf) => Offset.lerp(from, to, a)! + up * hf;
    Path quad(Offset from, Offset to, double a0, double a1, double h0, double h1) => Path()
      ..addPolygon([onWall(from, to, a0, h0), onWall(from, to, a1, h0), onWall(from, to, a1, h1), onWall(from, to, a0, h1)], true);

    // Sol duvar: iki gece penceresi (sahnede tek gradyan burada).
    for (final a in [0.18, 0.52]) {
      final win = quad(back, left, a, a + 0.24, 0.28, 0.86);
      final r = win.getBounds();
      canvas.drawPath(win, Paint()..shader = ui.Gradient.linear(r.topCenter, r.bottomCenter, [const Color(0xFF332862), RC.window]));
      canvas.drawPath(win, Paint()..color = RC.inkLine..style = PaintingStyle.stroke..strokeWidth = 2);
    }
    // Sağ duvar: sprint panosu, üç sütun yapışkan kart (yazısız süs; durum yazısı widget'ta).
    final board = quad(back, right, 0.16, 0.62, 0.22, 0.86);
    canvas.drawPath(board, Paint()..color = RC.board);
    canvas.drawPath(board, Paint()..color = RC.inkLine..style = PaintingStyle.stroke..strokeWidth = 2);
    const notes = [
      [RC.lavender, RC.lavender, RC.lavender],
      [RC.mint, RC.mint],
      [RC.amber],
    ];
    for (var col = 0; col < 3; col++) {
      for (var row = 0; row < notes[col].length; row++) {
        final a = 0.19 + col * 0.14;
        final hf = 0.74 - row * 0.17;
        canvas.drawPath(quad(back, right, a, a + 0.09, hf - 0.11, hf), Paint()..color = notes[col][row].withValues(alpha: 0.85));
      }
    }

    // Sunum köşesi: halı + ayaklı ekran; demo hazırsa ekran nane.
    final room = px(presentationRoom.center);
    final rw = presentationRoom.width * s.width * 0.55;
    canvas.drawPath(Path()..addPolygon([room.translate(-rw, 0), room.translate(0, -rw * 0.5), room.translate(rw, 0), room.translate(0, rw * 0.5)], true),
        Paint()..color = demoLit ? RC.mint.withValues(alpha: 0.22) : RC.inkRaised);
    final screen = Rect.fromCenter(center: room.translate(0, -rw * 0.55), width: rw * 1.1, height: rw * 0.62);
    canvas.drawLine(screen.bottomCenter, room.translate(0, -rw * 0.1), Paint()..color = RC.inkLine..strokeWidth = 3);
    canvas.drawRRect(RRect.fromRectAndRadius(screen, const Radius.circular(3)), Paint()..color = demoLit ? RC.mint.withValues(alpha: 0.8) : RC.inkLine);

    // Bitkiler: iki köşe, sakin yeşil.
    for (final f in [const Offset(0.05, 0.62), const Offset(0.95, 0.62)]) {
      final c = px(f);
      final r = pin * 0.16;
      canvas.drawCircle(c.translate(-r * 0.7, -r * 1.6), r, Paint()..color = RC.leaf);
      canvas.drawCircle(c.translate(r * 0.7, -r * 1.7), r, Paint()..color = RC.leaf);
      canvas.drawCircle(c.translate(0, -r * 2.4), r, Paint()..color = RC.leaf);
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: c.translate(0, -r * 0.5), width: r * 1.6, height: r * 1.4), Radius.circular(r * 0.3)),
          Paint()..color = RC.pot);
    }

    // Masalar: dolu olanlar aktörle birlikte çizilir; burada zemin gölgesi, iş sahibi ışığı ve boş masalar.
    final box = figureBox(pin);
    for (final e in deskPositions.entries) {
      final c = px(e.value);
      canvas.drawOval(Rect.fromCenter(center: c.translate(0, box.height * 0.16), width: box.width * 0.95, height: box.height * 0.3), Paint()..color = RC.shadow);
      if (e.key == 'owner' && decisionOpen) {
        canvas.drawOval(Rect.fromCenter(center: c.translate(0, box.height * 0.1), width: box.width * 1.5, height: box.height * 0.7),
            Paint()..color = RC.amber.withValues(alpha: 0.24));
      }
      if (!occupied.contains(e.key)) paintDesk(canvas, c, box.width * _deskHalfW, box.height * _deskDepth);
    }
  }

  @override
  bool shouldRepaint(_StudioPainter o) =>
      o.decisionOpen != decisionOpen || o.demoLit != demoLit || o.pin != pin || !setEquals(o.occupied, occupied);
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
    final color = _eventColor(move.event.type);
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
