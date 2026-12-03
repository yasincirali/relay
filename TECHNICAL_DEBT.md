# Teknik borç

| Konu | Neden ertelendi | Maliyet | Ne zaman |
|---|---|---|---|
| İstemci önbelleği shared_preferences JSON (şartname SQLite der) | Bugün web'de de doğrulanabilsin; olay sayısı küçük | Son 500 olay tutuluyor | Olay sayısı binleri geçince sqflite |
| Filtreli replay için olay bazlı "seen" | Pilot cihaz bazlı tek cursor yeter (§08) | Filtreli izlemede atlanan olay görülmüş sayılmaz ama filtre dışı da beklemede kalır | P1 cihaz provasından sonra |
| OpenAPI dosyası | Kabul testleri sözleşmeyi bugün kilitliyor | İstemci üretimi yok | İkinci istemci ya da dış entegrasyon gelince |
| Yerel iOS/Android bildirimi (APNs/FCM), Live Activity | Web push iPhone Ana Ekran uygulamasında çalışıyor; yerel yol Apple anahtarı + cihaz ister, Live Activity şartnamede pilot kanıtından sonra | Yerel uygulama bildirim almaz, web uygulaması alır | Pilot kullanım kanıtından sonra |
| Giriş: anahtar yapıştırma | Auth sağlayıcısı (Supabase Auth vb.) seçilmedi | Kullanıcı oturum anahtarını elle girer; web'de tarayıcı deposunda | Sağlayıcı seçilince e-posta/OTP girişi |
| Docker imajı bulutta derlenmedi | Konteynerde Docker daemon yok | İlk derleme barındırmada görülür | İlk dağıtımda |
| Gerçek GitHub teslim kaybı uzlaştırması (kaynak API ile) | App kurulmadan test edilemez | Redelivery'ye dayanıyor | P0 pilotunda |
- Flutter 3.48+ `package:flutter/material.dart` deprecated → `material_ui`. CI 3.47.2'ye sabit; geçiş yapılınca sabit kalkar.
