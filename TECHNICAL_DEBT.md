# Teknik borç

| Konu | Neden ertelendi | Maliyet | Ne zaman |
|---|---|---|---|
| İstemci önbelleği shared_preferences JSON (şartname SQLite der) | Bugün web'de de doğrulanabilsin; olay sayısı küçük | Son 500 olay tutuluyor | Olay sayısı binleri geçince sqflite |
| Filtreli replay için olay bazlı "seen" | Pilot cihaz bazlı tek cursor yeter (§08) | Filtreli izlemede atlanan olay görülmüş sayılmaz ama filtre dışı da beklemede kalır | P1 cihaz provasından sonra |
| OpenAPI dosyası | Kabul testleri sözleşmeyi bugün kilitliyor | İstemci üretimi yok | İkinci istemci ya da dış entegrasyon gelince |
| Apple API ile bağımsız doğrulama | Anahtar kapsamı kararı yasin'de | Grup hazırlığı CI manifestine dayanıyor | P2 |
| Bildirim (APNs/FCM), Live Activity | Şartname sırası P2/P3 | Yok | P2 sonrası, opt-in |
| Gerçek GitHub teslim kaybı uzlaştırması (kaynak API ile) | App kurulmadan test edilemez | Redelivery'ye dayanıyor | P0 pilotunda |
- Flutter 3.48+ `package:flutter/material.dart` deprecated → `material_ui`. CI 3.47.2'ye sabit; geçiş yapılınca sabit kalkar.
