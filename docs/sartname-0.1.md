# Relay · Teknik ve tasarım şartnamesi
Sürüm 0.1 · 2 Aralık 2026 · Uygulama planı  
**Durum:** Mevcut özel prototip örnek verili. Bu dosya üretim planıdır; hesap bağlantısı, cihaz testi veya mağaza yayını yapılmış değildir.

## 01 · Ürün kararı
**Vaat:** Telefonunu açtığında üç soruyu yanıtla: “Ne oldu?”, “Şimdi kimde?”, “Benden ne bekleniyor?” Hareketi gördüğün anda kaynağına da ulaşabil.
**İlk kullanıcı:** Claude Code Cloud, GitHub Actions ve TestFlight ile çalışan bağımsız geliştirici. İlk pilot: Birdie-Smash'te bir gerçek PR incelemesi. İkinci proje: SANDIK otomasyonları.
**MVP:** Proje seçici, canlı ofis, olay listesi, kaçırılanları yeniden oynatma, PR/CI kanıt zinciri, sprint/backlog ve karar kutusu. İlk bağlantı salt okunur. Karar, iş akışı bunu uygulayacak şekilde bağlandığında “uygulandı” görünür.
**Dışarıda:** Her platformun geçmişi, genel amaçlı ajan çalıştırıcısı, tam sohbet arşivi, otomatik merge/deploy, mağaza yayını ve dekoratif 3D dünya.
**Başarı:** 5 kişiden 4'ü yardım almadan 10 saniyede aktif işi ve bekleyen kararı bulur. Telefon kilitliyken üretilen olaylar kayıpsız ve tekrarsız görülür. Yanlış “devredildi” veya “teste hazır” sayısı 0.

## 02 · Tasarım yönleri
**A / Gece Stüdyosu (önerilen):** Mürekkep lacivert, mor gece penceresi, nane rota, kehribar karar. Sabit açılı vektör çizim, farklı silüetler, açık koridorlar. Aynı anda en fazla altı görünür rol; diğerleri +N listesinde. Atmosferli; dekor metni itmemeli.
**B / Mimari Plan:** Açık kâğıt tonu, koyu çizgiler, az dekor ve odalara ayrılmış plan. Çok ajanlı ekiplerde okunurluk iyi, karakter duygusu daha düşük. Tema olarak sonraki aşama.
**C / Kontrol Odası:** Koyu nötr yüzey, kısa durum şeritleri, rol amblemleri ve kanıt listesi. CI/deploy ve birkaç proje taraması için iyi; tek ana tasarım olursa Ofis sıradan dashboard'a dönüşür.
**Öneri:** Ofis'te A, Akış/Yayınlar'da C. B'yi çok ajanlı kullanım kanıtlanınca dene. Üç uygulama veya üç tema birden inşa etme.
**Görsel brief:** Küçük yazılım stüdyosu, dört masa, yayın masası, sunum odası, iş sahibi masası. Şehir silüeti ve yumuşak gölge. Arka plan, mobilya, avatar, ışık ve rota ayrı katman. Vektör öncelikli; çizime metin gömme. Avatarın saç/siluet ve rol şekli 24 px'te renkten bağımsız ayrışsın. Çocuksu emoji, neon gürültüsü, yüksek dekor yoğunluğu, perspektif kayması yok.

