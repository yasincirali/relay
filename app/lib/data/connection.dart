import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'browser.dart';
import 'models.dart';
import 'source.dart';

/// Hangi sunucuya, hangi anahtarla, hangi projeye bağlıyız. Örnek veri de bir bağlantı türüdür.
/// Anahtar koda gömülmez: kullanıcı girer, cihazda kalır (web'de tarayıcı deposu).
class Connection {
  const Connection({required this.baseUrl, required this.token, this.projectId, this.demo = false});
  const Connection.demo() : this(baseUrl: '', token: '', demo: true);
  final String baseUrl, token;
  final String? projectId;
  final bool demo;

  Connection withProject(String? id) => Connection(baseUrl: baseUrl, token: token, projectId: id, demo: demo);
  Json toJson() => {'url': baseUrl, 'token': token, 'project': projectId, 'demo': demo};
  static Connection? fromJson(Json? j) => j == null
      ? null
      : Connection(baseUrl: j['url'] ?? '', token: j['token'] ?? '', projectId: j['project'], demo: j['demo'] == true);
}

/// null: henüz bağlanılmadı (giriş ekranı). Yükleme bitene kadar [ConnectionController.loaded] false.
final connectionProvider = NotifierProvider<ConnectionController, Connection?>(ConnectionController.new);

class ConnectionController extends Notifier<Connection?> {
  static const _key = 'relay.connection.v1';
  bool loaded = false;

  /// GitHub dönüşü başarısızsa giriş ekranında gösterilecek neden.
  String? loginError;

  @override
  Connection? build() {
    // Geliştirme kolaylığı: --dart-define ile verilen bağlantı kayıtlı olandan önce gelir.
    const url = String.fromEnvironment('RELAY_URL');
    const token = String.fromEnvironment('RELAY_TOKEN');
    const project = String.fromEnvironment('RELAY_PROJECT');
    if (url.isNotEmpty && token.isNotEmpty) {
      loaded = true;
      return Connection(baseUrl: url, token: token, projectId: project.isEmpty ? null : project);
    }
    Future.microtask(_load);
    return null;
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    Connection? c;
    try {
      c = raw == null ? null : Connection.fromJson(jsonDecode(raw) as Json);
    } catch (_) {
      await prefs.remove(_key);
    }
    c = await _githubReturn() ?? c;
    loaded = true;
    state = c;
    ref.notifyListeners();
  }

  /// GitHub ile giriş dönüşü (?relay_login=kod): kod tek kullanımlık, oturum anahtarına çevrilip cihazda saklanır.
  Future<Connection?> _githubReturn() async {
    if (!kIsWeb) return null;
    final q = Uri.base.queryParameters;
    final code = q['relay_login'], err = q['relay_login_error'];
    if (code == null && err == null) return null;
    dropQuery();
    if (err != null) {
      loginError = switch (err) {
        'yetki' => 'Bu GitHub hesabı Relay\'e bağlı bir kurulumun sahibi değil.',
        _ => 'GitHub ile giriş tamamlanamadı. Tekrar dene.',
      };
      return null;
    }
    try {
      final origin = Uri.base.origin;
      final token = await RelayApi(origin, '').exchange(code!);
      final c = Connection(baseUrl: origin, token: token);
      final visible = [for (final p in await RelayApi(origin, token).projects()) if (!p.hidden) p];
      final out = c.withProject(visible.isEmpty ? null : visible.first.id);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, jsonEncode(out.toJson()));
      return out;
    } catch (_) {
      loginError = 'GitHub ile giriş tamamlanamadı. Tekrar dene.';
      return null;
    }
  }

  Future<void> set(Connection? c) async {
    final prefs = await SharedPreferences.getInstance();
    if (c == null) {
      await prefs.remove(_key);
    } else {
      await prefs.setString(_key, jsonEncode(c.toJson()));
    }
    loaded = true;
    state = c;
  }

  Future<void> selectProject(String id) async => set(state?.withProject(id));
}

/// Web'de varsayılan sunucu, uygulamanın açıldığı adrestir (sunucu web istemcisini kendi servis eder).
/// Alt yolda statik barınıyorsa (murphysoft.app/relay/) o köken API değildir; alan boş kalır, kullanıcı girer.
String defaultServerUrl() =>
    kIsWeb && Uri.base.scheme.startsWith('http') && (Uri.base.path.isEmpty || Uri.base.path == '/') ? Uri.base.origin : '';

final apiProvider = Provider<RelayApi?>((ref) {
  final c = ref.watch(connectionProvider);
  if (c == null || c.demo) return null;
  return RelayApi(c.baseUrl, c.token);
});
