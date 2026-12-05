import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../data/models.dart';
import '../labels.dart';
import '../theme.dart';
import 'desk_light.dart';

/// Masa bağlantı noktaları (masanın alt kenarı), 0..1 koordinatta. Kaynak: `assets/ofis/ekip.json`
/// `room.suggestedDeskAnchorsPx` (oda 2000×1600; yasin'in ChatGPT paketi, 2026-12-03). Rol → o rolün
/// karakteri: lider Ada, geliştirici Efe, inceleme Deniz, yayın Mert, iş sahibi Sen.
/// `sprite_test` bu tablonun JSON'la aynı kaldığını kilitler; sahne değişirse önce JSON, sonra burası.
const deskPositions = <String, Offset>{
  'lead': Offset(0.185, 0.64375),
  'dev': Offset(0.415, 0.6),
  'review': Offset(0.75, 0.63125),
  'release': Offset(0.32, 0.88125),
  'owner': Offset(0.66, 0.865625),
};
/// Sunum ekranının önündeki halı (oda görselinde x 880–1580, y 530–740 px). Demo rotası buraya gider.
const presentationRoom = Rect.fromLTRB(0.44, 0.33, 0.79, 0.46);
/// İki masa sırası arasındaki boş zemin; rota masadan buraya iner, boyunca yürür, alıcı masaya çıkar.
const corridorY = 0.70;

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

/// Oturma düzeni: masayı rol değil aktif thread belirler (yasin 2026-12-04). Masası (desk) dolu her aktör aktiftir;
/// sahip kendi masasında kalır, diğerleri sırayla boş masalara oturur. Odadaki masalar yetmezse sahne uzaklaşır:
/// herkes zemine ızgarayla dizilir ve karakterler [scale] kadar küçülür.
class Seating {
  const Seating(this.at, this.scale);
  final Map<String, Offset> at;
  final double scale;
  bool get zoomed => scale < 1;
}

/// Izgaranın oturduğu zemin (oda görselinde pencere ve pano altı).
const _floor = Rect.fromLTRB(0.10, 0.56, 0.90, 0.95);
/// Odadaki masalar arası en dar aralık (lead–release, dev–review): ızgara hücresi bundan darsa karakter küçülür.
const _deskGap = Size(0.23, 0.28);

Seating seatingOf(Snapshot s) {
  bool isOwner(Actor a) => a.role == 'owner' || a.desk == 'owner';
  final active = s.actors.where((a) => a.desk != null).toList();
  final owner = active.where(isOwner).firstOrNull;
  final others = active.where((a) => !isOwner(a)).toList();
  final slots = [for (final k in const ['lead', 'dev', 'review', 'release', 'owner']) if (k != 'owner' || owner == null) deskPositions[k]!];
  if (others.length <= slots.length) {
    return Seating({
      if (owner != null) owner.key: deskPositions['owner']!,
      for (var i = 0; i < others.length; i++) others[i].key: slots[i],
    }, 1);
  }
  final all = [?owner, ...others];
  final cols = math.max(3, (math.sqrt(all.length * 1.6)).ceil());
  final rows = (all.length / cols).ceil();
  final w = _floor.width / cols, h = _floor.height / rows;
  return Seating({
    for (var i = 0; i < all.length; i++)
      all[i].key: Offset(_floor.left + w * (i % cols + 0.5), _floor.top + h * (i ~/ cols + 1)),
  }, math.min(1, math.min(w / _deskGap.width, h / _deskGap.height)));
}

Offset? seatOf(Snapshot s, String? actorKey) {
  if (actorKey == null) return null;
  final at = seatingOf(s).at;
  if (actorKey == 'owner') return at[s.actors.where((a) => a.role == 'owner' || a.desk == 'owner').firstOrNull?.key] ?? deskPositions['owner'];
  return at[actorKey];
}

Offset? targetOf(Snapshot s, RelayEvent e) {
  // Demo sunum odasına gider; karar iş sahibi masasına (§04 Karar, Demo).
  if (e.type == 'demo.ready') return presentationRoom.center;
  return seatOf(s, e.to);
}

/// Oda görseli 2000×1600: sahne aynı oranda, görsel kırpılmadan oturur.
const _stageAspect = 1.25;

/// Masa geometrisi aktör kutusu ve boş masa için ortak: kutu genişliğine oranla.
const _deskHalfW = 0.40;

Size figureBox(double pin) => Size(pin * 1.7, pin * 1.55);

