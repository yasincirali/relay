import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

enum PushSupport { supported, needsHomeScreen, unsupported }

/// iOS Safari web push'u yalnız Ana Ekran'a eklenmiş uygulamada verir; sekmede "önce ekle" denir.
PushSupport pushSupport() {
  final hasPush = globalContext.has('PushManager') && web.window.navigator.has('serviceWorker');
  if (hasPush) return PushSupport.supported;
  final ua = web.window.navigator.userAgent;
  final ios = ua.contains('iPhone') || ua.contains('iPad');
  return ios ? PushSupport.needsHomeScreen : PushSupport.unsupported;
}

String get pushPlatform => 'web';

/// İzin YALNIZ kullanıcı bildirim anahtarını açınca istenir (Ek A); ilk açılışta değil.
Future<Map<String, dynamic>> subscribePush(String vapidPublicKey) async {
  final perm = (await web.Notification.requestPermission().toDart).toDart;
  if (perm != 'granted') throw PushDenied();
  final sw = web.window.navigator.serviceWorker;
  await sw.register('push_sw.js'.toJS).toDart;
  final reg = await sw.ready.toDart;
  final key = base64Url.decode(base64Url.normalize(vapidPublicKey));
  final sub = await reg.pushManager
      .subscribe(web.PushSubscriptionOptionsInit(userVisibleOnly: true, applicationServerKey: key.toJS))
      .toDart;
  String k(String name) =>
      base64Url.encode(sub.getKey(name)!.toDart.asUint8List()).replaceAll('=', '');
  return {
    'endpoint': sub.endpoint,
    'keys': {'p256dh': k('p256dh'), 'auth': k('auth')},
  };
}

Future<void> unsubscribePush() async {
  final sw = web.window.navigator.serviceWorker;
  final reg = await sw.getRegistration().toDart;
  final sub = await reg?.pushManager.getSubscription().toDart;
  await sub?.unsubscribe().toDart;
}

class PushDenied implements Exception {}