## 03 · Mobil ekranlar ve veri sunumu
**Gezinme:** Alt menü: Ofis · Akış · İşler · Yayınlar. Üstte proje seçici, son doğrulama ve kritik karar. Sprint ve Backlog İşler altında kardeş sekmeler. Agent detayına masadan veya akıştan gidilir.
**390 × 844:** Proje / bağlantı, varsa kritik karar için kısa öncelik kartı, yaklaşık 350 × 245 ofis, son anlamlı olay ve tek ana CTA, sabit alt gezinme. Küçük ekranda kısa rol etiketi; 200% metinde tam liste ve karar korunur. Dokunma alanı hedefi ≥44 × 44 pt/dp. Son güvenilir kaydın saati ve proje adı görünür.
**Ofis:** Bir proje, bir aktif rota. Masaya dokun → sheet: ajan/rol, son doğrulanmış durum, bağlı görev, son sinyal, kanıt. Sinyal yoksa “Bilinmiyor”; sahte yürüme/boşta animasyonu yok.
**Akış:** Zaman · açık fiil · gönderen/alıcı + roller · görev · kaynak/kanıt. Örnek: “10:34 · İncelemeye devretti · Efe → Deniz · Katıl düğmesi · PR #231”. Filtre: Tümü / Devir / Senden beklenen / Yayın. Lifecycle olaylarını grupla, devir/kararı gruplama. “Geç ulaştı”, “Elle eşlendi” ve “Doğrulandı” ayrı. Kaynak bağlantısı aynı işin ayrıntısına götürür.
**İşler:** Sprint hedefi, tarih aralığı, ör. “2/5 planlanan iş tamamlandı”, inceleme/blokaj/hazır sayısı. Payda kapsam değişince tarihçe göster. Backlog'da öncelik, sorumlu/atanmadı, bağımlılık, varsa boyut. Mobilde yatay Kanban yerine durumla gruplanmış liste.
**Yayınlar:** PR → merge commit → CI koşusu → Apple build → test grubu. “CI yükledi”, “Apple işliyor”, “İç Test grubuna hazır”, “Dış test onayı bekliyor” ayrı. Grup hazırlığı, kişinin gruba davetli veya cihazının uygun olduğu anlamına gelmez.
**Karar kartı:** Soru + öneri + zaman/risk etkisi + bekleyen adım + dayanak. İki görünür eylem: “iPhone ile ilerle / iPad testini bekle”. Kaydedildi, iş akışına iletildi, uygulandı ayrı.
**Demo kartı:** Ne değişti / 30 sn test / doğrulanmış build ve grup veya “hazır değil” / PR / varsa değişiklik görseli. “Kabul et / Revizyon iste”; kabul, yayına izin vermez.
**Görsel sunum kuralı:** Durum için ikon + etiket + renk; kanıt için zincir; sprint için adet ve sade çubuk; etkileşim için zaman çizelgesi. Gerçek veri yoksa yüzde, ETA, trend veya “ajan performans skoru” uydurma.
**Durumlar:** Bağlanmadı → kurulum; boş → beklenen sinyal; offline → cache + son senkron; izin bitti → yeniden bağla; belirsiz eşleşme → elle doğrula. İskelet sabit ölçülü, hatalar arayüzü yerinden oynatmaz.

## 04 · Hareket ve erişilebilirlik
**Danışma:** Doğrulanmış talep → ajan yürür, alıcı masası bir kez parlar, soru ve kaynak akışta. **Devir:** Açık devir teyidi → rota ve teslim rozeti. Review isteği ile sorumluluk devri farklıdır. **Karar:** Lider iş sahibi masasına, kehribar ve karar CTA'sı. **Demo:** Gerçek hazır sinyaliyle sunum odası aydınlanır; kart kanıtı açar. Lifecycle stop tek başına devir değildir.
**Tempo:** 120 ms basış, 220–300 ms sheet, 0,65–1,05 sn yürüme, 120–180 ms varış; aynı anda bir rota. Yoğun olaylarda teknik kayıtları listede bırak. Replay 1×/2×, duraklat, önceki/sonraki, en yeniye dön. Zaman boşluklarını sıkıştır, saatleri koru.
**Erişilebilirlik:** Hareketi Azalt açıkken yürüme yok; son konuma geç ve metni göster. VoiceOver/TalkBack her kareyi değil anlamlı olayı okur. WCAG AA metin kontrast hedefi 4,5:1 normal / 3:1 büyük; renk tek sinyal değil. Ajanlar ve kartlar klavye/ekran okuyucuyla erişilebilir.
**Render:** Flutter; statik SVG sahne + ayrı RepaintBoundary, rota için CustomPainter/PathMetric, controller ile aktör hareketi. Metin ve dokunma alanları widget ağacında; koordinatlar 0..1. Rive tasarımcı animasyon devri gerekli olursa; oyun motoru MVP dışında. Referans cihazda hedef 60 fps, düşüşte dekoru kapat.

## 05 · Mimari
**Öneri:** Flutter iOS/Android + ASP.NET Core API/worker + yönetilen PostgreSQL/Supabase Auth. Ayrı veri tabanı; SANDIK'ın veritabanına yazma. Mevcut statik demo görsel referans; gerçek olaylar için HTTPS alıcı ve dayanıklı DB.
**Veri hattı:** Kaynak → doğrula → normalize → olay + transactional outbox → projection / bildirim → mobil. PostgreSQL esas kayıt, canlı sinyal yalnız değişikliği haber verir. MVP: yetkili SSE + cursor fetch, polling yedeği; Supabase private Broadcast + RLS alternatif, ikisini birden kurma. Dev/staging/prod anahtarları ve verileri ayrı.
**Kimlik:** Genel Relay girişi ayrı, sağlayıcı bağlantıları ayrı. Workspace üyeliği ve proje yetkisi her okumada/işlemde. Sağlayıcı parolası/cookie'si toplanmaz. Relay oturumu Keychain/Keystore; entegrasyon anahtarı server secret store veya kullanıcının koşucusunda.
**Eşleme:** Repo için installation ID + sabit repo ID; Claude için workspace/env + session ID; Apple için app ID + platform; tümü Relay work item'a bağlanır. Commit SHA, workflow run ID ve build manifesti kullan. Yalnız PR numarası/benzer başlık ilişki kurmaz.

