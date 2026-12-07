import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:relay/data/connection.dart';
import 'package:relay/data/source.dart';
import 'package:relay/main.dart';
import 'package:relay/theme.dart';
import 'package:relay/widgets/connect_sheet.dart';
import 'package:relay/widgets/project_menu.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Web ve P2/P3 istemci kabulleri: giriş, proje menüsü, opt-in bildirim, kaynak iptali.
class _FixedConnection extends ConnectionController {
  @override
  Connection? build() {
    loaded = true;
    return const Connection(baseUrl: 'https://relay.test', token: 't', projectId: 'p1');
  }
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _pumpSheet(WidgetTester t, Widget sheet, MockClient client) async {
  SharedPreferences.setMockInitialValues({'relay.device': 'dev1'});
  await t.pumpWidget(ProviderScope(
    overrides: [
      connectionProvider.overrideWith(_FixedConnection.new),
      apiProvider.overrideWithValue(RelayApi('https://relay.test', 't', client: client)),
    ],
    child: MaterialApp(theme: relayTheme(), home: Scaffold(body: sheet)),
  ));
  await _settle(t);
}

http.Response _json(Object o) =>
    http.Response.bytes(utf8.encode(jsonEncode(o)), 200, headers: {'content-type': 'application/json'});

void main() {
  testWidgets('Bağlantı yoksa giriş ekranı; düz http reddedilir; örnek veriyle açılır', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.pumpWidget(const ProviderScope(child: RelayApp()));
    await _settle(t);
    expect(find.text('Bağlan'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, 'http://relay.ornek.app');
    await t.enterText(find.byType(TextField).last, 'anahtar');
    await t.tap(find.text('Bağlan'));
    await t.pump();
    expect(find.text('Sunucu adresi https:// ile başlamalı.'), findsOneWidget);

    await t.tap(find.text('Örnek veriyle dene'));
    for (var i = 0; i < 20 && find.text('Takım ofisi').evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('Örnek veri'), findsOneWidget);
    final saved = (await SharedPreferences.getInstance()).getString('relay.connection.v1');
    expect(jsonDecode(saved!)['demo'], true);
  });

  testWidgets('Bildirim: yerel uygulamada izin istenmez, neden yazılır; varsayılan karar + demo', (t) async {
    final calls = <String>[];
    final client = MockClient((r) async {
      calls.add('${r.method} ${r.url.path}');
      if (r.url.path == '/v1/push/config') return _json({'web_push': true, 'vapid_public_key': 'BPk'});
      return _json({'enabled': false, 'decisions': true, 'demos': true, 'failures': false, 'hide_details': true, 'subscribed': false});
    });
    await _pumpSheet(t, const NotificationSheet(), client);
    expect(find.text('Bu cihazda bildirim'), findsOneWidget);
    expect(find.textContaining('Yerel uygulama bildirimi Apple anahtarından sonra'), findsOneWidget);
    final main = t.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'Bu cihazda bildirim'));
    expect(main.onChanged, isNull); // izin isteyecek bir yol yok
    expect(t.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'Ajan ya da karar seni bekleyince')).value, isTrue);
    expect(t.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'CI hatasında ya da Apple reddedince')).value, isFalse);
    expect(t.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'Kilit ekranında ayrıntıyı gizle')).value, isTrue);
    expect(calls.where((c) => c.startsWith('PUT')), isEmpty);
  });

  testWidgets('Kaynaklar: sahip iptal eder, önce onay sorulur; başarısız aktarım yeniden işlenir', (t) async {
    final posts = <String>[];
    final client = MockClient((r) async {
      if (r.method == 'POST') {
        posts.add(r.url.path);
        return _json(r.url.path.endsWith('requeue') ? {'requeued': 2} : {'status': 'revoked'});
      }
      if (r.url.path.endsWith('/dead-letters')) return _json({'dead': 2, 'last_error': 'TimeoutException'});
      return _json({
        'can_manage': true,
        'sources': [
          {'id': 'g', 'kind': 'github', 'name': '1', 'status': 'active', 'revocable': true, 'last_event_at': null},
          {'id': 'c', 'kind': 'claude_bridge', 'name': 'b', 'status': 'active', 'revocable': true, 'last_event_at': null},
          {'id': 'r', 'kind': 'relay', 'name': 'relay', 'status': 'active', 'revocable': false, 'last_event_at': null},
        ],
      });
    });
    await _pumpSheet(t, const SourcesSheet(), client);
    expect(find.text('Claude köprüsü'), findsOneWidget);
    expect(find.text('İptal et'), findsNWidgets(2)); // Relay'in kendi kaynağı iptal edilemez
    expect(find.text('2 başarısız aktarım'), findsOneWidget);

    await t.tap(find.text('İptal et').last);
    await t.pumpAndSettle();
    expect(find.text('Claude köprüsü iptal edilsin mi?'), findsOneWidget);
    await t.tap(find.text('Vazgeç'));
    await t.pumpAndSettle();
    expect(posts, isEmpty);

    await t.tap(find.text('İptal et').last);
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(TextButton, 'İptal et').last);
    await _settle(t);
    expect(posts, ['/v1/projects/p1/sources/c/revoke']);

    await t.tap(find.text('Yeniden işle'));
    await _settle(t);
    expect(posts.last, '/v1/projects/p1/dead-letters/requeue');
    expect(find.text('2 aktarım yeniden kuyrukta.'), findsOneWidget);
  });

  testWidgets('Proje menüsü örnek veride sunucu işlerini kapalı gösterir', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.pumpWidget(ProviderScope(
      child: MaterialApp(theme: relayTheme(), home: Builder(builder: (c) => Scaffold(
        body: Center(child: TextButton(onPressed: () => showProjectMenu(c), child: const Text('aç'))),
      ))),
    ));
    await t.tap(find.text('aç'));
    await t.pumpAndSettle();
    expect(find.text('Örnek proje'), findsOneWidget);
    expect(t.widget<ListTile>(find.widgetWithText(ListTile, 'Bildirimler')).enabled, isFalse);
    expect(find.text('Sunucuya bağlan'), findsOneWidget);
  });

  testWidgets('Pano projeleri: sahip gizler, sunucuya hidden gider; sahip olmayan değiştiremez', (t) async {
    final sent = <String>[];
    final client = MockClient((r) async {
      if (r.url.path == '/v1/me/projects') {
        return _json({'projects': [
          {'id': 'p1', 'name': 'Sandık', 'slug': 's', 'role': 'owner', 'open_decisions': 0, 'hidden': false},
          {'id': 'p2', 'name': 'trading-bot', 'slug': 't', 'role': 'viewer', 'open_decisions': 0, 'hidden': true},
        ]});
      }
      if (r.url.path == '/v1/auth/providers') return _json({'github': true, 'github_app': 'relay-abc'});
      if (r.method == 'PUT') sent.add('${r.url.path} ${r.body}');
      return http.Response('', 204);
    });
    await _pumpSheet(t, const BoardProjectsSheet(), client);
    expect(find.text('Sandık'), findsOneWidget);
    final switches = t.widgetList<SwitchListTile>(find.byType(SwitchListTile)).toList();
    expect(switches[0].value, isTrue);
    expect(switches[1].value, isFalse);
    expect(switches[1].onChanged, isNull);
    await t.tap(find.text('Sandık'));
    await _settle(t);
    expect(sent, ['/v1/projects/p1/visibility {"hidden":true}']);
    expect(t.widget<SwitchListTile>(find.byType(SwitchListTile).first).value, isFalse);
  });

  testWidgets('Ajan köprüsü: anahtar bir kez görünür, kopyalanır; yenileme yeni anahtar ister', (t) async {
    var n = 0;
    final client = MockClient((r) async {
      if (r.method == 'POST' && r.url.path.endsWith('/workspace-bridge-token')) return _json({'token': 'tok${++n}'});
      return http.Response('', 404);
    });
    await _pumpSheet(t, const BridgeTokenSheet(), client);
    expect(find.text('tok1'), findsNothing);
    await t.tap(find.text('Anahtar üret'));
    await _settle(t);
    expect(find.text('tok1'), findsOneWidget);
    expect(t.getSize(find.widgetWithText(OutlinedButton, 'Kopyala')).height, greaterThanOrEqualTo(44));
    await t.tap(find.text('Yenile (eskisi durur)'));
    await _settle(t);
    expect(find.text('tok2'), findsOneWidget);
    expect(find.text('tok1'), findsNothing);
  });

  testWidgets('Pano projeleri: sahip repoyu onayla kaldırır, sahip olmayana düğme yok', (t) async {
    final sent = <String>[];
    final client = MockClient((r) async {
      if (r.url.path == '/v1/me/projects') {
        return _json({'projects': [
          {'id': 'p1', 'name': 'Sandık', 'slug': 's', 'role': 'owner', 'open_decisions': 0, 'hidden': false},
          {'id': 'p2', 'name': 'trading-bot', 'slug': 't', 'role': 'viewer', 'open_decisions': 0, 'hidden': false},
        ]});
      }
      if (r.url.path == '/v1/auth/providers') return _json({'github': true, 'github_app': 'relay-abc'});
      if (r.method == 'DELETE') sent.add(r.url.path);
      return http.Response('', 204);
    });
    await _pumpSheet(t, const BoardProjectsSheet(), client);
    expect(find.byTooltip('trading-bot reposunu kaldır'), findsNothing);
    final del = find.byTooltip('Sandık reposunu kaldır');
    expect(t.getSize(del).height, greaterThanOrEqualTo(44));
    await t.tap(del);
    await _settle(t);
    await t.tap(find.text('Vazgeç'));
    await _settle(t);
    expect(sent, isEmpty);
    await t.tap(del);
    await _settle(t);
    await t.tap(find.text('Kaldır'));
    await _settle(t);
    expect(sent, ['/v1/projects/p1']);
    expect(find.text('Sandık'), findsNothing);
  });

  testWidgets('Bağla: bekleyen istemci onaylanır, onaylı istemci sorularak kaldırılır', (t) async {
    final sent = <String>[];
    var approved = false;
    final client = MockClient((r) async {
      if (r.url.path == '/v1/me/projects') {
        return _json({'projects': [{'id': 'p1', 'name': 'Sandık', 'slug': 's', 'role': 'owner', 'open_decisions': 0, 'hidden': false}]});
      }
      if (r.url.path == '/v1/projects/p1/clients') {
        return _json({'clients': [
          {'id': 'c1', 'label': 'Claude (bulut)', 'repo': 'sandikapp', 'status': approved ? 'approved' : 'pending', 'first_seen': '2026-12-04T00:00:00Z', 'last_seen': '2026-12-04T00:00:00Z'},
        ]});
      }
      if (r.url.path == '/v1/auth/providers') return _json({'github': true, 'github_app': null});
      if (r.method == 'POST') {
        sent.add(r.url.path);
        if (r.url.path.endsWith('/approve')) approved = true;
      }
      return http.Response('', 204);
    });
    await _pumpSheet(t, const ConnectSheet(), client);
    expect(find.text('Claude (bulut) bağlanmak istiyor'), findsOneWidget);
    expect(t.getSize(find.widgetWithText(FilledButton, 'Onayla')).height, greaterThanOrEqualTo(44));
    await t.tap(find.text('Onayla'));
    await _settle(t);
    expect(sent, ['/v1/projects/p1/clients/c1/approve']);
    expect(find.text('Claude (bulut)'), findsOneWidget);
    await t.tap(find.text('Kaldır'));
    await _settle(t);
    await t.tap(find.text('Vazgeç'));
    await _settle(t);
    expect(sent.length, 1);
    await t.tap(find.text('Kaldır'));
    await _settle(t);
    await t.tap(find.widgetWithText(TextButton, 'Kaldır'));
    await _settle(t);
    expect(sent.last, '/v1/projects/p1/clients/c1/revoke');
  });
}
