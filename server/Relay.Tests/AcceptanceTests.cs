using System.Net;
using System.Net.Http.Json;
using System.Text;
using System.Text.Json.Nodes;
using Relay.Api;
using Relay.Api.Infra;

namespace Relay.Tests;

/// <summary>Şartname Ek A "Kabul örnekleri" ve P0/P2 maddeleri, otomatik fixture olarak.</summary>
[Collection("db")]
public sealed partial class AcceptanceTests(TestHost h)
{
    static string PrOpened(string repoId, string inst, int number = 231, string sha = "a1b2c3d") => new JsonObject
    {
        ["action"] = "opened",
        ["installation"] = new JsonObject { ["id"] = inst },
        ["repository"] = new JsonObject { ["id"] = repoId },
        ["pull_request"] = new JsonObject
        {
            ["number"] = number, ["html_url"] = $"https://github.com/x/y/pull/{number}", ["updated_at"] = "2026-12-02T07:30:00Z",
            ["head"] = new JsonObject { ["sha"] = sha }, ["user"] = new JsonObject { ["login"] = "efe" },
        },
    }.ToJsonString();

    async Task<HttpResponseMessage> PostGitHub(string body, string delivery, string evt = "pull_request", string? sig = null)
    {
        var req = new HttpRequestMessage(HttpMethod.Post, "/v1/webhooks/github") { Content = new StringContent(body, Encoding.UTF8, "application/json") };
        req.Headers.Add("X-GitHub-Event", evt);
        req.Headers.Add("X-GitHub-Delivery", delivery);
        req.Headers.Add("X-Hub-Signature-256", sig ?? TestHost.Sign(body));
        return await h.Client().SendAsync(req);
    }

    async Task<HttpResponseMessage> PostBridge(string token, object body)
    {
        var req = new HttpRequestMessage(HttpMethod.Post, "/v1/ingest/bridge") { Content = JsonContent.Create(body) };
        req.Headers.Authorization = new("Bearer", token);
        return await h.Client().SendAsync(req);
    }

    static object Ev(string id, string type, string at, string? from = null, string? to = null, string? wi = null, object? meta = null) => new Dictionary<string, object?>
    {
        ["schema_version"] = 1, ["source_event_id"] = id, ["type"] = type, ["occurred_at"] = at,
        ["from_actor_id"] = from, ["to_actor_id"] = to, ["work_item_id"] = wi, ["metadata"] = meta,
    };

    async Task<JsonObject> Snapshot(Guid user, Guid project)
    {
        await h.Projector.DrainOnceAsync();
        return (await h.Client(user).GetFromJsonAsync<JsonObject>($"/v1/projects/{project}/snapshot"))!;
    }

    [Fact]
    public async Task Healthz_canlidaki_commiti_soyler_yoksa_null()
    {
        var j = (await h.Client().GetFromJsonAsync<JsonObject>("/healthz"))!;
        Assert.True(j["ok"]!.GetValue<bool>());
        Assert.True(j.ContainsKey("commit")); // testte RENDER_GIT_COMMIT yok → null
    }