## 06 · Entegrasyonlar
**GitHub App:** Kullanıcı seçili repolara kurar. Metadata, Pull requests, Actions read; Issues/Checks/Deployments sadece gerektiğinde. pull_request, pull_request_review, workflow_run; kurulum/kaldırma ile kapsamı yenile. HMAC-SHA256 imzayı ham gövdede sabit zamanlı doğrula; dayanıklı yazdıktan sonra 2xx. Kaynak API ile kayıp teslimi uzlaştır.
**Claude Code Cloud:** SessionStart, SubagentStart/Stop yaşam döngüsü. Desteklenen auto-mode'da PostToolUse/SubagentHandback sonuç geri iletimine kanıt olabilir; başka ajana devir için açık iş akışı olayı. Dar kapsamlı bridge komutu veya MCP aracı izinli olayları gönderir; transkript/prompt/tool girdisi gönderilmez. Host ve egress'i doğrula, async teslimin son olayını teardown sonrası kontrol et. Gerekirse kısa senkron terminal teslimi veya kalıcı runner/artifact. Eski web oturumları linkle eşlenir. Managed Agents API ayrı, abonelik geçmişi değildir.
**Codex:** MVP'de link + PR eşlemesi. Kullanıcının giriş yaptığı resmi CLI üzerinden codex cloud list --json ile erişilen görevler opsiyonel; çalışma alanında doğrulanır. CLI listesinden danışma/devir çıkarılmaz. Kendi yönettiğimiz işlerde App Server/SDK/Agents API değerlendirilir.
**TestFlight:** CI manifesti: repo_id, workflow_run_id, head_sha, apple_app_id, platform, marketing_version, build_number. API'de processing ve seçilen beta grup ilişkisini ayrıca doğrula; dış testte beta review ve diğer uygunluk koşulları ayrı. Apple team API key'leri uygulama bazlı kısıtlanamadığı için geniş anahtarı varsayılan yapma. Dar yetki veya kullanıcının koşucusunu değerlendir. Yayın anahtarını telefona koyma.
**Sprint ve otomasyon:** Pilot backlog kaynağı Relay, manuel PR bağı. Linear/Jira daha sonra. SANDIK'ta workflow sonucu ile gerçek rapor/çıktı üretimi ayrı kanıt.

## 07 · Olay ve API sözleşmesi
**Alanlar:** schema_version, source, source_event_id, type, occurred_at, received_at, workspace_id, project_id, work_item_id, source_session_id (opsiyonel), from_actor_id, to_actor_id, causation_id, correlation_id, evidence_ref, metadata. Workspace/proje kimlikten eşlenir; istemci beyanı yetki vermez. UTC sakla, yerel saatle göster.
**Örnek JSON (fixture):**

    {"schema_version":1,"source":"claude_bridge",
     "source_event_id":"birdie-231-handoff-01",
     "type":"work.handoff_confirmed",
     "occurred_at":"2026-12-02T10:34:00Z",
     "work_item_id":"wi_birdie_join",
     "from_actor_id":"developer_efe","to_actor_id":"reviewer_deniz",
     "correlation_id":"review_231","causation_id":"birdie-231-consult-01",
     "evidence_ref":"pr_example_231"}

**Tipler:** session.started/ended; agent.started/stopped; work.consult_requested/answered; work.handoff_confirmed; review.requested/completed; owner.decision_requested/recorded/applied; demo.ready/accepted/revision_requested; pr.opened/merged; ci.queued/running/completed; build.uploaded/processing; beta.group_ready. Kanıtsız durumda animasyon yok.
**Tablolar:** workspaces, memberships, integrations, projects, project_sources, actors, external_sessions, work_items, sprints, event_log, outbox, work_item_projection, evidence_links, decisions, demos, device_subscriptions, user_project_playback. Tenant kapsamlı FK/unique, ilgili indeksler. Olayı düzenlemek yerine düzeltme olayı kaydet.
**Tekilleştirme:** UNIQUE(workspace_id, integration_id, source_event_id). GitHub aynı delivery içindeki alt olaylar için tür/varlık eki. Proje bazlı transaction lock ile monoton commit sırası seq; timestamp cursor değil. Geç gelen olayın nedenini causation_id ile bağla, eksik ebeveyni uydurma. Olay ve outbox aynı DB işlemi; worker retry/backoff + dead-letter.
**Uçlar:** POST /v1/webhooks/github · POST /v1/ingest/bridge · GET /v1/projects/{id}/snapshot (state + high_water_seq) · GET /v1/projects/{id}/events?after=... · GET /v1/projects/{id}/stream · PUT /v1/me/projects/{id}/playback · POST /v1/decisions/{id}/responses. Yetki kontrolü her uçta. Kararda Idempotency-Key + expected_version; eşzamanlı eski sürüme 409. Cursor opak ve proje kapsamlı. OpenAPI ve contract tests ilk sprintte.