/// Masa karesinin kenarı: karede masa tuvalin ~%60-75'i. Masada insan yok (2026-12-04): masa sahnenin
/// öznesi, ekranı okunsun diye 1.3 kat büyük.
double spriteSide(double pin) => figureBox(pin).width * _deskHalfW * 2 / 0.75 * 1.3;

/// Masa bağlantısı (`anchorsPx.desk` 984/1024): boş masa karesi bu noktadan oturur.
const _deskAnchorY = 984 / 1024;
const emptyDeskAsset = 'assets/ofis/oda/masa_bos.png';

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
    final seats = seatingOf(snapshot);
    final visible = snapshot.actors.where((a) => seats.at.containsKey(a.key)).toList();
    final used = seats.at.values.toSet();
    final ownerSeat = seatOf(snapshot, 'owner')!;

    return AspectRatio(
      aspectRatio: _stageAspect,
      child: LayoutBuilder(builder: (context, c) {
        final size = Size(c.maxWidth, c.maxHeight);
        // Pin sahneyle ölçeklenir (üst sınır yok): karakter karesi odaya göre aynı boyda kalsın, tablette de.
        final pin = math.max(36.0, size.width * 0.138) * seats.scale;
        return ClipRRect(
          borderRadius: BorderRadius.circular(RS.radius),
          child: Stack(children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: ExcludeSemantics(
                  // Oda katmanı: sunum ekranı yalnız gerçek demo hazır sinyaliyle açık görsele geçer.
                  child: Image.asset(demoLit ? 'assets/ofis/oda/oda_sunum_acik.jpg' : 'assets/ofis/oda/oda.jpg',
                      fit: BoxFit.fill, gaplessPlayback: true),
                ),
              ),
            ),
            // Karar açıkken iş sahibi masasının altında kehribar ışık; anlamı rozet ve şerit de taşır.
            if (decisionOpen) _glow(size, ownerSeat, pin),
            if (!seats.zoomed)
              for (final d in deskPositions.values)
                if (!used.contains(d)) _emptyDesk(size, d, pin),
            if (move != null) Positioned.fill(child: ExcludeSemantics(child: CustomPaint(painter: _RoutePainter(snapshot, move!)))),
            // Anahtar şart: rota katmanı araya girince eleman sırası kayıyor, anahtarsız pin başka ajanın
            // kare oynatıcısını devralıyordu (Ada'nın yerinde Efe).
            for (final a in visible)
              KeyedSubtree(key: ValueKey('pin-${a.key}'), child: _positioned(size, seats.at[a.key]!, pin, _ActorPin(
                actor: a,
                state: snapshot.agentStates[a.key] ?? AgentState.unknown,
                size: pin,
                highlight: move != null && move!.arrived && targetOf(snapshot, move!.event) == seats.at[a.key],
                walking: move != null && !move!.arrived && move!.event.from == a.key,
                askingOwner: (seats.at[a.key] == ownerSeat && decisionOpen) || a.waiting != null,
                papers: seats.at[a.key] == ownerSeat ? snapshot.decisions.where((d) => d.isOpen).length : 0,
                onTap: () => onActorTap(a),
              ))),
            if (move != null && !move!.arrived) _walker(size, pin, RM.of(context).reduce),
            Positioned(
              left: presentationRoom.left * size.width,
              // Halının ortasında: büyüyen masa ekranları alt kenardaki etiketi örtüyordu.
              top: presentationRoom.center.dy * size.height,
              width: presentationRoom.width * size.width,
              child: ExcludeSemantics(
                child: Text(demoLit ? 'Sunum hazır' : 'Sunum odası',
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: demoLit ? RC.mint : RC.textMuted)),
              ),
            ),
          ]),
        );
      }),
    );
  }

  // Kutunun altı masanın bağlantı noktasına oturur (ad etiketi altına taşar); dokunma alanı en az 88 pt geniş.
  Widget _positioned(Size s, Offset at, double pin, Widget child) {
    final box = figureBox(pin);
    final w = math.max(RS.minTouch * 2, box.width);
    return Positioned(left: at.dx * s.width - w / 2, top: at.dy * s.height - box.height, width: w, child: child);
  }

  /// Masada kimse yok: paketteki boş masa görseli, karakter karesiyle aynı ölçek ve bağlantı.
  Widget _emptyDesk(Size s, Offset at, double pin) {
    final sz = spriteSide(pin);
    return Positioned(
      left: at.dx * s.width - sz / 2,
      top: at.dy * s.height - sz * _deskAnchorY,
      width: sz,
      height: sz,
      child: const ExcludeSemantics(child: Image(image: AssetImage(emptyDeskAsset))),
    );
  }

  Widget _glow(Size s, Offset at, double pin) {
    final sz = spriteSide(pin);
    return Positioned(
      left: at.dx * s.width - sz * 0.55,
      top: at.dy * s.height - sz * 0.22,
      width: sz * 1.1,
      height: sz * 0.34,
      child: ExcludeSemantics(
        child: DecoratedBox(
            decoration: BoxDecoration(color: RC.amber.withValues(alpha: 0.28), borderRadius: const BorderRadius.all(Radius.elliptical(200, 60)))),
      ),
    );
  }

  Widget _walker(Size s, double pin, bool reduce) {
    final from = seatOf(snapshot, move!.event.from);
    final to = targetOf(snapshot, move!.event);
    if (from == null || to == null) return const SizedBox.shrink();
    final path = routeBetween(from, to, s);
    final metric = path.computeMetrics().first;
    final tan = metric.getTangentForOffset(metric.length * move!.progress)!;
    // İnsan yürümez: olayın renginde paket rota boyunca süzülür (devir = işin el değiştirmesi).
    final sz = pin * 0.62;
    return Positioned(
      left: tan.position.dx - sz / 2,
      top: tan.position.dy - sz * 0.9,
      width: sz,
      height: sz,
      child: ExcludeSemantics(
        child: CustomPaint(painter: PacketPainter(_eventColor(move!.event.type), reduce ? 0 : move!.progress * metric.length / (pin * 1.4))),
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
    this.papers = 0,
  });
  final Actor actor;
  final AgentState state;
  final double size;
  final bool highlight, walking, askingOwner;
  final VoidCallback onTap;
  final int papers;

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

  @override
  Widget build(BuildContext context) {
    final look = agentLook(widget.state.state);
    final box = figureBox(widget.size);
    final label = widget.actor.waitingLabel ?? (widget.askingOwner ? 'senden karar bekliyor' : look.label);
    final side = spriteSide(widget.size);
    final isOwner = widget.papers > 0 || widget.actor.role == 'owner';
    final target = (widget.actor.activity['target'] as String?)?.split('/').last;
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
                    // İnsan yok (yasin 2026-12-04, yön B): boş masa görseli + durumu söyleyen ekran ve ışık.
                    Positioned(
                      left: (box.width - side) / 2,
                      top: box.height - side * _deskAnchorY,
                      width: side,
                      height: side,
                      child: Stack(fit: StackFit.expand, children: [
                        const Image(image: AssetImage(emptyDeskAsset)),
                        Opacity(
                          // Kanıt yoksa soluk: bilinmeyen durum "bitti" gibi okunmasın.
                          opacity: _pose == Pose.unknown ? 0.5 : 1,
                          child: CustomPaint(
                            painter: DeskLightPainter(
                              // Devir yolda: ekran işi gönderdiği anı gösterir, yazma durur.
                              pose: widget.walking ? Pose.resting : _pose,
                              loop: _loop,
                              highlight: widget.highlight,
                              paperCount: widget.papers,
                            ),
                          ),
                        ),
                      ]),
                    ),
                  ]),
                ),
              ),
            ]),
            // Ad etiketi kendi koyu zemininde: masa (kehribar dahil) arkada kalsa da kontrast korunur.
            ExcludeSemantics(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(color: RC.ink.withValues(alpha: 0.9), borderRadius: BorderRadius.circular(6)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  // Durum ikonu adın yanında: ışık rengi tek sinyal kalmasın (havada süzülen rozet yerine).
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(widget.askingOwner || widget.papers > 0 ? Icons.front_hand_outlined : look.icon,
                        size: 14, color: widget.askingOwner || widget.papers > 0 ? RC.amber : look.color),
                    const SizedBox(width: RS.xs),
                    Flexible(
                      child: Text(isOwner ? 'Onay' : widget.actor.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelMedium?.copyWith(color: RC.text, fontWeight: FontWeight.w600)),
                    ),
                  ]),
                  // Ekranda ne açık: son dokunulan dosya (yol değil, ad). Not ve ayrıntı masaya dokununca.
                  if (!isOwner && target != null)
                    Text(target,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: moodColor(_pose))),
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _RoutePainter extends CustomPainter {
  _RoutePainter(this.snap, this.move);
  final Snapshot snap;
  final StageMove move;

  @override
  void paint(Canvas canvas, Size s) {
    final from = seatOf(snap, move.event.from);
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
