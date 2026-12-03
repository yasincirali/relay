# Yapman gerekenler (yasin)

Relay'in gerçek pilotu (P0) ve P2/P3'ün canlıda açılması için senin hesabınla yapılacak adımlar. Claude anahtar istemez,
görmez, loglamaz; değerleri yalnız ilgili panelin secret alanına sen girersin.

1. **Tek tık kurulum (yasin 3 Aralık: "bunları sen yap").** Hesap açmak ve anahtar girmek sende kalır; geri kalanı
   hazır. Sıra:
   1. PR #1'i birleştir (Render düğmesi `render.yaml`'ı `main`'den okur).
   2. https://render.com/deploy?repo=https://github.com/yasincirali/relay aç, GitHub ile giriş yap, **Apply**.
      Sunucu + ayrı PostgreSQL kurulur; SANDIK'ın Supabase projesi KULLANILMAZ. Gizli değerleri Render üretir.
   3. Render'da `relay` servisi › Environment › `Relay__SetupKey` değerini kopyala, tarayıcıda
      `https://<relay>.onrender.com/setup?key=<değer>` aç.
   4. **GitHub uygulamasını oluştur** › GitHub'da "Create GitHub App" › kurulacak repoları seç (aktif yedisi:
      sandikapp, birdie-smash, piggy-crew, warranty-vault, kepler-drift, murphysoft, relay) › Install.
      Uygulama yalnız okur (Metadata, Pull requests, Actions = Read).
   5. Son sayfa bir kez görünür: sunucu adresi, senin giriş token'ın ve her proje için köprü/CI token'ları.
      Sayfayı kapatmadan token'ları parola yöneticine kaydet; sonra `/setup` kalıcı olarak kapanır.
      Relay'i açınca "Bağlan" ekranına adresi ve giriş token'ını gir.
   Not: Render'ın ücretsiz PostgreSQL'i 30 gün sonra silinir; pilot iyi giderse ücretli plana geç ya da
   harici Postgres bağla (`ConnectionStrings__Relay`). Ücretsiz servis boştayken uyur, ilk istek ~30 sn sürer.

   **GitHub ile giriş (yasin 4 Aralık, akış A).** Yeni kurulumda kendiliğinden açılır. 3 Aralık kurulumu için bir kez:
   GitHub › Settings › Developer settings › GitHub Apps › Relay … › General: "Callback URL"e
   `https://relay-pv28.onrender.com/auth/github/callback` ekle, Save; "Client ID"yi kopyala, "Generate a new client
   secret" ile secret üret. Render › relay › Environment: `Relay__GitHub__ClientId`, `Relay__GitHub__ClientSecret` → Save.
   Giriş çalışınca `Relay__Auth__JwtSecret` için Render'da "Generate" de: kurulum sayfasındaki 1 yıllık anahtar geçersizleşir.

   Elle kurulum (Render dışı) yine mümkün: `ConnectionStrings__Relay`, `Relay__Auth__JwtSecret`,
   `Relay__SetupKey`, `Relay__MigrateOnStart=true` ile Docker imajını çalıştır, sonra 3. adımdan devam et.
   Tek proje eklemek için eski yol: `dotnet Relay.Api.dll bootstrap --owner <uuid> --project ... --github-installation <id> --repo-id <id>`.
5. **Claude köprüsü.** Claude Code bulut ortamında (Project settings › Cloud environment) secret:
   `RELAY_BRIDGE_TOKEN`, değişken `RELAY_URL`, `RELAY_ACTOR`. Ağ politikasında Relay host'una izin.
   Ben birdie-smash'e `tool/relay.py` + hook ayarını ayrı PR'la eklerim (senin "yap"ınla).
6. **CI manifesti.** birdie-smash Actions secret `RELAY_CI_TOKEN`, değişken `RELAY_URL`.
   `bridge/ci-manifest.example.yml` adımını ios-testflight.yml'e ekleyen PR'ı senin onayınla açarım.
7. **Apple doğrulaması (P2).** Kod hazır ve anahtar yokken kapalı (zincir "CI beyanı, Apple ile doğrulanmadı"
   diye görünür). Açmak için App Store Connect'te **App Manager değil, en dar rol (Developer)** ile ayrı bir API anahtarı
   oluştur; Apple anahtarı uygulama bazlı kısıtlayamıyor, bu yüzden karar senin. Açarsan sunucu ortamına
   `Relay__Apple__KeyId`, `Relay__Apple__IssuerId`, `Relay__Apple__PrivateKeyPath` (p8 dosyası, repoya değil) gir;
   sonra `set-apple --project <id> --app-id <Birdie app id> --beta-group-id <İç Test grup id>`.
   Relay yalnız okur (build işleme durumu, grup ilişkisi, beta inceleme).
9. **Bildirim (P2).** Sunucuda bir kez `dotnet Relay.Api.dll vapid-keys`; çıkan iki değeri
   `Relay__Push__VapidPublicKey` / `Relay__Push__VapidPrivateKey` ortamına, `Relay__Push__Subject=mailto:support@murphysoft.app`.
   Sonra iPhone'da Safari > Relay adresi > Paylaş > Ana Ekrana Ekle, oradan aç, proje menüsü > Bildirimler'i aç
   ve izin ver. İlk gerçek teslimi bu deneme doğrular (bulutta gerçek push servisi yok).
10. **Web adresi.** Docker imajı web istemcisini de içerir; barındırmada tek servis, tek adres. Alan adı
    seçersen (ör. relay.murphysoft.app) Cloudflare'de bu servise yönlendir. Web ayrı alanda olacaksa
    `Relay__Cors__Origins` o kökeni listeler. Web istemcisi ayrıca https://murphysoft.app/relay/ altında statik
    duruyor (yasin 3 Aralık); o yolla kullanılacaksa sunucuda `Relay__Cors__Origins=https://murphysoft.app`.
11. **İkinci proje (P3).** SANDIK otomasyonlarını görmek istersen:
    `bootstrap --workspace <aynı alan id> --project "Sandık otomasyonları" ...` ve sandikapp workflow'una
    CI manifesti adımı (ayrı PR, senin "yap"ınla). Codex görevleri için `add-source --kind codex_link`.
8. **Mağaza.** Relay için bundle id / App Store kaydı yok; pilot TestFlight'tan önce karar ver.
