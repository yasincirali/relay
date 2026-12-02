# Relay

Ajan ekibinin canlı ofisi: telefonu açınca **ne oldu, şimdi kimde, benden ne bekleniyor**
sorularını yanıtlar ve her hareketin kaynağına götürür. Şartname: [`docs/sartname-0.1.md`](docs/sartname-0.1.md),
görsel kılavuz: [`docs/gorsel-urun-kilavuzu-0.1.pdf`](docs/gorsel-urun-kilavuzu-0.1.pdf).

## Yapı

```
db/migrations/   Tek şema kaynağı (PostgreSQL). Ayrı veritabanı; SANDIK'a yazılmaz.
server/          ASP.NET Core 8: alıcılar, event log + outbox, projection worker, okuma/karar uçları, SSE
  Relay.Api/       Events/ (model, tekilleştirme, sıra), Ingest/ (GitHub, köprü), Projection/ (reducer, worker), Api/
  Relay.Tests/     Kabul testleri, gerçek PostgreSQL'e karşı (şartname Ek A)
app/             Flutter (iOS/Android): Ofis, Akış, İşler, Yayınlar; kaçırılanları oynat
bridge/          Claude Code hook köprüsü (relay.py) ve CI manifesti örneği
fixtures/        Birdie-Smash örnek senaryosu (gerçek ingest yolundan geçer)
tool/            export_demo.sh: fixture -> sunucu -> app/assets/demo
```

## Yerelde çalıştır

```bash
# PostgreSQL 16: relay ve relay_test veritabanları, kullanıcı relay/relay
cd server
ASPNETCORE_ENVIRONMENT=Development dotnet run --project Relay.Api -- seed-demo   # örnek proje
ASPNETCORE_ENVIRONMENT=Development ASPNETCORE_URLS=http://localhost:5080 dotnet run --project Relay.Api
dotnet test                                                                      # 18 kabul testi

cd ../app
flutter test                                           # örnek veriyle 8 ekran testi
flutter run                                            # örnek veri
flutter run --dart-define=RELAY_URL=https://... --dart-define=RELAY_PROJECT=<uuid> --dart-define=RELAY_TOKEN=<jwt>
```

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
