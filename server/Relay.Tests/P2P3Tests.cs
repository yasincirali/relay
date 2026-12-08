using System.Net;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Microsoft.Extensions.DependencyInjection;
using Relay.Api;
using Relay.Api.Apple;
using Relay.Api.Events;
using Relay.Api.Notify;

namespace Relay.Tests;

/// <summary>P2 (Apple doğrulaması, opt-in bildirim) ve P3 (ikinci kaynak, erişim iptali, yeniden işleme) kabulü.</summary>
public sealed partial class AcceptanceTests
{
    Notifier Notifier => h.Factory.Services.GetRequiredService<Notifier>();
    AppleVerifier Apple => h.Factory.Services.GetRequiredService<AppleVerifier>();

    /// <summary>Tarayıcı tarafı: abonelik anahtarı + gelen gövdeyi çözen RFC 8291 alıcısı.</summary>
    sealed class Browser : IDisposable
    {
        public ECDiffieHellman Key { get; } = ECDiffieHellman.Create(ECCurve.NamedCurves.nistP256);
        public byte[] Auth { get; } = RandomNumberGenerator.GetBytes(16);
        public byte[] Public
        {
            get { var q = Key.ExportParameters(false).Q; return new byte[] { 4 }.Concat(q.X!).Concat(q.Y!).ToArray(); }
        }
        public object Subscription(string endpoint = "https://fcm.googleapis.com/fcm/send/test-device") =>
            new { endpoint, keys = new { p256dh = B64.Encode(Public), auth = B64.Encode(Auth) } };

        public JsonObject Decrypt(byte[] body)
        {
            var salt = body[..16];
            var idLen = body[20];
            var asPublic = body[21..(21 + idLen)];
            var cipher = body[(21 + idLen)..^16];
            var tag = body[^16..];
            using var peer = ECDiffieHellman.Create(new ECParameters
            {
                Curve = ECCurve.NamedCurves.nistP256, Q = new ECPoint { X = asPublic[1..33], Y = asPublic[33..65] },
            });
            var shared = Key.DeriveRawSecretAgreement(peer.PublicKey);
            var info = Encoding.ASCII.GetBytes("WebPush: info\0").Concat(Public).Concat(asPublic).ToArray();
            var ikm = HKDF.DeriveKey(HashAlgorithmName.SHA256, shared, 32, Auth, info);
            var cek = HKDF.DeriveKey(HashAlgorithmName.SHA256, ikm, 16, salt, Encoding.ASCII.GetBytes("Content-Encoding: aes128gcm\0"));
            var nonce = HKDF.DeriveKey(HashAlgorithmName.SHA256, ikm, 12, salt, Encoding.ASCII.GetBytes("Content-Encoding: nonce\0"));
            var plain = new byte[cipher.Length];
            using (var gcm = new AesGcm(cek, 16)) gcm.Decrypt(nonce, cipher, tag, plain);
            Assert.Equal(2, plain[^1]);
            return JsonNode.Parse(plain[..^1])!.AsObject();
        }

        public void Dispose() => Key.Dispose();
    }

    [Fact]
    public void Web_push_govdesi_RFC8291_ile_sifrelenir_ve_cozulur()
    {
        using var b = new Browser();
        var body = WebPush.Encrypt("""{"title":"Relay"}"""u8.ToArray(), b.Public, b.Auth);
        Assert.Equal("Relay", b.Decrypt(body)["title"]!.ToString());
        Assert.False(WebPush.EndpointAllowed("https://evil.example/fcm.googleapis.com"));
        Assert.False(WebPush.EndpointAllowed("http://fcm.googleapis.com/x"));
        Assert.True(WebPush.EndpointAllowed("https://web.push.apple.com/abc"));
    }

