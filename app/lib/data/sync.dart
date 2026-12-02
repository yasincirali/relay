import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'connection.dart';
import 'models.dart';
import 'source.dart';

/// Bağlantı ve güncellik durumu (§03 Durumlar). "Canlı" ancak son çekim başarılıysa;
/// sahte canlı nokta yok.
enum Freshness { loading, live, updating, offline, unauthorized }

class RelayState {
  const RelayState({
    this.snapshot,
    this.events = const [],
    this.lastSyncedSeq = 0,
    this.lastViewedSeq = 0,
    this.freshness = Freshness.loading,
    this.lastSyncAt,
    this.isDemo = false,
    this.pendingDecision,
  });

  final Snapshot? snapshot;
  final List<RelayEvent> events;
  final int lastSyncedSeq, lastViewedSeq;
  final Freshness freshness;
  final DateTime? lastSyncAt;
  final bool isDemo;
  /// Karar gönderiliyor: çift dokunma ikinci istek açmaz.
  final String? pendingDecision;

  /// Kaçırılan anlamlı olaylar: alındı ama görülmedi. Tamamlanmış hareket tekrar oynatılmaz.
  List<RelayEvent> get missed => [for (final e in events) if (e.meaningful && e.seq > lastViewedSeq) e];

  RelayState copyWith({
    Snapshot? snapshot,
    List<RelayEvent>? events,
    int? lastSyncedSeq,
    int? lastViewedSeq,
    Freshness? freshness,
    DateTime? lastSyncAt,
    bool? isDemo,
    Object? pendingDecision = _keep,
  }) =>
      RelayState(
        snapshot: snapshot ?? this.snapshot,
        events: events ?? this.events,
        lastSyncedSeq: lastSyncedSeq ?? this.lastSyncedSeq,
        lastViewedSeq: lastViewedSeq ?? this.lastViewedSeq,
        freshness: freshness ?? this.freshness,
        lastSyncAt: lastSyncAt ?? this.lastSyncAt,
        isDemo: isDemo ?? this.isDemo,
        pendingDecision: identical(pendingDecision, _keep) ? this.pendingDecision : pendingDecision as String?,
      );
}

const _keep = Object();

final sourceProvider = Provider<RelaySource>((ref) {
  // Bağlantı yoksa ya da örnek veri seçildiyse örnek veri; proje seçilince o projenin sunucu kaynağı.
  // Yalnız bağlantının kendisi değişince yeniden kur (yükleme bildirimi kaynağı sıfırlamasın).
  final (url, token, project, demo) =
      ref.watch(connectionProvider.select((c) => (c?.baseUrl, c?.token, c?.projectId, c?.demo ?? true)));
  if (demo || project == null) return DemoSource();
  return ApiSource(url!, project, token!);
});

final relayProvider = NotifierProvider<RelayController, RelayState>(RelayController.new);

class RelayController extends Notifier<RelayState> with WidgetsBindingObserver {
  late RelaySource _src;
  StreamSubscription<int>? _signals;
  Timer? _reconcile;
  String? _cursor;
  bool _fetching = false, _followUp = false;
  String _deviceId = 'device';
  bool _disposed = false;

