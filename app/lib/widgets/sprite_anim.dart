import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../data/models.dart';

/// Kare dizisi animasyonu (yasin 2026-12-03, ChatGPT kareleri + `animasyon.json`).
/// Kare sırası ve süreler JSON'dan gelir; kod yalnız oynatır, poz uydurmaz.
class SpriteClip {
  SpriteClip(this.files, this.ms, this.playback, this.reduced);
  final List<String> files;
  final List<int> ms;

  /// loop | loop_while_moving | once_then_hold_last | hold
  final String playback;
  final String reduced;

  int get total => ms.fold(0, (a, b) => a + b);
  bool get loops => playback == 'loop' || playback == 'loop_while_moving';

  /// [t] ms anındaki kare. Döngüde başa sarar; tek seferlikte son karede kalır.
  String frameAt(int t) {
    if (playback == 'hold') return files.first;
    final n = total;
    var r = loops ? t % n : t.clamp(0, n);
    for (var i = 0; i < files.length; i++) {
      if (r < ms[i]) return files[i];
      r -= ms[i];
    }
    return files.last;
  }
}

class SpriteSet {
  SpriteSet(this.dir, this.desk, this.walking, this.states);
  final String dir;

  /// Bağlantı noktası, tuvalin 0..1 oranı: masada masanın alt kenarı, yürürken ayak.
  final Offset desk, walking;
  final Map<String, SpriteClip> states;

  String path(String file) => '$dir/$file';

  /// İki biçim: tek karakter (Ada V2: `canvas.w/h`, `anchorPx`, `states`) ve ekip paketi
  /// (`canvas.character`, `anchorsPx`, `characters.<ad>.states`); ekipte [character] zorunlu.
  factory SpriteSet.parse(String dir, String source, {String? character}) {
    final j = jsonDecode(source) as Map<String, dynamic>;
    final canvas = j['canvas'] as Map<String, dynamic>;
    final size = canvas['character'] as List<dynamic>?;
    final w = ((size?[0] ?? canvas['w']) as num).toDouble(), h = ((size?[1] ?? canvas['h']) as num).toDouble();
    final anchors = (j['anchorPx'] ?? j['anchorsPx']) as Map<String, dynamic>;
    Offset anchor(String k) {
      final a = anchors[k] as List<dynamic>;
      return Offset((a[0] as num) / w, (a[1] as num) / h);
    }

    final root = character == null ? j : (j['characters'] as Map<String, dynamic>)[character] as Map<String, dynamic>;
    final states = <String, SpriteClip>{};
    (root['states'] as Map<String, dynamic>).forEach((name, v) {
      final s = v as Map<String, dynamic>;
      final frames = (s['frames'] as List<dynamic>).cast<Map<String, dynamic>>();
      states[name] = SpriteClip(
        [for (final f in frames) f['file'] as String],
        [for (final f in frames) (f['durationMs'] as num).toInt()],
        s['playback'] as String,
        s['reducedMotion'] as String,
      );
    });
    return SpriteSet(dir, anchor('desk'), anchor('walking'), states);
  }

  Iterable<String> get allFiles => {for (final c in states.values) ...c.files, for (final c in states.values) c.reduced};
}

final _cache = <String, Future<SpriteSet>>{};

/// [json] = `yol` ya da ekip paketi için `yol#karakter`; kareler `assets/ofis/<karakter>/` altında.
Future<SpriteSet> loadSpriteSet(String json) => _cache.putIfAbsent(json, () async {
      final [path, ...rest] = json.split('#');
      final character = rest.isEmpty ? null : rest.first;
      final base = path.substring(0, path.lastIndexOf('/'));
      return SpriteSet.parse(character == null ? base : '$base/$character', await rootBundle.loadString(path), character: character);
    });

/// Kareleri gelmiş aktör → `animasyon.json`. Gelmeyen aktör tek çizime / kod figürüne düşer.
String? spritesFor(Actor? a) {
  if (a == null) return null;
  if (a.role == 'owner') return 'assets/ofis/ekip.json#sen';
  return switch (a.silhouette) {
    'bun' => 'assets/ofis/ada/animasyon.json',
    'curly' => 'assets/ofis/ekip.json#efe',
    'glasses' => 'assets/ofis/ekip.json#deniz',
    'beanie' => 'assets/ofis/ekip.json#mert',
    _ => null,
  };
}

/// Bir durumu oynatan katman. Saat yalnız oynatılacak bir şey varken döner (TickerMode'a uyar),
/// Hareketi Azalt'ta JSON'daki sabit kare gösterilir.
class SpritePlayer extends StatefulWidget {
  const SpritePlayer({super.key, required this.json, required this.state, required this.reduce, required this.child, this.walking = false});
  final String json;

  /// true: yürüyüş bağlantısı (ayak). Kutunun alt-ortası bağlantı noktasına oturur.
  final bool walking;
  final String state;
  final bool reduce;

  /// Kare yolunu çizilecek widget'a çevirir (kenar ışığı, aynalama çağıranda).
  final Widget Function(String asset) child;

  @override
  State<SpritePlayer> createState() => _SpritePlayerState();
}

class _SpritePlayerState extends State<SpritePlayer> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this);
  SpriteSet? _set;
  bool _cached = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final json = widget.json;
    loadSpriteSet(json).then((s) {
      if (!mounted || widget.json != json) return;
      setState(() {
        _set = s;
        _cached = false;
      });
      _start();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _precache();
  }

  void _precache() {
    final s = _set;
    if (s == null || _cached) return;
    _cached = true;
    // Kare değişiminde boş çerçeve görünmesin.
    for (final f in s.allFiles) {
      precacheImage(AssetImage(s.path(f)), context);
    }
  }

  @override
  void didUpdateWidget(SpritePlayer old) {
    super.didUpdateWidget(old);
    if (old.json != widget.json) {
      _load();
      return;
    }
    // Karar animasyonu yalnız karara girişte bir kez; aynı durum sürerken baştan başlamaz.
    if (old.state != widget.state || old.reduce != widget.reduce) _start();
  }

  void _start() {
    _precache();
    final clip = _set?.states[widget.state];
    _c.stop();
    if (clip == null || widget.reduce || clip.playback == 'hold') return;
    _c.duration = Duration(milliseconds: clip.total);
    if (clip.loops) {
      _c.repeat();
    } else {
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = _set;
    final clip = s?.states[widget.state];
    if (s == null || clip == null) return const SizedBox.shrink();
    final a = widget.walking ? s.walking : s.desk;
    // Karelere konum gömülü değil: bağlantı noktası kutunun alt-ortasına kaydırılır.
    Widget frame(String f) => FractionalTranslation(translation: Offset(0.5 - a.dx, 1 - a.dy), child: widget.child(s.path(f)));
    if (widget.reduce) return frame(clip.reduced);
    return AnimatedBuilder(animation: _c, builder: (context, _) => frame(clip.frameAt((_c.value * clip.total).round())));
  }
}
