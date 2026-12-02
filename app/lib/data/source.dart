import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'models.dart';

class EventsPage {
  EventsPage(this.events, this.nextCursor, this.hasMore);
  final List<RelayEvent> events;
  final String nextCursor;
  final bool hasMore;
}

class DecisionResult {
  DecisionResult(this.ok, this.status, this.version, this.chosen);
  final bool ok;
  final String status;
  final int version;
  final String? chosen;
}

/// Sunucu ya da örnek veri. Ekranlar hangisinin bağlı olduğunu bilmez; "Örnek veri" rozeti
/// [isDemo] ile görünür.
abstract class RelaySource {
  bool get isDemo;
  Future<Snapshot> snapshot();
  Future<EventsPage> events({String? after});
  /// Canlı sinyal: yalnız "şu seq'e kadar değişti". Veri her zaman [events] ile gelir.
  Stream<int> signals();
  Future<DecisionResult> respondDecision(Decision d, String optionId, String idempotencyKey);
  Future<void> putPlayback(String deviceId, int synced, int viewed);
}

class ApiSource implements RelaySource {
  ApiSource(this.baseUrl, this.projectId, this.token, {http.Client? client}) : _http = client ?? http.Client();
  final String baseUrl, projectId, token;
  final http.Client _http;

  @override
  bool get isDemo => false;

  Map<String, String> get _headers => {'Authorization': 'Bearer $token', 'Accept': 'application/json'};
  Uri _u(String path, [Map<String, String>? q]) => Uri.parse('$baseUrl$path').replace(queryParameters: q);

  Future<Json> _get(String path, [Map<String, String>? q]) async {
    final r = await _http.get(_u(path, q), headers: _headers).timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) throw RelayHttpError(r.statusCode);
    return jsonDecode(utf8.decode(r.bodyBytes)) as Json;
  }

  @override
  Future<Snapshot> snapshot() async => Snapshot.fromJson(await _get('/v1/projects/$projectId/snapshot'));

  @override
  Future<EventsPage> events({String? after}) async {
    final j = await _get('/v1/projects/$projectId/events', {'after': ?after, 'limit': '200'});
    return EventsPage([for (final e in j['events'] as List) RelayEvent.fromJson(e)], j['next_cursor'], j['has_more'] == true);
  }

  @override
  Stream<int> signals() async* {
    // Web'de http akışı tamponlanır; SSE yerine yoklama yedeği (§05 "polling yedeği").
    if (kIsWeb) {
      while (true) {
        await Future<void>.delayed(const Duration(seconds: 10));
        yield -1;
      }
    }
    while (true) {
      try {
        final req = http.Request('GET', _u('/v1/projects/$projectId/stream'))
          ..headers.addAll({..._headers, 'Accept': 'text/event-stream'});
        final res = await _http.send(req);
        if (res.statusCode != 200) throw RelayHttpError(res.statusCode);
        await for (final line in res.stream.transform(utf8.decoder).transform(const LineSplitter())) {
          if (line.startsWith('data:')) {
            final seq = (jsonDecode(line.substring(5)) as Map)['high_water_seq'];
            if (seq is int) yield seq;
          }
        }
      } catch (_) {
        // Kopma veri kaybı değildir: yeniden bağlanınca ilk sinyal uzlaştırmayı tetikler.
      }
      await Future<void>.delayed(const Duration(seconds: 3));
    }
  }

  @override
  Future<DecisionResult> respondDecision(Decision d, String optionId, String key) async {
    final r = await _http.post(_u('/v1/decisions/${d.id}/responses'),
        headers: {..._headers, 'Content-Type': 'application/json', 'Idempotency-Key': key},
        body: jsonEncode({'option_id': optionId, 'expected_version': d.version}));
    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Json;
    if (r.statusCode == 200 || r.statusCode == 409) {
      return DecisionResult(r.statusCode == 200, j['status'], j['version'], j['chosen_option']);
    }
    throw RelayHttpError(r.statusCode);
  }

  @override
  Future<void> putPlayback(String deviceId, int synced, int viewed) async {
    await _http.put(_u('/v1/me/projects/$projectId/playback'),
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: jsonEncode({'device_id': deviceId, 'last_synced_seq': synced, 'last_viewed_seq': viewed}));
  }
}

class RelayHttpError implements Exception {
  RelayHttpError(this.status);
  final int status;
  @override
  String toString() => 'HTTP $status';
}

/// tool/export_demo.sh'in sunucudan ürettiği örnek veri. Karar yanıtı yerelde "kaydedildi" olur;
/// iş akışı olmadığı için hiçbir zaman "uygulandı" görünmez (gerçek sözleşmeyle aynı).
// cache: false: örnek veri bir kez okunur; rootBundle önbelleği testler arasında takılıyordu.
class DemoSource implements RelaySource {
  Snapshot? _snap;
  @override
  bool get isDemo => true;

  @override
  Future<Snapshot> snapshot() async =>
      _snap ??= Snapshot.fromJson(jsonDecode(await rootBundle.loadString('assets/demo/snapshot.json', cache: false)));

  @override
  Future<EventsPage> events({String? after}) async {
    final j = jsonDecode(await rootBundle.loadString('assets/demo/events.json', cache: false)) as Json;
    final all = [for (final e in j['events'] as List) RelayEvent.fromJson(e)];
    final from = after == null ? 0 : int.tryParse(after) ?? 0;
    final list = all.where((e) => e.seq > from).toList();
    return EventsPage(list, '${list.isEmpty ? from : list.last.seq}', false);
  }

  @override
  Stream<int> signals() => const Stream.empty();

  @override
  Future<DecisionResult> respondDecision(Decision d, String optionId, String key) async {
    await Future<void>.delayed(const Duration(milliseconds: 250));
    return DecisionResult(true, 'recorded', d.version + 1, optionId);
  }

  @override
  Future<void> putPlayback(String deviceId, int synced, int viewed) async {}
}