    [Fact]
    public async Task Ayni_GitHub_teslimi_uc_kez_gelince_tek_olay_olur()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var (inst, repo) = await SourceIds(p);
        var body = PrOpened(repo, inst);
        for (var i = 0; i < 3; i++) Assert.Equal(HttpStatusCode.OK, (await PostGitHub(body, "dlv-1")).StatusCode);
        Assert.Equal(1, await h.ScalarAsync("select count(*) from event_log where project_id = $1", p.ProjectId));
        Assert.Equal(1, await h.ScalarAsync("select last_seq from projects where id = $1", p.ProjectId));
    }

    [Fact]
    public async Task Eszamanli_ayni_teslim_de_tek_olay_olur()
    {
        var p = await h.NewProjectAsync(Guid.NewGuid());
        var (inst, repo) = await SourceIds(p);
        var body = PrOpened(repo, inst);
        var results = await Task.WhenAll(Enumerable.Range(0, 5).Select(_ => PostGitHub(body, "dlv-par")));
        Assert.All(results, r => Assert.Equal(HttpStatusCode.OK, r.StatusCode));
        Assert.Equal(1, await h.ScalarAsync("select count(*) from event_log where project_id = $1", p.ProjectId));
    }

    [Fact]
    public async Task Imzasi_bozuk_webhook_reddedilir_ve_yazilmaz()
    {
        var p = await h.NewProjectAsync(Guid.NewGuid());
        var (inst, repo) = await SourceIds(p);
        var body = PrOpened(repo, inst);
        var bad = await PostGitHub(body, "dlv-bad", sig: TestHost.Sign(body + " "));
        Assert.Equal(HttpStatusCode.Unauthorized, bad.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await PostGitHub(body, "dlv-bad2", sig: "sha256=zz")).StatusCode);
        Assert.Equal(0, await h.ScalarAsync("select count(*) from event_log where project_id = $1", p.ProjectId));
    }

    [Fact]
    public async Task Kapanan_ajan_acik_devir_yoksa_is_el_degistirmez()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var r = await PostBridge(p.Bridge, new
        {
            events = new[]
            {
                Ev("h1", "work.handoff_confirmed", "2026-12-02T07:00:00Z", "efe", "efe", "wi_join"),
                Ev("s1", "agent.started", "2026-12-02T07:01:00Z", "efe"),
                Ev("s2", "agent.stopped", "2026-12-02T07:05:00Z", "efe", meta: new { outcome = "completed" }),
            },
        });
        Assert.Equal(HttpStatusCode.OK, r.StatusCode);
        var snap = await Snapshot(owner, p.ProjectId);
        Assert.Equal("efe", snap["state"]!["work_items"]!["wi_join"]!["holder"]!.ToString());
        Assert.Equal("completed", snap["state"]!["actors"]!["efe"]!["state"]!.ToString());
        // Yürüyüş yalnız anlamlı olaydan: son anlamlı olay hâlâ devir, durma değil.
        Assert.Equal("work.handoff_confirmed", snap["state"]!["last_meaningful"]!["type"]!.ToString());
    }

    [Fact]
    public async Task Inceleme_istegi_sorumlulugu_devretmez()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        await PostBridge(p.Bridge, new
        {
            events = new[]
            {
                Ev("h1", "work.handoff_confirmed", "2026-12-02T07:00:00Z", "ada", "efe", "wi_join"),
                Ev("r1", "review.requested", "2026-12-02T07:10:00Z", "efe", "deniz", "wi_join"),
            },
        });
        var wi = (await Snapshot(owner, p.ProjectId))["state"]!["work_items"]!["wi_join"]!;
        Assert.Equal("efe", wi["holder"]!.ToString());
        Assert.Equal("deniz", wi["reviewer"]!.ToString());
        Assert.Equal("review", wi["status"]!.ToString());
    }

    [Fact]
    public async Task CI_basarili_Apple_isliyorken_teste_hazir_cikmaz()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var (inst, repo) = await SourceIds(p);
        var run = new JsonObject
        {
            ["action"] = "completed", ["installation"] = new JsonObject { ["id"] = inst }, ["repository"] = new JsonObject { ["id"] = repo },
            ["workflow_run"] = new JsonObject { ["id"] = 7001, ["head_sha"] = "sha1", ["name"] = "ios", ["run_number"] = 4, ["conclusion"] = "success", ["updated_at"] = "2026-12-02T08:00:00Z" },
        }.ToJsonString();
        Assert.Equal(HttpStatusCode.OK, (await PostGitHub(run, "dlv-ci", "workflow_run")).StatusCode);
        var manifest = new { repo_id = repo, workflow_run_id = "7001", head_sha = "sha1", apple_app_id = "app", platform = "IOS", marketing_version = "1.0", build_number = "9" };
        object M(object extra) => System.Text.Json.JsonSerializer.SerializeToNode(manifest)!.AsObject()
            .Concat(System.Text.Json.JsonSerializer.SerializeToNode(extra)!.AsObject().Select(kv => KeyValuePair.Create(kv.Key, kv.Value?.DeepClone())))
            .Aggregate(new JsonObject(), (o, kv) => { o[kv.Key] = kv.Value?.DeepClone(); return o; });
        Assert.Equal(HttpStatusCode.OK, (await PostBridge(p.Ci, new { events = new[]
        {
            Ev("b1", "build.uploaded", "2026-12-02T08:01:00Z", meta: M(new { })),
            Ev("b2", "build.processing", "2026-12-02T08:02:00Z", meta: M(new { processing_state = "PROCESSING" })),
            Ev("g1", "beta.group_ready", "2026-12-02T08:03:00Z", meta: M(new { group_name = "İç Test", group_type = "internal" })),
        } })).StatusCode);
        var chain = (await Snapshot(owner, p.ProjectId))["state"]!["releases"]!["sha1"]!;
        Assert.Equal("success", chain["ci"]!.ToString());
        Assert.Equal("processing", chain["apple"]!.ToString());
        Assert.Equal("waiting", chain["group"]!.ToString());
        Assert.False(chain["ready_for_test"]!.GetValue<bool>());

        await PostBridge(p.Ci, new { events = new[]
        {
            Ev("b3", "build.processing", "2026-12-02T08:10:00Z", meta: M(new { processing_state = "VALID" })),
            Ev("g2", "beta.group_ready", "2026-12-02T08:11:00Z", meta: M(new { group_name = "İç Test", group_type = "internal" })),
        } });
        Assert.True((await Snapshot(owner, p.ProjectId))["state"]!["releases"]!["sha1"]!["ready_for_test"]!.GetValue<bool>());
    }

    [Fact]
    public async Task PR_ve_build_farkli_SHA_ise_zincirler_ayrik()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var manifest = new Dictionary<string, object> { ["repo_id"] = "r", ["workflow_run_id"] = "1", ["head_sha"] = "buildsha", ["apple_app_id"] = "a", ["platform"] = "IOS", ["marketing_version"] = "1", ["build_number"] = "2" };
        await PostBridge(p.Ci, Ev("b1", "build.uploaded", "2026-12-02T08:01:00Z", meta: manifest));
        var (inst, repo) = await SourceIds(p);
        var merged = JsonNode.Parse(PrOpened(repo, inst))!.AsObject();
        merged["action"] = "closed";
        merged["pull_request"]!["merged"] = true;
        merged["pull_request"]!["merge_commit_sha"] = "mergesha";
        merged["pull_request"]!["merged_at"] = "2026-12-02T08:00:00Z";
        await PostGitHub(merged.ToJsonString(), "dlv-merge");
        var rel = (await Snapshot(owner, p.ProjectId))["state"]!["releases"]!.AsObject();
        Assert.Equal("pr:231", rel["mergesha"]!["pr"]!.ToString());
        Assert.Null(rel["buildsha"]!["pr"]);
        var pr = (await Snapshot(owner, p.ProjectId))["state"]!["prs"]!["pr:231"]!;
        Assert.Equal("merged", pr["state"]!.ToString());
        Assert.Equal(DateTimeOffset.Parse("2026-12-02T08:00:00Z"), DateTimeOffset.Parse(pr["merged_at"]!.ToString()));
    }

    [Fact]
    public async Task Uye_olmayan_projeyi_goremez_izleyici_karar_veremez()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        Assert.Equal(HttpStatusCode.NotFound, (await h.Client(Guid.NewGuid()).GetAsync($"/v1/projects/{p.ProjectId}/snapshot")).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await h.Client().GetAsync($"/v1/projects/{p.ProjectId}/snapshot")).StatusCode);

        var decisionId = await RequestDecisionAsync(p);
        var viewer = Guid.NewGuid();
        await h.AddMemberAsync(p.WorkspaceId, viewer, "viewer");
        var res = await Respond(viewer, decisionId, "iphone", 1, "viewer-key-1");
        Assert.Equal(HttpStatusCode.Forbidden, res.StatusCode);
    }

    [Fact]
    public async Task Eszamanli_iki_karardan_biri_kaydolur_ayni_anahtar_audit_tekrarlamaz()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var decisionId = await RequestDecisionAsync(p);

        var both = await Task.WhenAll(Respond(owner, decisionId, "iphone", 1, "phone-key-1"), Respond(owner, decisionId, "wait_ipad", 1, "ipad-key-1"));
        Assert.Single(both, r => r.StatusCode == HttpStatusCode.OK);
        Assert.Single(both, r => r.StatusCode == HttpStatusCode.Conflict);

        var winnerKey = both[0].StatusCode == HttpStatusCode.OK ? "phone-key-1" : "ipad-key-1";
        var winnerOpt = winnerKey == "phone-key-1" ? "iphone" : "wait_ipad";
        var again = await Respond(owner, decisionId, winnerOpt, 1, winnerKey);
        Assert.Equal(HttpStatusCode.OK, again.StatusCode);
        Assert.Equal(1, await h.ScalarAsync("select count(*) from event_log where project_id = $1 and type = 'owner.decision_recorded'", p.ProjectId));

        // Kayıt ≠ uygulama: iş akışı tüketmeden "applied" görünmez.
        var snap = await Snapshot(owner, p.ProjectId);
        Assert.Equal("recorded", snap["decisions"]![0]!["status"]!.ToString());

        var pending = await BridgeGet(p.Bridge, "/v1/bridge/decisions");
        Assert.Equal(decisionId.ToString(), pending["decisions"]![0]!["decision_id"]!.ToString());
        var fwd = new HttpRequestMessage(HttpMethod.Post, $"/v1/bridge/decisions/{decisionId}/forwarded");
        fwd.Headers.Authorization = new("Bearer", p.Bridge);
        Assert.Equal(HttpStatusCode.OK, (await h.Client().SendAsync(fwd)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await PostBridge(p.Bridge, Ev("apply-1", "owner.decision_applied", "2026-12-02T09:00:00Z", meta: new { decision_id = decisionId }))).StatusCode);
        Assert.Equal("applied", (await Snapshot(owner, p.ProjectId))["decisions"]![0]!["status"]!.ToString());
    }

    [Fact]
    public async Task Kaydedilmemis_karar_uygulandi_sayilmaz()
    {
        var p = await h.NewProjectAsync(Guid.NewGuid());
        var decisionId = await RequestDecisionAsync(p);
        var res = await PostBridge(p.Bridge, Ev("apply-early", "owner.decision_applied", "2026-12-02T09:00:00Z", meta: new { decision_id = decisionId }));
        Assert.Equal(HttpStatusCode.UnprocessableEntity, res.StatusCode);
    }

    [Fact]
    public async Task Cursor_sayfalar_ve_baska_projenin_cursorunu_reddeder()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var other = await h.NewProjectAsync(owner);
        await PostBridge(p.Bridge, new { events = Enumerable.Range(1, 5).Select(i => Ev($"e{i}", "agent.started", $"2026-12-02T07:0{i}:00Z", "efe")).ToArray() });
        var c = h.Client(owner);
        var page1 = (await c.GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/events?limit=3"))!;
        Assert.Equal(3, page1["events"]!.AsArray().Count);
        Assert.True(page1["has_more"]!.GetValue<bool>());
        var page2 = (await c.GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/events?after={page1["next_cursor"]}"))!;
        Assert.Equal(new long[] { 4, 5 }, page2["events"]!.AsArray().Select(e => e!["seq"]!.GetValue<long>()));
        Assert.Equal(HttpStatusCode.BadRequest, (await c.GetAsync($"/v1/projects/{other.ProjectId}/events?after={page1["next_cursor"]}")).StatusCode);
    }

    [Fact]
    public async Task Snapshot_high_water_projectionin_islendigi_seq()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        await PostBridge(p.Bridge, Ev("e1", "agent.started", "2026-12-02T07:00:00Z", "efe"));
        var before = (await h.Client(owner).GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/snapshot"))!;
        Assert.Equal(0, before["high_water_seq"]!.GetValue<long>());
        Assert.Equal(1, (await Snapshot(owner, p.ProjectId))["high_water_seq"]!.GetValue<long>());
    }

    [Fact]
    public async Task Gec_gelen_olay_isaretlenir_nedeni_baglanir()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        await PostBridge(p.Bridge, Ev("new", "agent.started", "2026-12-02T09:00:00Z", "efe"));
        var late = Ev("old", "work.consult_answered", "2026-12-02T08:00:00Z", "efe", "ada");
        ((Dictionary<string, object?>)late)["causation_id"] = "consult-x";
        await PostBridge(p.Bridge, late);
        var ev = (await h.Client(owner).GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/events"))!["events"]!.AsArray();
        Assert.False(ev[0]!["late"]!.GetValue<bool>());
        Assert.True(ev[1]!["late"]!.GetValue<bool>());
        Assert.Equal("consult-x", ev[1]!["causation_id"]!.ToString());
    }

    [Fact]
    public async Task Transkript_ve_prompt_metadata_ya_yazilmaz()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        await PostBridge(p.Bridge, Ev("e1", "agent.stopped", "2026-12-02T07:00:00Z", "efe", meta: new { outcome = "completed", transcript = "gizli", prompt = "gizli", tool_input = "x" }));
        var meta = (await h.Client(owner).GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/events"))!["events"]![0]!["metadata"]!.AsObject();
        Assert.Equal("completed", meta["outcome"]!.ToString());
        Assert.False(meta.ContainsKey("transcript") || meta.ContainsKey("prompt") || meta.ContainsKey("tool_input"));
    }

    [Fact]
    public async Task Kopru_yetkisiz_turu_gonderemez_iptal_edilen_token_durur()
    {
        var p = await h.NewProjectAsync(Guid.NewGuid());
        Assert.Equal(HttpStatusCode.BadRequest, (await PostBridge(p.Bridge, Ev("x", "ci.completed", "2026-12-02T07:00:00Z"))).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await PostBridge("rly_yanlis", Ev("x", "agent.started", "2026-12-02T07:00:00Z", "efe"))).StatusCode);
        await h.ScalarAsync("update integrations set status = 'revoked' where id = $1 returning 1", p.BridgeIntegration);
        Assert.Equal(HttpStatusCode.Unauthorized, (await PostBridge(p.Bridge, Ev("y", "agent.started", "2026-12-02T07:00:00Z", "efe"))).StatusCode);
    }

    [Fact]
    public async Task Uyelik_iptal_edilince_yeni_veriye_erisim_yok()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var member = Guid.NewGuid();
        await h.AddMemberAsync(p.WorkspaceId, member, "member");
        Assert.Equal(HttpStatusCode.OK, (await h.Client(member).GetAsync($"/v1/projects/{p.ProjectId}/events")).StatusCode);
        await h.ScalarAsync("with d as (delete from memberships where user_id = $1 returning 1) select count(*) from d", member);
        Assert.Equal(HttpStatusCode.NotFound, (await h.Client(member).GetAsync($"/v1/projects/{p.ProjectId}/events")).StatusCode);
    }

    [Fact]
    public async Task Oynatma_ilerlemesi_geri_gitmez_gorulen_alinani_gecmez()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        await PostBridge(p.Bridge, new { events = Enumerable.Range(1, 3).Select(i => Ev($"e{i}", "agent.started", $"2026-12-02T07:0{i}:00Z", "efe")).ToArray() });
        var c = h.Client(owner);
        var url = $"/v1/me/projects/{p.ProjectId}/playback";
        Assert.Equal(HttpStatusCode.OK, (await c.PutAsJsonAsync(url, new { device_id = "iphone", last_synced_seq = 3, last_viewed_seq = 2 })).StatusCode);
        var back = await (await c.PutAsJsonAsync(url, new { device_id = "iphone", last_synced_seq = 1, last_viewed_seq = 1 })).Content.ReadFromJsonAsync<JsonObject>();
        Assert.Equal(3, back!["last_synced_seq"]!.GetValue<long>());
        Assert.Equal(2, back["last_viewed_seq"]!.GetValue<long>());
        Assert.Equal(HttpStatusCode.BadRequest, (await c.PutAsJsonAsync(url, new { device_id = "iphone", last_synced_seq = 1, last_viewed_seq = 2 })).StatusCode);
    }

    [Fact]
    public async Task Demo_fixture_gercek_ingest_yolundan_gecer()
    {
        var path = Path.Combine(Path.GetDirectoryName(Migrations.FindDir())!, "..", "fixtures", "birdie_pilot.json");
        var owner = Guid.NewGuid();
        var projectId = await Admin.SeedFixtureAsync(h.Db, await File.ReadAllTextAsync(path), owner, new DateOnly(2026, 12, 2));
        var snap = (await h.Client(owner).GetFromJsonAsync<JsonObject>($"/v1/projects/{projectId}/snapshot"))!;
        Assert.Equal(18, snap["high_water_seq"]!.GetValue<long>());
        Assert.Equal("reviewer_deniz", snap["state"]!["work_items"]!["wi_birdie_join"]!["holder"]!.ToString());
        Assert.True(snap["state"]!["releases"]!["9f8e7d6"]!["ready_for_test"]!.GetValue<bool>());
        Assert.Equal("open", snap["decisions"]![0]!["status"]!.ToString());
        Assert.Equal(5, snap["sprint"]!["planned"]!.GetValue<int>());
    }

    async Task<(string Inst, string Repo)> SourceIds(Admin.CreatedProject p)
    {
        await using var cmd = h.Db.CreateCommand("""
            select i.external_id, ps.source_ref from integrations i join project_sources ps on ps.integration_id = i.id where i.id = $1
            """);
        cmd.Parameters.AddWithValue(p.GithubIntegration);
        await using var r = await cmd.ExecuteReaderAsync();
        await r.ReadAsync();
        return (r.GetString(0), r.GetString(1));
    }

    async Task<Guid> RequestDecisionAsync(Admin.CreatedProject p)
    {
        var res = await PostBridge(p.Bridge, Ev("dec-" + Guid.NewGuid().ToString("N")[..6], "owner.decision_requested", "2026-12-02T08:05:00Z", "ada", "owner", "wi_ipad", new
        {
            question = "iPad'i bu sürüme alalım mı?", recommendation = "iPhone ile çık",
            options = new[] { new { id = "iphone", label = "iPhone ile ilerle" }, new { id = "wait_ipad", label = "iPad testini bekle" } },
        }));
        Assert.Equal(HttpStatusCode.OK, res.StatusCode);
        return Guid.Parse((await h.ScalarAsyncGuid("select id from decisions where project_id = $1", p.ProjectId)).ToString());
    }

    async Task<HttpResponseMessage> Respond(Guid user, Guid decision, string option, int version, string key)
    {
        var req = new HttpRequestMessage(HttpMethod.Post, $"/v1/decisions/{decision}/responses") { Content = JsonContent.Create(new { option_id = option, expected_version = version }) };
        req.Headers.Add("Idempotency-Key", key);
        return await h.Client(user).SendAsync(req);
    }

    async Task<JsonObject> BridgeGet(string token, string url)
    {
        var req = new HttpRequestMessage(HttpMethod.Get, url);
        req.Headers.Authorization = new("Bearer", token);
        return (await (await h.Client().SendAsync(req)).Content.ReadFromJsonAsync<JsonObject>())!;
    }
}

static class TestHostExt
{
    public static async Task<Guid> ScalarAsyncGuid(this TestHost h, string sql, params object[] ps)
    {
        await using var cmd = h.Db.CreateCommand(sql);
        foreach (var p in ps) cmd.Parameters.AddWithValue(p);
        return (Guid)(await cmd.ExecuteScalarAsync())!;
    }
}
