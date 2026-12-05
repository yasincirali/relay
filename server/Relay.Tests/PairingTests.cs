using System.Net;
using System.Net.Http.Json;
using System.Text.Json.Nodes;

namespace Relay.Tests;

// Onayla eşleştirme (2026-12-04, akış A): anahtarsız istemci önce bekler, sahip onaylayınca yazar, kaldırınca durur.
public sealed partial class AcceptanceTests
{
    async Task<HttpResponseMessage> PostAsClient(string client, string repo, string id)
    {
        var req = new HttpRequestMessage(HttpMethod.Post, "/v1/ingest/bridge")
        {
            Content = JsonContent.Create(new { events = new[] { Ev(id, "session.started", "2026-12-03T20:00:00Z", "claude-abc") } }),
        };
        req.Headers.Add("X-Relay-Client", client);
        req.Headers.Add("X-Relay-Client-Label", "Claude (bulut)");
        req.Headers.Add("X-Relay-Repo", repo);
        return await h.Client().SendAsync(req);
    }

    [Fact]
    public async Task Anahtarsiz_istemci_onay_bekler_onaylaninca_yazar_kaldirilinca_durur()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var slug = (await h.Client(owner).GetFromJsonAsync<JsonObject>("/v1/me/projects"))!["projects"]!.AsArray()
            .Single(x => x!["id"]!.ToString() == p.ProjectId.ToString())!["slug"]!.ToString();
        var client = Convert.ToHexString(Guid.NewGuid().ToByteArray()).ToLowerInvariant().PadRight(64, 'a');
        long Events() => h.ScalarAsync("select count(*) from event_log where project_id = $1", p.ProjectId).Result;

        Assert.Equal(HttpStatusCode.Accepted, (await PostAsClient(client, slug, "pc1-" + slug)).StatusCode);
        Assert.Equal(0, Events());
        Assert.Equal(HttpStatusCode.Unauthorized, (await PostAsClient(client, "olmayan-repo-" + slug, "pc0-" + slug)).StatusCode);

        Assert.Equal(HttpStatusCode.NotFound, (await h.Client(Guid.NewGuid()).GetAsync($"/v1/projects/{p.ProjectId}/clients")).StatusCode);
        var list = (await h.Client(owner).GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/clients"))!["clients"]!.AsArray();
        var c = Assert.Single(list)!;
        Assert.Equal("pending", c["status"]!.ToString());
        Assert.Equal("Claude (bulut)", c["label"]!.ToString());
        Assert.Null(c["client_hash"]);

        Assert.Equal(HttpStatusCode.NoContent, (await h.Client(owner).PostAsync($"/v1/projects/{p.ProjectId}/clients/{c["id"]}/approve", null)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await PostAsClient(client, slug, "pc2-" + slug)).StatusCode);
        Assert.Equal(1, Events());
        // Ofis yalnız masalı aktörü çizer: başlayan thread boş bir masaya oturur.
        Assert.Equal(1, h.ScalarAsync("select count(*) from actors where project_id = $1 and actor_key = 'claude-abc' and role = 'agent' and desk is not null", p.ProjectId).Result);

        // Canlı iş + sahibin notu: not kuyruğa girer, köprünün bir sonraki adımında döner ve bir kez iletilir.
        Assert.Equal(HttpStatusCode.NotFound, (await h.Client(owner).PostAsJsonAsync($"/v1/projects/{p.ProjectId}/actors/claude-yok/notes", new { body = "x" })).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await h.Client(owner).PostAsJsonAsync($"/v1/projects/{p.ProjectId}/actors/claude-abc/notes", new { body = "önce testleri koş" })).StatusCode);
        async Task<JsonObject> Activity(object act)
        {
            var req = new HttpRequestMessage(HttpMethod.Post, "/v1/bridge/activity") { Content = JsonContent.Create(new { actor = "claude-abc", activity = act }) };
            req.Headers.Add("X-Relay-Client", client);
            req.Headers.Add("X-Relay-Repo", slug);
            var res = await h.Client().SendAsync(req);
            Assert.Equal(HttpStatusCode.OK, res.StatusCode);
            return (await res.Content.ReadFromJsonAsync<JsonObject>())!;
        }
        Assert.Equal("önce testleri koş", (await Activity(new { note = "Ofis masalarını düzeltiyorum" }))["notes"]![0]!["body"]!.ToString());
        Assert.Empty((await Activity(new { tool = "Edit", target = "app/lib/x.dart", prompt = "gizli" }))["notes"]!.AsArray());
        var snap = (await h.Client(owner).GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/snapshot"))!;
        var act = snap["actors"]!.AsArray().Single(a => a!["actor_key"]!.ToString() == "claude-abc")!["activity"]!;
        Assert.Equal("app/lib/x.dart", act["target"]!.ToString());
        Assert.Equal("Ofis masalarını düzeltiyorum", act["note"]!.ToString());
        Assert.Null(act["prompt"]);

        // Bekleme sinyali son aracı ve notu silmez; sonraki araç bildirimi beklemeyi kaldırır.
        async Task<JsonNode> Act() => (await h.Client(owner).GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/snapshot"))!
            ["actors"]!.AsArray().Single(a => a!["actor_key"]!.ToString() == "claude-abc")!["activity"]!;
        await Activity(new { waiting = "permission", waiting_tool = "Bash" });
        act = await Act();
        Assert.Equal("permission", act["waiting"]!.ToString());
        Assert.Equal("Bash", act["waiting_tool"]!.ToString());
        Assert.Equal("app/lib/x.dart", act["target"]!.ToString());
        await Activity(new { waiting = "none" });
        act = await Act();
        Assert.Equal("none", act["waiting"]!.ToString());
        Assert.Null(act["waiting_tool"]);
        await Activity(new { tool = "Bash" });
        Assert.Null((await Act())["waiting"]);

        Assert.Equal(HttpStatusCode.NoContent, (await h.Client(owner).PostAsync($"/v1/projects/{p.ProjectId}/clients/{c["id"]}/revoke", null)).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await PostAsClient(client, slug, "pc3-" + slug)).StatusCode);
        Assert.Equal(1, Events());
        Assert.Empty((await h.Client(owner).GetFromJsonAsync<JsonObject>($"/v1/projects/{p.ProjectId}/clients"))!["clients"]!.AsArray());
    }
}
