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

## Skill ve MCP yönlendirmesi (yasin 2026-12-03: sandık ve Birdie'den gerekli olanlar)

Kod yazmadan önce ilgili skill çağrılır; uymuyorsa özette "skill dışı" yazılır. Skill bu dosyayla
çelişirse bu dosya kazanır (`flutter-expert` Bloc/GoRouter önerir; burada Riverpod + Navigator,
renk/boşluk/hareket token'ları). Web kaynaklı skill'lerden yargı alınır, CSS/React sözdizimi alınmaz.

| İş | Skill | MCP |
|---|---|---|
| Flutter ekran/widget, web+iOS+Android uyarlaması | `flutter-architecture`, `flutter-adaptive-ui`, `flutter-expert` ⚠️, `flutter-navigation` | `dart` |
| Flutter testi | `flutter-testing` | `dart` |
| Ofis sahnesi, karakter hareketi, geçişler | `flutter-animations`, `animate`, `apple-design`, `animation-vocabulary`; denetim `design-motion-principles`, `review-animations`, `improve-animations`, `find-animation-opportunities` | — |
| Karakter rig/klip (2.5D/3D yönü seçilirse) | `3d-animator` | — |
| Görsel tasarım, cila, tasarım sistemi | `ui-ux-pro-max`, `emil-design-eng`, `design-system`, `high-end-visual-design`, `impeccable`, `web-design-guidelines` | `ui-ux-pro-mcp` |
| AI slop denetimi | görsel `unslop`, metin `no-ai-slop` | — |
| Sunucu/şema | `postgres-pro`, `sql-pro`; güvenlik yazarken `secure-code-guardian`, denetim `security-reviewer` | — |
| İnceleme, hata, karar, doküman | `code-reviewer`, `debugging-wizard`, `the-fool`, `architecture-designer`, `spec-miner`, `code-documenter` | — |
| iOS yerel (ileride Live Activity) | `swift-expert` | — |
| Ürün fikri, rakip, hedef kitle, pazarlanabilirlik (iyileştirme turu, yasin 2026-12-05) | `competitor-profiling`, `customer-research`, `product-marketing`, `marketing-psychology`; ilk açılış `onboarding` | — |
| Tur incelemesi (ajan, en fazla 3 paralel, dar görev) | ajanlar `.claude/agents/`: `ux-designer`, `accessibility-specialist`, `qa-tester`, `performance-analyst` | — |
| Kod keşfi (her iş) | — | `codebase-memory-mcp` önce (`search_graph`, `trace_path`), sonra grep |

Skill'ler `.claude/skills/` altında sandikapp/birdie-smash kopyasıdır. `.mcp.json` yerel Windows
yollarını taşır; bulutta sandikapp `tool/bulut_kurulum.sh` aynı üç sunucuyu kurar ve skill'leri
`~/.claude/skills`'e kopyalar. Alınmayanlar: ASO/paywall/trader/reklam (mağaza ürünü değil; ürün ve rakip skill'leri 2026-12-05'te alındı), Unity
skill'leri (oyun değil), `design-taste-frontend` (40 MB web varlığı).

## İyileştirme döngüsü (yasin 2026-12-05)

Hedef kitle: agent harness kullanan bireysel uygulama geliştiricileri (vibecoder, tek kişilik stüdyo, birkaç kişi de kullanabilir).
Takip edilmesi gerekenler: ajan neyi bitirdi, şu an ne üzerinde çalışıyor, teste neyi gönderdi, benden ne bekliyor.
Tur: 6-8 fikir (muadil uygulama gözlemi dahil) → her fikre üç soru: gerçekten ihtiyaç mı, pazarlanabilir mi, bağlamdan
taşıyor mu → YAP/YAPMA → YAP kodlanır, test edilir, izinli saatte pushlanır, yeşilde birleşir. Tur kayıtları
`/mnt/project-files/relay/arge/tur-<n>.md`.
