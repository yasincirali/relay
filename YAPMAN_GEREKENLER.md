# Yapman gerekenler (yasin)

Relay'in gerçek pilotu (P0) ve P2/P3'ün canlıda açılması için senin hesabınla yapılacak adımlar. Claude anahtar istemez,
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
   Aktif tüm repolara kur (yasin 3 Aralık: "aktif tüm projelerimizi onda açalım"): sandikapp, birdie-smash,
   piggy-crew, warranty-vault, kepler-drift, murphysoft, relay. Kurulum id'sini bana yaz (gizli değil);
   repo id'leri `bridge/bootstrap_all.sh` içinde hazır.
4. **Bootstrap.** Yedi projeyi tek alanda açmak için sunucuda bir kez:
   `OWNER=<uuid> INSTALLATION=<id> bash bridge/bootstrap_all.sh`. Her projenin iki token'ı bir kez yazılır;
   her birini o reponun secret'ına gir (köprü: Claude ortamı, CI: o reponun Actions secret'ı).
   Tek proje için eski yol:
   `dotnet Relay.Api.dll bootstrap --owner <uuid> --project Birdie-Smash --sprint S12 --github-installation <id> --repo-id <id>`
   Çıkan `RELAY_BRIDGE_TOKEN` ve `RELAY_CI_TOKEN` bir kez gösterilir.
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
