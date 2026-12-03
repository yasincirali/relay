# Relay

Ajan ekibinin canlı ofisi: telefonu açınca **ne oldu, şimdi kimde, benden ne bekleniyor**
sorularını yanıtlar ve her hareketin kaynağına götürür. Şartname: [`docs/sartname-0.1.md`](docs/sartname-0.1.md),
görsel kılavuz: [`docs/gorsel-urun-kilavuzu-0.1.pdf`](docs/gorsel-urun-kilavuzu-0.1.pdf).

## Yapı

```
db/migrations/   Tek şema kaynağı (PostgreSQL). Ayrı veritabanı; SANDIK'a yazılmaz.
server/          ASP.NET Core 8: alıcılar, event log + outbox, projection worker, okuma/karar uçları, SSE
  Relay.Api/       Events/ (model, tekilleştirme, sıra), Ingest/ (GitHub, köprü), Projection/ (reducer, worker), Api/,
                   Notify/ (web push, P2), Apple/ (App Store Connect doğrulaması, P2)
  Relay.Tests/     Kabul testleri, gerçek PostgreSQL'e karşı (şartname Ek A)
app/             Flutter (iOS/Android/web): Ofis, Akış, İşler, Yayınlar; kaçırılanları oynat; giriş, proje seçici,
                 bildirim ayarı (web push), kaynaklar
bridge/          Claude Code hook köprüsü (relay.py) ve CI manifesti örneği
fixtures/        Birdie-Smash örnek senaryosu (gerçek ingest yolundan geçer)
tool/            export_demo.sh: fixture -> sunucu -> app/assets/demo
Dockerfile       API + web istemcisi tek kapta (web aynı adresten servis edilir)
```

## Yerelde çalıştır

```bash
# PostgreSQL 16: relay ve relay_test veritabanları, kullanıcı relay/relay
cd server
ASPNETCORE_ENVIRONMENT=Development dotnet run --project Relay.Api -- seed-demo   # örnek proje
ASPNETCORE_ENVIRONMENT=Development ASPNETCORE_URLS=http://localhost:5080 dotnet run --project Relay.Api
dotnet test                                                                      # 26 kabul testi

cd ../app
flutter test                                           # 12 ekran testi
flutter run                                            # giriş ekranı: sunucu + anahtar ya da "Örnek veriyle dene"

# Web: derle, sunucunun wwwroot'una koy; http://localhost:5080 aynı adresten açılır
flutter build web --release --no-web-resources-cdn && cp -r build/web ../server/Relay.Api/wwwroot
```

Web'de canlı akış gerçek SSE'dir (fetch akışı, `Authorization` başlığıyla). iPhone'da Safari > Paylaş >
Ana Ekrana Ekle ile kurulan Relay web push alabilir (iOS 16.4+); bildirim ayarı proje menüsünde.

## Uçlar (§07)

| Uç | Ne yapar |
|---|---|
| `POST /v1/webhooks/github` | HMAC-SHA256 ham gövdede, sabit zamanlı. pull_request, pull_request_review, workflow_run, kurulum/kaldırma |
| `POST /v1/ingest/bridge` | Claude köprüsü ya da CI manifesti; Bearer `rly_…` token tek projeye bağlı |
| `GET /v1/projects/{id}/snapshot` | Projection durumu + `high_water_seq` (projection'ın işlediği) |
| `GET /v1/projects/{id}/events?after=` | Opak, proje kapsamlı cursor |
| `GET /v1/projects/{id}/stream` | SSE: yalnız "değişti" sinyali |
| `PUT /v1/me/projects/{id}/playback` | last_synced_seq / last_viewed_seq, geri gitmez |
| `POST /v1/decisions/{id}/responses` | `Idempotency-Key` + `expected_version`, eşzamanlı eskiye 409 |
| `GET /v1/bridge/decisions`, `POST …/{id}/forwarded` | İş akışı kaydedilmiş kararı çeker; "iletildi" ≠ "uygulandı" |
| `GET /v1/push/config` | Web push açık mı, VAPID açık anahtarı |
| `GET/PUT/DELETE /v1/me/projects/{id}/notifications` | Opt-in bildirim (cihaz başına): karar, demo, CI hatası, sessiz saat, ayrıntı gizle |
| `GET /v1/projects/{id}/sources`, `POST …/sources/{iid}/revoke` | Bağlı kaynaklar; sahip iptal eder, yeni ingest durur |
| `GET /v1/projects/{id}/dead-letters`, `POST …/requeue` | Başarısız aktarım ve kontrollü yeniden işleme (sahip) |

## Fazlar

| Faz | Kodda | Gerçekte doğrulanması bekleyen |
|---|---|---|
| P0 güvenilir sinyal | Bitti, kabul testli | Birdie'de gerçek PR + Claude review, gerçek egress (barındırma + GitHub App sonrası) |
| P1 ofis + replay | Bitti; iOS, Android, web | Kilitli iPhone'da 3 olay, VoiceOver, cihazda 60 fps |
| P2 karar + yayın | Apple doğrulayıcı (anahtarla açılır), "CI beyanı / Apple doğruladı" ayrımı, opt-in web push | Gerçek build + beta grup; iPhone Ana Ekran uygulamasında bildirim izni ve teslim |
| P3 ölçek | İkinci proje aynı alanda, Codex link kaynağı, kaynak iptali, yeniden işleme, proje başına önbellek | SANDIK otomasyon kaynağı (sandikapp'te workflow adımı, onayınla); native Live Activity şartname gereği pilot kanıtından sonra |