## 08 · Arka plan, replay ve bildirim
**Server:** Telefonun açık kalmasına dayanmaz. App resume sırasında cursor'dan sayfalı fetch, stream reconnect ve periyodik uzlaştırma. İlk snapshot ile sonraki stream arasını cursor ile kapat. İstemcide SQLite cache, olay ID'si ile tekilleştirme.
**İki ilerleme:** last_synced_seq veri çekme, last_viewed_seq görüntüleme. Tamamlanmış hareket yeniden oynatılmaz; ekran kapanınca yarım kalan o olay tekrar sunulabilir. Filtreli replay için olay bazlı seen kaydı veya filtre kapsamında cursor; atlanan olay görülmüş sayılmaz. Pilot cihaz bazlı; cihazlar arası “görüldü” daha sonra.
**Kilit ekranı:** iOS native ActivityKit/APNs ile izin verilen kısa durum. Tam ofis animasyonu burada çalışmaz. Ana Ekran web uygulaması + Web Push ancak host ve gerçek iPhone'da opt-in doğrulanırsa pilot; push gecikse de catch-up sağlam. “3 yeni olay” → danıştı / devretti / sundu. Replay canlı projeyi geçmişe döndürmez, yalnız görsel geçmişi izletir.
**Bildirim:** Varsayılan yalnız karar ve demo; kritik hata isteğe bağlı. Tekrarları birleştir, sessiz saatler, proje bazında kapatma. Kilit ekranında özel PR/başlık varsayılan gizli. Deep link kartı açar; tekrar auth/üyelik kontrolü. Otomatik onay yok.

## 09 · Güvenlik ve işletim
**Sınırlar:** Minimum izin, kısa kapsamlı bridge token, TLS, payload/hız sınırı, URL doğrulama, tenant izolasyonu ve negatif test. Ajan özeti güvenilmeyen içerik, ekranda metin olarak göster; komuta dönüştürme. Karar ve release ayrı rol/audit. Gizli anahtar, tam transkript veya özel kod varsayılan olarak alınmaz. Bağlantı iptalinde ingest durur.
**Saklama:** Öneri: normalize olay 90 gün, maskeli teşhis logu 7 gün, karar kaydı ayrı politika. Dışa aktarım/silme, secret rotasyonu, veri bölgesi, yedek ve geri yükleme. Outbox retry/backoff+jitter, dead-letter, kontrollü yeniden oynatma. Kaynak kesintisinde “Son doğrulama” zamanı, sahte canlı nokta yok.
**Göstergeler:** Ingest ve commit→ekran gecikmesi, duplicate/geç olay, izin kaybı, outbox yaşı, Apple uzlaştırma hatası, eksik son olay, reconnect boşluğu. Pilot hedefi: commit→canlı p95 ≤2 sn; ≤100 olaylı catch-up p95 ≤3 sn (referans bağlantı); cihazda p95 kare ≤16,7 ms. Bunlar hedef, SLA değil.
**Maliyet:** Hareket/PR/CI için 0 ek model çağrısı. İsteğe bağlı özet açık talep, cache, token tavanı ile. DB, worker, trafik, push ve isteğe bağlı model ayrı ölçülür. Kullanımı görmeden fiyatlandırma sözü verme.

