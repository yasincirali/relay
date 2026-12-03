/// Yerel uygulamada web push yok. [pushSupport] nedenini söyler, izin hiç istenmez.
enum PushSupport { supported, needsHomeScreen, unsupported }

PushSupport pushSupport() => PushSupport.unsupported;

String get pushPlatform => 'ios';

/// İzin ister ve abonelik döner; reddedilirse [PushDenied].
Future<Map<String, dynamic>> subscribePush(String vapidPublicKey) async => throw UnsupportedError('web push yok');

Future<void> unsubscribePush() async {}

class PushDenied implements Exception {}