    [Fact]
    public async Task Bildirim_opt_in_karar_bildirir_detay_gizli_tekrar_gondermez()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        using var b = new Browser();
        var put = await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "web-1", platform = "web", enabled = true, subscription = b.Subscription() });
        Assert.Equal(HttpStatusCode.OK, put.StatusCode);
        h.PushFake.Requests.Clear();
        h.PushFake.Respond = _ => new HttpResponseMessage(HttpStatusCode.Created);

        await Notifier.RunOnceAsync(DateTimeOffset.UtcNow); // ilk tur: geçmiş bildirilmez, imleç kurulur
        var decision = await RequestDecisionAsync(p);
        Assert.Equal(1, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow));
        var (req, body) = h.PushFake.Requests.Single();
        Assert.StartsWith("vapid t=", req.Headers.GetValues("Authorization").Single());
        Assert.Equal("aes128gcm", req.Content!.Headers.ContentEncoding.Single());
        var msg = b.Decrypt(body);
        Assert.Equal("Relay", msg["title"]!.ToString());          // proje adı kilit ekranında yok
        Assert.Equal("1 karar bekliyor", msg["body"]!.ToString()); // soru metni yok
        Assert.Contains($"decision={decision}", msg["url"]!.ToString());
        Assert.Equal(0, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow));
    }

    [Fact]
    public async Task Ajan_bekleyince_30_sn_sonra_bir_kez_bildirilir()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        using var b = new Browser();
        await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "web-w", platform = "web", enabled = true, subscription = b.Subscription() });
        await Notifier.RunOnceAsync(DateTimeOffset.UtcNow); // imleç kurulur
        h.PushFake.Requests.Clear();
        h.PushFake.Respond = _ => new HttpResponseMessage(HttpStatusCode.Created);
        await h.ScalarAsync("""
            insert into actors(workspace_id, project_id, actor_key, display_name, role, desk, activity, activity_at)
            values ($1, $2, 'claude-w1', 'Claude w1', 'agent', 'aktif', '{"waiting":"permission","waiting_tool":"Bash"}', now() - interval '1 minute'),
                   ($1, $2, 'claude-w2', 'Claude w2', 'agent', 'aktif', '{"waiting":"input"}', now())
            returning 1
            """, p.WorkspaceId, p.ProjectId);

        Assert.Equal(1, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow)); // w2 henüz 30 sn beklemedi
        Assert.Equal("Bir ajan seni bekliyor", b.Decrypt(h.PushFake.Requests.Single().Body)["body"]!.ToString()); // ayrıntı gizli varsayılan
        Assert.Equal(0, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow));      // aynı bekleme tekrar gitmez
        Assert.Equal(1, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow.AddMinutes(1))); // w2 artık bekliyor
    }

    [Fact]
    public async Task Bekleme_bildirimi_ayrinti_acikken_thread_notunu_yazar()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        using var b = new Browser();
        await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "web-wn", platform = "web", enabled = true, hide_details = false, subscription = b.Subscription() });
        await Notifier.RunOnceAsync(DateTimeOffset.UtcNow);
        h.PushFake.Requests.Clear();
        h.PushFake.Respond = _ => new HttpResponseMessage(HttpStatusCode.Created);
        await h.ScalarAsync("""
            insert into actors(workspace_id, project_id, actor_key, display_name, role, desk, activity, activity_at)
            values ($1, $2, 'claude-wn', 'Claude wn', 'agent', 'aktif', '{"waiting":"input","note":"Sabah özeti yazılıyor"}', now() - interval '1 minute')
            returning 1
            """, p.WorkspaceId, p.ProjectId);
        Assert.Equal(1, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow));
        Assert.Equal("Claude wn cevabını bekliyor · Sabah özeti yazılıyor", b.Decrypt(h.PushFake.Requests.Single().Body)["body"]!.ToString());
    }

    [Fact]
    public async Task Gun_sonu_ozeti_21_den_sonra_gunde_bir_kez_bir_sey_bittiyse()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        using var b = new Browser();
        await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "web-d", platform = "web", enabled = true, subscription = b.Subscription() });
        h.PushFake.Respond = _ => new HttpResponseMessage(HttpStatusCode.Created);
        var (inst, repo) = await SourceIds(p);
        var merged = JsonNode.Parse(PrOpened(repo, inst, 88))!.AsObject();
        merged["action"] = "closed";
        merged["pull_request"]!["merged"] = true;
        merged["pull_request"]!["merge_commit_sha"] = "dg-" + p.ProjectId.ToString("N")[..8];
        merged["pull_request"]!["merged_at"] = "2026-11-20T08:00:00Z";
        await PostGitHub(merged.ToJsonString(), "dlv-dg-" + p.ProjectId.ToString("N")[..8]);

        Assert.Equal(0, await Notifier.DigestAsync(DateTimeOffset.Parse("2026-11-20T15:00:00Z"))); // 18:00 TR: erken
        h.PushFake.Requests.Clear();
        Assert.Equal(1, await Notifier.DigestAsync(DateTimeOffset.Parse("2026-11-20T18:30:00Z"))); // 21:30 TR
        Assert.Equal("Bugün 1 PR birleşti", b.Decrypt(h.PushFake.Requests.Single().Body)["body"]!.ToString());
        Assert.Equal(0, await Notifier.DigestAsync(DateTimeOffset.Parse("2026-11-20T19:30:00Z")));  // aynı gün ikinci kez yok
        Assert.Equal(0, await Notifier.DigestAsync(DateTimeOffset.Parse("2026-11-21T18:30:00Z")));  // ertesi gün biten yok
    }

    [Fact]
    public async Task Sabah_ozeti_gece_bitenleri_08de_bir_kez_bildirir()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        using var b = new Browser();
        await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "web-mo", platform = "web", enabled = true, subscription = b.Subscription() });
        h.PushFake.Respond = _ => new HttpResponseMessage(HttpStatusCode.Created);
        var (inst, repo) = await SourceIds(p);
        var merged = JsonNode.Parse(PrOpened(repo, inst, 77))!.AsObject();
        merged["action"] = "closed";
        merged["pull_request"]!["merged"] = true;
        merged["pull_request"]!["merge_commit_sha"] = "mo-" + p.ProjectId.ToString("N")[..8];
        merged["pull_request"]!["merged_at"] = "2026-11-24T23:00:00Z"; // 02:00 TR
        await PostGitHub(merged.ToJsonString(), "dlv-mo-" + p.ProjectId.ToString("N")[..8]);

        Assert.Equal(0, await Notifier.DigestAsync(DateTimeOffset.Parse("2026-11-25T04:00:00Z"), morning: true)); // 07:00 TR: erken
        h.PushFake.Requests.Clear();
        Assert.Equal(1, await Notifier.DigestAsync(DateTimeOffset.Parse("2026-11-25T05:30:00Z"), morning: true)); // 08:30 TR
        var msg = b.Decrypt(h.PushFake.Requests.Single().Body);
        Assert.Equal("Gece 1 PR birleşti", msg["body"]!.ToString());
        Assert.Equal(0, await Notifier.DigestAsync(DateTimeOffset.Parse("2026-11-25T07:00:00Z"), morning: true)); // bir kez
        Assert.Equal(0, await Notifier.DigestAsync(DateTimeOffset.Parse("2026-11-26T10:00:00Z"), morning: true)); // 13:00 TR: pencere kapalı
    }

    [Fact]
    public async Task CI_hatasi_bildirimi_isi_ve_PRi_yazar()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        using var b = new Browser();
        await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "web-ci", platform = "web", enabled = true, failures = true, hide_details = false, subscription = b.Subscription() });
        await Notifier.RunOnceAsync(DateTimeOffset.UtcNow); // imleç kurulur
        h.PushFake.Respond = _ => new HttpResponseMessage(HttpStatusCode.Created);
        var (inst, repo) = await SourceIds(p);
        var sha = "ci-" + p.ProjectId.ToString("N")[..8];
        await PostGitHub(PrOpened(repo, inst, 55, sha), "dlv-cipr-" + sha);
        var run = new JsonObject
        {
            ["action"] = "completed", ["installation"] = new JsonObject { ["id"] = inst }, ["repository"] = new JsonObject { ["id"] = repo },
            ["workflow_run"] = new JsonObject { ["id"] = 8055, ["head_sha"] = sha, ["head_branch"] = "fix", ["name"] = "server", ["run_number"] = 7, ["conclusion"] = "failure", ["updated_at"] = "2026-12-02T08:00:00Z" },
        }.ToJsonString();
        await PostGitHub(run, "dlv-cirun-" + sha, "workflow_run");
        h.PushFake.Requests.Clear();
        Assert.Equal(1, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow));
        var body = b.Decrypt(h.PushFake.Requests.Single().Body)["body"]!.ToString();
        Assert.StartsWith("CI kırmızı: server #7 · PR #55", body);

        // Aynı dalda ilk yeşil "düzeldi" der, ikinci yeşil susar (tur 14).
        foreach (var (id, conclusion) in new[] { (8056, "success"), (8057, "success") })
        {
            var again = JsonNode.Parse(run)!.AsObject();
            again["workflow_run"]!["id"] = id;
            again["workflow_run"]!["run_number"] = id - 8048;
            again["workflow_run"]!["conclusion"] = conclusion;
            again["workflow_run"]!["updated_at"] = "2026-12-02T10:30:00Z"; // kırmızıdan 2,5 sa sonra
            await PostGitHub(again.ToJsonString(), $"dlv-cirun-{id}-" + sha, "workflow_run");
        }
        h.PushFake.Requests.Clear();
        Assert.Equal(1, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow));
        Assert.StartsWith("CI düzeldi (2 sa sonra): server #8", b.Decrypt(h.PushFake.Requests.Single().Body)["body"]!.ToString());
    }

    [Fact]
    public async Task Apple_reddi_hata_tercihiyle_bildirilir_testflight_sayilmaz()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        using var b = new Browser();
        await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "web-rj", platform = "web", enabled = true, failures = true, subscription = b.Subscription() });
        await Notifier.RunOnceAsync(DateTimeOffset.UtcNow); // imleç kurulur
        h.PushFake.Respond = _ => new HttpResponseMessage(HttpStatusCode.Created);
        h.PushFake.Requests.Clear();
        // Apple doğrulayıcısının yazacağı olay (kaynak apple, dış grup, beta incelemesi reddedildi).
        await using (var conn = await h.Db.OpenConnectionAsync())
        await using (var tx = await conn.BeginTransactionAsync())
        {
            await using var q = new Npgsql.NpgsqlCommand("select id from integrations where workspace_id = $1 limit 1", conn, tx);
            q.Parameters.AddWithValue(p.WorkspaceId);
            var integration = (Guid)(await q.ExecuteScalarAsync())!;
            var meta = new JsonObject { ["head_sha"] = "rj-" + p.ProjectId.ToString("N")[..6], ["group_name"] = "Dış", ["group_type"] = "external", ["beta_review_state"] = "rejected" };
            await EventAppender.AppendAsync(conn, tx, new IngestScope(p.WorkspaceId, p.ProjectId, integration),
                new EventInput(1, "apple", "apple:rj:" + p.ProjectId, "beta.group_ready", DateTimeOffset.UtcNow, Metadata: meta), default);
            await tx.CommitAsync();
        }
        Assert.Equal(1, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow));
        Assert.Equal("1 build Apple reddetti", b.Decrypt(h.PushFake.Requests.Single().Body)["body"]!.ToString());
    }

    [Fact]
    public async Task Gun_sonu_ozeti_ayni_tarayicida_projeleri_tek_bildirimde_toplar()
    {
        var owner = Guid.NewGuid();
        using var b = new Browser();
        h.PushFake.Respond = _ => new HttpResponseMessage(HttpStatusCode.Created);
        var names = new List<string>();
        foreach (var n in new[] { 91, 92 })
        {
            var p = await h.NewProjectAsync(owner);
            names.Add((await h.Client(owner).GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/snapshot"))!["project"]!["name"]!.ToString());
            await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
                new { device_id = "web-dt", platform = "web", enabled = true, hide_details = false, subscription = b.Subscription() });
            var (inst, repo) = await SourceIds(p);
            var merged = JsonNode.Parse(PrOpened(repo, inst, n))!.AsObject();
            merged["action"] = "closed";
            merged["pull_request"]!["merged"] = true;
            merged["pull_request"]!["merge_commit_sha"] = "dt-" + p.ProjectId.ToString("N")[..8];
            merged["pull_request"]!["merged_at"] = "2026-11-18T08:00:00Z";
            await PostGitHub(merged.ToJsonString(), "dlv-dt-" + p.ProjectId.ToString("N")[..8]);
        }
        h.PushFake.Requests.Clear();
        Assert.Equal(1, await Notifier.DigestAsync(DateTimeOffset.Parse("2026-11-18T18:30:00Z")));
        var msg = b.Decrypt(h.PushFake.Requests.Single().Body);
        Assert.Equal("Gün sonu", msg["title"]!.ToString());
        foreach (var n in names) Assert.Contains($"{n}: 1 PR birleşti", msg["body"]!.ToString());
    }

    [Fact]
    public async Task Bildirim_sessiz_saatte_gitmez_biten_abonelik_kapanir_yabanci_adres_reddedilir()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        using var b = new Browser();
        var bad = await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "web-2", platform = "web", enabled = true, subscription = b.Subscription("https://169.254.169.254/latest") });
        Assert.Equal(HttpStatusCode.BadRequest, bad.StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await h.Client(Guid.NewGuid()).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "x", platform = "web", enabled = true })).StatusCode);

        var tz = TimeZoneInfo.FindSystemTimeZoneById("Europe/Istanbul");
        var local = TimeOnly.FromDateTime(TimeZoneInfo.ConvertTime(DateTimeOffset.UtcNow, tz).DateTime);
        await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications", new
        {
            device_id = "web-2", platform = "web", enabled = true, subscription = b.Subscription(),
            quiet_start = local.AddMinutes(-30).ToString("HH:mm"), quiet_end = local.AddMinutes(30).ToString("HH:mm"),
        });
        await Notifier.RunOnceAsync(DateTimeOffset.UtcNow);
        await RequestDecisionAsync(p);
        Assert.Equal(0, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow));

        await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "web-2", platform = "web", enabled = true });
        h.PushFake.Respond = _ => new HttpResponseMessage(HttpStatusCode.Gone);
        await PostBridge(p.Bridge, Ev("demo-" + Guid.NewGuid().ToString("N")[..6], "demo.ready", "2026-12-02T09:00:00Z", "efe", "owner", "wi_x",
            new { what_changed = "Arkadaşla oyna", test_steps = "Menüden aç" }));
        Assert.Equal(0, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow));
        var prefs = await h.Client(owner).GetFromJsonAsync<JsonObject>($"/v1/me/projects/{p.ProjectId}/notifications?device_id=web-2");
        Assert.False(prefs!["enabled"]!.GetValue<bool>());
        Assert.False(prefs["subscribed"]!.GetValue<bool>());
        h.PushFake.Respond = _ => new HttpResponseMessage(HttpStatusCode.Created);
    }

    [Fact]
    public async Task Apple_API_dogrulamasi_CI_beyanini_ezer_grup_baglaninca_teste_hazir()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var app = "app-" + Guid.NewGuid().ToString("N")[..6];
        await h.ScalarAsync("with u as (update projects set apple_app_id = $1, apple_beta_group_id = 'grp1' where id = $2 returning 1) select count(*) from u", app, p.ProjectId);
        var (inst, repo) = await SourceIds(p);
        using var browser = new Browser();
        await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "web-tf", platform = "web", enabled = true, subscription = browser.Subscription() });
        await Notifier.RunOnceAsync(DateTimeOffset.UtcNow); // imleç kurulur
        h.PushFake.Respond = _ => new HttpResponseMessage(HttpStatusCode.Created);
        var sha = "sha-" + app;
        var run = new JsonObject
        {
            ["action"] = "completed", ["installation"] = new JsonObject { ["id"] = inst }, ["repository"] = new JsonObject { ["id"] = repo },
            ["workflow_run"] = new JsonObject { ["id"] = 1, ["head_sha"] = sha, ["name"] = "ios", ["run_number"] = 1, ["conclusion"] = "success", ["updated_at"] = "2026-12-02T08:00:00Z" },
        }.ToJsonString();
        Assert.Equal(HttpStatusCode.OK, (await PostGitHub(run, "dlv-" + app, "workflow_run")).StatusCode);
        JsonObject M(object? extra = null)
        {
            var o = new JsonObject { ["repo_id"] = repo, ["workflow_run_id"] = "1", ["head_sha"] = sha, ["apple_app_id"] = app, ["platform"] = "IOS", ["marketing_version"] = "1.0", ["build_number"] = "9", ["verified_by"] = "apple_api" };
            if (extra is not null) foreach (var kv in System.Text.Json.JsonSerializer.SerializeToNode(extra)!.AsObject()) o[kv.Key] = kv.Value?.DeepClone();
            return o;
        }
        // CI kendini "Apple doğruladı" diye işaretlemeye çalışsa da işaret silinir.
        await PostBridge(p.Ci, new { events = new[]
        {
            Ev("u1", "build.uploaded", "2026-12-02T08:01:00Z", meta: M()),
            Ev("u2", "build.processing", "2026-12-02T08:02:00Z", meta: M(new { processing_state = "VALID" })),
            Ev("u3", "beta.group_ready", "2026-12-02T08:03:00Z", meta: M(new { group_name = "İç", group_type = "internal" })),
        } });
        var chain = (await Snapshot(owner, p.ProjectId))["state"]!["releases"]![sha]!;
        Assert.True(chain["ready_for_test"]!.GetValue<bool>());
        Assert.False(chain["apple_verified"]!.GetValue<bool>());
        Assert.Equal(0, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow)); // CI'ın "TestFlight'ta" beyanı bildirim değildir

        string state = "PROCESSING";
        h.AppleFake.Requests.Clear();
        h.AppleFake.Respond = req => new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new StringContent(new JsonObject
            {
                ["data"] = new JsonArray(new JsonObject
                {
                    ["type"] = "builds", ["id"] = "build-" + app,
                    ["attributes"] = new JsonObject { ["processingState"] = state },
                    ["relationships"] = new JsonObject { ["betaGroups"] = new JsonObject { ["data"] = state == "VALID"
                        ? new JsonArray(new JsonObject { ["type"] = "betaGroups", ["id"] = "grp1" }) : new JsonArray() } },
                }),
                ["included"] = new JsonArray(new JsonObject
                {
                    ["type"] = "betaGroups", ["id"] = "grp1", ["attributes"] = new JsonObject { ["name"] = "İç Test", ["isInternalGroup"] = true },
                }),
            }.ToJsonString(), Encoding.UTF8, "application/json"),
        };
        Assert.True(await Apple.RunOnceAsync() >= 1);
        var (req0, _) = h.AppleFake.Requests.First(r => r.Req.RequestUri!.Query.Contains(app));
        Assert.Equal(3, req0.Headers.Authorization!.Parameter!.Split('.').Length);
        Assert.Contains("filter[version]=9", Uri.UnescapeDataString(req0.RequestUri!.Query));
        chain = (await Snapshot(owner, p.ProjectId))["state"]!["releases"]![sha]!;
        Assert.Equal("processing", chain["apple"]!.ToString());   // Apple'ın kendi sözü beyanı geçer
        Assert.True(chain["apple_verified"]!.GetValue<bool>());
        Assert.False(chain["ready_for_test"]!.GetValue<bool>());

        // Ayrıntı açıkken bildirim hangi PR olduğunu söyler: build'in commit'i birleşen PR'ın merge commit'i (tur 5).
        var merged = JsonNode.Parse(PrOpened(repo, inst, 77))!.AsObject();
        merged["action"] = "closed";
        merged["pull_request"]!["title"] = "Ofis düzeni";
        merged["pull_request"]!["merged"] = true;
        merged["pull_request"]!["merge_commit_sha"] = sha;
        merged["pull_request"]!["merged_at"] = "2026-12-02T07:59:00Z";
        await PostGitHub(merged.ToJsonString(), "dlv-m-" + app);
        await h.Client(owner).PutAsJsonAsync($"/v1/me/projects/{p.ProjectId}/notifications",
            new { device_id = "web-tf", platform = "web", enabled = true, subscription = browser.Subscription(), hide_details = false });
        await Notifier.RunOnceAsync(DateTimeOffset.UtcNow);
        state = "VALID";
        await Apple.RunOnceAsync();
        h.PushFake.Requests.Clear();
        Assert.Equal(1, await Notifier.RunOnceAsync(DateTimeOffset.UtcNow));
        Assert.Equal("TestFlight'ta: PR #77 · Ofis düzeni", browser.Decrypt(h.PushFake.Requests.Single().Body)["body"]!.ToString());
        chain = (await Snapshot(owner, p.ProjectId))["state"]!["releases"]![sha]!;
        Assert.True(chain["ready_for_test"]!.GetValue<bool>());
        Assert.True(chain["apple_verified"]!.GetValue<bool>());
        Assert.Equal("İç Test", chain["group_name"]!.ToString());
        var before = await h.ScalarAsync("select count(*) from event_log where project_id = $1", p.ProjectId);
        await Apple.RunOnceAsync(); // bitmiş zincir yeniden sorulmaz, olay çoğalmaz
        Assert.Equal(before, await h.ScalarAsync("select count(*) from event_log where project_id = $1", p.ProjectId));
    }

    [Fact]
    public async Task Sahip_kaynagi_iptal_edince_ingest_durur_uye_iptal_edemez()
    {
        var owner = Guid.NewGuid();
        var member = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        await h.AddMemberAsync(p.WorkspaceId, member, "member");
        var src = await h.Client(member).GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/sources");
        Assert.Equal(3, src!["sources"]!.AsArray().Count);
        Assert.False(src["can_manage"]!.GetValue<bool>());
        Assert.Equal(HttpStatusCode.Forbidden, (await h.Client(member).PostAsync($"/v1/projects/{p.ProjectId}/sources/{p.BridgeIntegration}/revoke", null)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await PostBridge(p.Bridge, Ev("ok1", "agent.started", "2026-12-02T08:00:00Z", "efe"))).StatusCode);

        Assert.Equal(HttpStatusCode.OK, (await h.Client(owner).PostAsync($"/v1/projects/{p.ProjectId}/sources/{p.BridgeIntegration}/revoke", null)).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await PostBridge(p.Bridge, Ev("ok2", "agent.stopped", "2026-12-02T08:01:00Z", "efe"))).StatusCode);
        // Başka projenin kaynağı bu projeden iptal edilemez (izolasyon).
        var other = await h.NewProjectAsync(owner);
        Assert.Equal(HttpStatusCode.NotFound, (await h.Client(owner).PostAsync($"/v1/projects/{p.ProjectId}/sources/{other.BridgeIntegration}/revoke", null)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await PostBridge(other.Bridge, Ev("ok3", "agent.started", "2026-12-02T08:02:00Z", "efe"))).StatusCode);
    }

    [Fact]
    public async Task Olu_aktarim_yeniden_islenir_olay_ikinci_kez_gorunmez()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        await PostBridge(p.Bridge, Ev("dl1", "agent.started", "2026-12-02T08:00:00Z", "efe"));
        await h.ScalarAsync("with u as (update outbox set dead_at = now(), attempts = 8, last_error = 'TimeoutException' where project_id = $1 returning 1) select count(*) from u", p.ProjectId);
        var dl = await h.Client(owner).GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/dead-letters");
        Assert.Equal(1, dl!["dead"]!.GetValue<long>());
        Assert.Equal("TimeoutException", dl["last_error"]!.ToString());

        var viewer = Guid.NewGuid();
        await h.AddMemberAsync(p.WorkspaceId, viewer, "viewer");
        Assert.Equal(HttpStatusCode.Forbidden, (await h.Client(viewer).PostAsync($"/v1/projects/{p.ProjectId}/dead-letters/requeue", null)).StatusCode);
        var rq = await (await h.Client(owner).PostAsync($"/v1/projects/{p.ProjectId}/dead-letters/requeue", null)).Content.ReadFromJsonAsync<JsonObject>();
        Assert.Equal(1, rq!["requeued"]!.GetValue<int>());
        var snap = await Snapshot(owner, p.ProjectId);
        Assert.Equal("active", snap["state"]!["actors"]!["efe"]!["state"]!.ToString());
        Assert.Equal(0, await h.ScalarAsync("select count(*) from outbox where project_id = $1 and done_at is null", p.ProjectId));
    }

    [Fact]
    public async Task Ikinci_kaynak_codex_linki_yalniz_oturum_bildirir_ikinci_proje_ayni_alanda()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var codex = await Admin.AddSourceAsync(h.Db, p.ProjectId, "codex_link", "codex-" + Guid.NewGuid().ToString("N")[..6]);
        var ok = await PostBridge(codex, new Dictionary<string, object?>
        {
            ["schema_version"] = 1, ["source_event_id"] = "cx1", ["type"] = "session.started", ["occurred_at"] = "2026-12-02T08:00:00Z",
            ["from_actor_id"] = "codex", ["evidence_ref"] = "codex_task_1",
            ["metadata"] = new { evidence_kind = "session", evidence_label = "Codex görevi", evidence_url = "https://chatgpt.com/codex/tasks/abc", pr_number = 231 },
        });
        Assert.Equal(HttpStatusCode.OK, ok.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await PostBridge(codex, Ev("cx2", "work.handoff_confirmed", "2026-12-02T08:01:00Z", "codex", "deniz"))).StatusCode);
        Assert.Equal(1, await h.ScalarAsync("select count(*) from evidence_links where project_id = $1 and kind = 'session'", p.ProjectId));

        var second = await Admin.CreateProjectAsync(h.Db, owner, "-", "Sandık otomasyonları", "sandik-" + Guid.NewGuid().ToString("N")[..6], null,
            "inst-" + Guid.NewGuid().ToString("N")[..6], "repo-" + Guid.NewGuid().ToString("N")[..6], null, p.WorkspaceId);
        Assert.Equal(p.WorkspaceId, second.WorkspaceId);
        var mine = await h.Client(owner).GetFromJsonAsync<JsonObject>("/v1/me/projects");
        Assert.Equal(2, mine!["projects"]!.AsArray().Count);
    }

    [Fact]
    public async Task Bilinmeyen_API_yolu_web_sayfasina_dusmez()
    {
        var res = await h.Client(Guid.NewGuid()).GetAsync("/v1/yok-boyle-bir-uc");
        Assert.Equal(HttpStatusCode.NotFound, res.StatusCode);
        Assert.Equal("nosniff", res.Headers.GetValues("X-Content-Type-Options").Single());
    }
}
