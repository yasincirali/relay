# Claude Development Guidelines — Relay

Ajan/PR/CI/TestFlight akışını telefonda canlı ofis olarak gösteren uygulama. Tek kaynak
`docs/sartname-0.1.md` ve `docs/gorsel-urun-kilavuzu-0.1.pdf`. Çalışma biçimi, push saatleri
(hafta içi 08:00-18:00 TR push/PR/merge yok) ve HIG kontrolü sandık ile aynı.

- **Kanıt yoksa "bilinmiyor".** Durum yalnız sunucu projection'ından; istemcide ikinci reducer yok.
  Durma devir değildir, CI başarısı teste hazır değildir, kayıt uygulama değildir.
- **Olay düzenlenmez**, düzeltme yeni olaydır. Yeni kural = `Projection/Reducer.cs` + `Relay.Tests` satırı.
- **Gizli veri yok:** transkript/prompt/araç girdisi alınmaz; token'lar hash'lenir; repoya secret yazılmaz.
- **SANDIK'ın veritabanına yazılmaz.** Ayrı DB, ayrı anahtarlar.
- Renk yalnız `RC.*`, boşluk `RS.*`, hareket `RM.of(context)` (Hareketi Azalt'ta sıfır). Durum her yerde ikon + etiket + renk.
- Demo verisi `tool/export_demo.sh` ile fixture'dan, gerçek ingest yolundan üretilir; elle JSON yazılmaz.
- Doğrulama: `cd server && dotnet test` · `cd app && flutter analyze && flutter test`.
