using System.Net;
using System.Net.Http.Json;
using System.Text.Json.Nodes;
using Relay.Api;

namespace Relay.Tests;

// Çalışma alanına tek köprü token'ı (2026-12-04): proje oturumun reposundan bulunur, yenilenince eskisi durur.
public sealed partial class AcceptanceTests
{
    async Task<HttpResponseMessage> PostWorkspaceBridge(string token, string? repo, string id)
    {
        var req = new HttpRequestMessage(HttpMethod.Post, "/v1/ingest/bridge")
        {
            Content = JsonContent.Create(new { events = new[] { Ev(id, "session.started", "2026-12-03T20:00:00Z", "claude") } }),
        };
        req.Headers.Authorization = new("Bearer", token);
        if (repo is not null) req.Headers.Add("X-Relay-Repo", repo);
        return await h.Client().SendAsync(req);
    }

    [Fact]
    public async Task Calisma_alani_koprusu_repoya_gore_projeye_yazar_yenilenince_eskisi_durur()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var slug = (await h.Client(owner).GetFromJsonAsync<JsonObject>("/v1/me/projects"))!["projects"]!.AsArray()
            .Single(x => x!["id"]!.ToString() == p.ProjectId.ToString())!["slug"]!.ToString();

        Assert.Equal(HttpStatusCode.NotFound, (await h.Client(Guid.NewGuid()).PostAsync($"/v1/projects/{p.ProjectId}/workspace-bridge-token", null)).StatusCode);
        var res = await h.Client(owner).PostAsync($"/v1/projects/{p.ProjectId}/workspace-bridge-token", null);
        var token = (await res.Content.ReadFromJsonAsync<JsonObject>())!["token"]!.ToString();

        Assert.Equal(HttpStatusCode.OK, (await PostWorkspaceBridge(token, slug, "ws1-" + slug)).StatusCode);
        Assert.Equal(1, await h.ScalarAsync("select count(*) from event_log where project_id = $1", p.ProjectId));
        Assert.Equal(HttpStatusCode.Unauthorized, (await PostWorkspaceBridge(token, null, "ws2-" + slug)).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await PostWorkspaceBridge(token, "baska-alanin-reposu", "ws3-" + slug)).StatusCode);

        var res2 = await h.Client(owner).PostAsync($"/v1/projects/{p.ProjectId}/workspace-bridge-token", null);
        var token2 = (await res2.Content.ReadFromJsonAsync<JsonObject>())!["token"]!.ToString();
        Assert.Equal(HttpStatusCode.Unauthorized, (await PostWorkspaceBridge(token, slug, "ws4-" + slug)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await PostWorkspaceBridge(token2, slug, "ws5-" + slug)).StatusCode);
    }
}
