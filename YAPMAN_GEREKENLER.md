# Yapman gerekenler (yasin)

Relay'in gerçek pilotu (P0) için senin hesabınla yapılacak adımlar. Claude anahtar istemez,
görmez, loglamaz; değerleri yalnız ilgili panelin secret alanına sen girersin.

1. **Barındırma + veritabanı.** Ayrı bir PostgreSQL (Supabase'de yeni proje ya da Neon/Railway)
   ve API için bir sunucu (Fly.io / Railway / Render, Docker'sız `dotnet publish` yeter).
   SANDIK'ın Supabase projesi KULLANILMAZ. Bağlantı dizesi sunucunun `ConnectionStrings__Relay`
   ortam değişkenine.
2. **Relay girişi.** Supabase Auth açılırsa: `Relay__Auth__JwtSecret` (proje JWT secret'ı) ya da
   `Relay__Auth__Authority` + `Relay__Auth__Audience=authenticated`. Kendi kullanıcı UUID'ini bana söyle,
   `bootstrap --owner` ile iş sahibi yaparım.
3. **GitHub App.** Yeni App (Settings › Developer settings › GitHub Apps): izinler Metadata, Pull requests,
   Actions = Read; olaylar Pull request, Pull request review, Workflow run; webhook URL
   `https://<relay>/v1/webhooks/github`; webhook secret'ı `Relay__GitHub__WebhookSecret`'e.
   Yalnız **birdie-smash**'e kur. Kurulum id'si ve birdie-smash repo id'sini bana yaz (gizli değil).
4. **Bootstrap.** Sunucuda bir kez:
   `dotnet Relay.Api.dll bootstrap --owner <uuid> --project Birdie-Smash --sprint S12 --github-installation <id> --repo-id <id>`
   Çıkan `RELAY_BRIDGE_TOKEN` ve `RELAY_CI_TOKEN` bir kez gösterilir.
5. **Claude köprüsü.** Claude Code bulut ortamında (Project settings › Cloud environment) secret:
   `RELAY_BRIDGE_TOKEN`, değişken `RELAY_URL`, `RELAY_ACTOR`. Ağ politikasında Relay host'una izin.
   Ben birdie-smash'e `tool/relay.py` + hook ayarını ayrı PR'la eklerim (senin "yap"ınla).
6. **CI manifesti.** birdie-smash Actions secret `RELAY_CI_TOKEN`, değişken `RELAY_URL`.
   `bridge/ci-manifest.example.yml` adımını ios-testflight.yml'e ekleyen PR'ı senin onayınla açarım.
7. **Apple doğrulaması (P2).** Apple ekip API anahtarı uygulama bazlı kısıtlanamıyor; geniş anahtarı
   Relay'e koymayı önermiyorum. Seçenek: kendi koşucunda (GitHub Actions) beta grup ilişkisini sorgulayıp
   manifestle göndermek. Karar senin.
8. **Mağaza.** Relay için bundle id / App Store kaydı yok; pilot TestFlight'tan önce karar ver.