  @override
  RelayState build() {
    _src = ref.watch(sourceProvider);
    WidgetsBinding.instance.addObserver(this);
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      WidgetsBinding.instance.removeObserver(this);
      _signals?.cancel();
      _reconcile?.cancel();
    });
    Future.microtask(_start);
    return RelayState(isDemo: _src.isDemo);
  }

  // Önbellek proje başına: proje değişince başka projenin olayı görünmez (izolasyon, P3).
  String get _cacheKey => 'relay.cache.v1.${_src is ApiSource ? (_src as ApiSource).projectId : 'demo'}';

  Future<void> _start() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;
    _deviceId = prefs.getString('relay.device') ?? _newDeviceId();
    await prefs.setString('relay.device', _deviceId);

    // Önce önbellek: çevrimdışıyken son bilinen durum ve son senkron saati görünür.
    final cached = prefs.getString(_cacheKey);
    if (cached != null) {
      try {
        final j = jsonDecode(cached) as Json;
        _cursor = j['cursor'];
        state = state.copyWith(
          snapshot: Snapshot.fromJson(j['snapshot']),
          events: [for (final e in j['events'] as List) RelayEvent.fromJson(e)],
          lastSyncedSeq: j['synced'],
          lastViewedSeq: j['viewed'],
          lastSyncAt: DateTime.tryParse(j['at'] ?? ''),
          freshness: Freshness.updating,
        );
      } catch (_) {
        await prefs.remove(_cacheKey);
      }
    }
    await refresh();
    // Proje değiştiyse bu örnek kapandı; eski projeye dinleyici/zamanlayıcı bırakma.
    if (_disposed) return;
    _signals = _src.signals().listen((_) => _onSignal());
    _reconcile = Timer.periodic(const Duration(seconds: 60), (_) => _onSignal());
  }

  String _newDeviceId() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(16).toRadixString(16)).join();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Dönüşte cursor'dan sayfalı çekim; telefon kilitliyken gelenler sırayla bir kez görünür (§08).
    if (state == AppLifecycleState.resumed) _onSignal();
  }

  /// Her sinyalde son cursor'dan çek; çekim sürüyorsa yalnız bir takip isteği kuyruğa girer (Ek A).
  void _onSignal() {
    if (_fetching) {
      _followUp = true;
      return;
    }
    refresh();
  }

  Future<void> refresh() async {
    _fetching = true;
    if (state.snapshot != null && state.freshness != Freshness.loading) {
      // Boşluk varsa arayüz yerinden oynamaz; yalnız "Güncelleniyor".
      state = state.copyWith(freshness: Freshness.updating);
    }
    try {
      final snap = await _src.snapshot();
      final byId = {for (final e in state.events) e.id: e};
      var cursor = _cursor;
      var page = await _src.events(after: cursor);
      while (true) {
        for (final e in page.events) {
          byId[e.id] = e; // Olay kimliğiyle tekilleştirme.
        }
        cursor = page.nextCursor;
        if (!page.hasMore) break;
        page = await _src.events(after: cursor);
      }
      _cursor = cursor;
      final events = byId.values.toList()..sort((a, b) => a.seq.compareTo(b.seq));
      final synced = events.isEmpty ? 0 : events.last.seq;
      state = state.copyWith(
        snapshot: snap,
        events: events,
        lastSyncedSeq: synced,
        lastViewedSeq: min(state.lastViewedSeq, synced),
        freshness: Freshness.live,
        lastSyncAt: DateTime.now(),
      );
      unawaited(_persist());
    } on RelayHttpError catch (e) {
      state = state.copyWith(freshness: e.status == 401 || e.status == 404 ? Freshness.unauthorized : Freshness.offline);
      if (e.status == 404) await _clearLocalScope();
    } catch (_) {
      state = state.copyWith(freshness: Freshness.offline);
    } finally {
      _fetching = false;
      if (_followUp) {
        _followUp = false;
        unawaited(refresh());
      }
    }
  }

  /// Üyelik iptal edildiyse yerel kapsam temizlenir (Ek A kabul örneği).
  Future<void> _clearLocalScope() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_cacheKey);
    state = RelayState(isDemo: state.isDemo, freshness: Freshness.unauthorized);
  }

  Future<void> _persist() async {
    final s = state.snapshot;
    if (s == null) return;
    final prefs = await SharedPreferences.getInstance();
    final snapJson = s.raw;
    // shortcut: önbellek shared_preferences'ta JSON; şartname SQLite diyor (§08). Olay sayısı
    // binlere çıkınca sqflite'a taşınır (TECHNICAL_DEBT.md).
    await prefs.setString(
        _cacheKey,
        jsonEncode({
          'snapshot': snapJson,
          'events': [for (final e in state.events.skip(max(0, state.events.length - 500))) e.toJson()],
          'cursor': _cursor,
          'synced': state.lastSyncedSeq,
          'viewed': state.lastViewedSeq,
          'at': state.lastSyncAt?.toIso8601String(),
        }));
  }

  /// Görüldü ilerlemesi yalnız ileri gider ve alındıyı geçemez. Atlanan olay görülmüş sayılmaz:
  /// çağıran yalnız sırayla gösterdiği son olayı verir.
  void markViewed(int seq) {
    final v = min(max(state.lastViewedSeq, seq), state.lastSyncedSeq);
    if (v == state.lastViewedSeq) return;
    state = state.copyWith(lastViewedSeq: v);
    unawaited(_persist());
    unawaited(_src.putPlayback(_deviceId, state.lastSyncedSeq, v).catchError((_) {}));
  }

  /// "En yeniye dön": kullanıcı açıkça geçti; geri kalan hareketler oynatılmaz.
  void skipToLatest() => markViewed(state.lastSyncedSeq);

  Future<String?> respondDecision(Decision d, String optionId) async {
    if (state.pendingDecision != null) return null;
    state = state.copyWith(pendingDecision: d.id);
    // Aynı karar + seçenek için sabit anahtar: çift dokunma ya da yeniden deneme audit'i tekrarlamaz.
    final key = 'dec-${d.id}-${d.version}-$optionId-$_deviceId';
    try {
      final r = await _src.respondDecision(d, optionId, key);
      final snap = state.snapshot!;
      final updated = [
        for (final x in snap.decisions) x.id == d.id ? x.copyWith(status: r.status, version: r.version, chosen: r.chosen) : x,
      ];
      state = state.copyWith(snapshot: snap.withDecisions(updated), pendingDecision: null);
      if (!_src.isDemo) unawaited(refresh());
      return r.ok ? null : 'Karar başka bir cihazda değişti. Güncel hâli gösteriliyor.';
    } catch (_) {
      state = state.copyWith(pendingDecision: null);
      return 'Karar gönderilemedi. Bağlantı gelince yeniden dene.';
    }
  }
}

extension on Snapshot {
  Snapshot withDecisions(List<Decision> d) => Snapshot(
        projectId: projectId,
        projectName: projectName,
        sprintLabel: sprintLabel,
        lastVerifiedAt: lastVerifiedAt,
        highWaterSeq: highWaterSeq,
        cursor: cursor,
        role: role,
        actors: actors,
        agentStates: agentStates,
        workItems: workItems,
        sprint: sprint,
        decisions: d,
        demos: demos,
        evidence: evidence,
        releases: releases,
        lastMeaningfulSeq: lastMeaningfulSeq,
        raw: raw,
      );
}
