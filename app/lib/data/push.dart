// Web Push aboneliği yalnız web'de (iPhone'da Ana Ekran'a eklenmiş web uygulaması dahil, §08).
// Yerel iOS/Android bildirimi APNs/FCM anahtarı ister; o yol yasin'in anahtar kararından sonra.
export 'push_stub.dart' if (dart.library.js_interop) 'push_web.dart';