## 10 · Geliştirme sırası ve kabul
**P0 / Güvenilir sinyal:** Ayrı Birdie-Smash pilotu, bir PR ve bir gerçek Claude review. Açık devir ayrı sinyal. Son olay teardown sonrası DB'de. Duplicate ve retry bir kez görünür. İlk sırada gerçek egress testi.
**P1 / Ofis + replay:** 320/390/430 px, iPhone kilitte 3 olay, dönüşte sırayla tek kez. Mid-replay kesintisi, kaynak kesintisi, geç gelen neden, Reduce Motion, ekran okuyucu. Kullanıcı haritadan da listeden de aynı kanıta ulaşır.
**P2 / Karar + yayın:** Bir PR, bir CI, bir build ve beta grup. CI başarılı + Apple işliyor iken “teste hazır” çıkmaz. Eşzamanlı iki karardan biri kaydolur. İş akışı tüketmiyorsa “uygulandı” görünmez. Sonra opt-in bildirim testi.
**P3 / Ölçek:** SANDIK, ikinci kaynak, izolasyon/erişim iptali, başarısız aktarımı yeniden işleme. Ekip sayısı büyürse Mimari Plan. Pilot kullanım kanıtından sonra native Live Activity.
**Roller:** Tasarım: Figma komponentleri, storyboard, erişilebilir spec. Backend: şema, auth, ingest, sequence/outbox. Mobil: sahne, olay listesi, cache ve motion. QA: lock/resume, duplicate/late, CI/Apple ayrımı, negatif yetki. Pilot onayı, repo ve hesap izinleri kurulmadan önce alınır.

## Ek A · Altyapı ve arayüz teslim ölçüleri
**Read model eksenleri:** (1) Ajan: bilinmiyor, aktif, tamamladı, kesildi. (2) İş: backlog, planlandı, yürütülüyor, inceleme, blokeli, kabul edildi. (3) Karar: açık, kaydedildi, iletildi, uygulandı, süresi doldu. (4) Yayın: CI sırada/çalışıyor/başarılı/hatalı; Apple işliyor/geçerli/hatalı; grup uygun/bekliyor/bilinmiyor. Renk, ikon ve Türkçe etiket bu eksenlerden türetilir; tek bir global “yeşil” statü yok.
**Projection doğruluğu:** Snapshot, projection’ın gerçekten işlediği high_water_seq değerini döndürür, event log’un sonunu değil. API bunun sonrasını doldurur. Her yeni SSE sinyalinde hemen son cursor'dan fetch başlat, bir fetch zaten çalışıyorsa tek bir takip isteği kuyruğa al. SSE sinyali kaybolsa da açılış/resume uzlaştırır. Gap varsa UI flash yapmadan mevcut veri ile “Güncelleniyor” göster; commit sıra numarası ile nedensel grafik aynı şey değil.
**Karar uygulama:** Sunucu seçim kimliğini ve karar sürümünü kaydeder. İş akışı için outbox teslimi, başarılı callback ayrı kanıt. Çift dokunma veya iki cihazdan aynı karar audit’i tekrarlamamalı. Kullanıcı farklı bir seçenek seçmeye yetkili değilse UI ve API reddeder. Demo kabulü iş statüsünü değiştirebilir, hiçbir aşamada mağaza yayınını tetiklemez.
**Tasarım parçaları:** ProjectSwitcher, FreshnessBadge, OfficeStage, AgentPin, EventCard, DecisionCard, ReleaseChain, SprintCounter, ReplayTray. Her parça default/loading/empty/offline/error ve 200% metinde denenir. EventCard hiç ikon yüklenmese de tek başına okunur. Bildirim izni uygulama ilk açılışında değil, kullanıcı ilk kez ilgili proje için uyarı açtığında istenir.
**Kabul örnekleri:** Aynı GitHub teslimi 3 defa → 1 olay; PR ve build farklı SHA → ayrık zincir; kapanan Claude agent açık devir yok → yürüyüş yok; iPhone kilitte 3 semantik olay → listede 3 ve sırayla animasyon; offline 24 saat → son doğrulama görünür; üyelik iptal → yeni veriye erişim yok ve yerel kapsam temizlenir. Bunlar otomatik test fixture’ı + gerçek cihaz provası olarak ayrı raporlanır.

## Kaynaklar
- Relay örnek verili prototip: https://relay-agent-akisi.stablecurlew16.chatgpt.site
- GitHub olayları: https://docs.github.com/en/webhooks/webhook-events-and-payloads
- GitHub imza doğrulama: https://docs.github.com/en/webhooks/using-webhooks/validating-webhook-deliveries
- Claude hook sözleşmesi: https://code.claude.com/docs/en/hooks
- Claude Cloud ortamı: https://code.claude.com/docs/en/claude-code-on-the-web
- Codex CLI developer commands: https://learn.chatgpt.com/docs/developer-commands?surface=cli
- Codex harness entegrasyonları: https://developers.openai.com/blog/codex-as-a-platform
- Apple beta grup build'leri: https://developer.apple.com/documentation/appstoreconnectapi/get-v1-betagroups-_id_-builds
- Apple API anahtar kapsamı: https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/
- Apple Live Activities: https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities
- WebKit Web Push: https://webkit.org/blog/13878/web-push-for-web-apps-on-ios-and-ipados/
- Supabase Realtime yetkilendirme: https://supabase.com/docs/guides/realtime/authorization
