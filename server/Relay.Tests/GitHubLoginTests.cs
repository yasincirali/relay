using System.Net;
using System.Net.Http.Json;
using System.Text;
using System.Text.Json.Nodes;
using Microsoft.AspNetCore.Mvc.Testing;
using Relay.Api;

namespace Relay.Tests;

// GitHub ile giriş + uygulamadan proje göster/gizle + GitHub'da eklenen repo (2026-12-04, akış A).
public sealed partial class AcceptanceTests
{
    static HttpResponseMessage Json(object o) => new(HttpStatusCode.OK) { Content = JsonContent.Create(o) };

    async Task<string> GitHubLoginAsync(string ghId, string ownInstallation)
    {
        await h.ScalarAsync("insert into relay_settings(key, value) values ('github_client_id','cid'),('github_client_secret','csec') on conflict (key) do nothing returning 1");
        h.GitHubFake.Respond = req => req.RequestUri!.AbsolutePath switch
        {
            "/login/oauth/access_token" => Json(new { access_token = "gho_test" }),
            "/user" => Json(new { id = long.Parse(ghId), login = "yasin" }),
            "/user/installations" => Json(new { installations = new[] { new { id = ownInstallation, account = new { id = long.Parse(ghId) } } } }),
            _ => new HttpResponseMessage(HttpStatusCode.NotFound),
        };
        var c = h.Factory.CreateClient(new WebApplicationFactoryClientOptions { AllowAutoRedirect = false, HandleCookies = true });
        var start = await c.GetAsync("/auth/github");
        Assert.Equal(HttpStatusCode.Redirect, start.StatusCode);
        var loc = start.Headers.Location!.ToString();
        Assert.StartsWith("https://github.com/login/oauth/authorize?client_id=cid", loc);
        var state = loc[(loc.IndexOf("state=") + 6)..].Split('&')[0];
        Assert.Equal(HttpStatusCode.Redirect, (await c.GetAsync("/auth/github/callback?code=x&state=bad")).StatusCode);
        var again = await c.GetAsync("/auth/github");
        var loc2 = again.Headers.Location!.ToString();
        state = loc2[(loc2.IndexOf("state=") + 6)..].Split('&')[0];
        var cb = await c.GetAsync($"/auth/github/callback?code=x&state={state}");
        return cb.Headers.Location!.ToString();
    }

    [Fact]
    public async Task GitHub_ile_giris_kurulum_sahibini_tanir_yabanciyi_reddeder()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var (inst, _) = await SourceIds(p);
        var ghId = Random.Shared.NextInt64(1_000_000, 9_000_000).ToString();

        var back = await GitHubLoginAsync(ghId, inst);
        Assert.Contains("/?relay_login=", back);
        var code = back[(back.IndexOf("relay_login=") + 12)..];
        var ex = await h.Client().PostAsJsonAsync("/v1/auth/exchange", new { code });
        var token = (await ex.Content.ReadFromJsonAsync<JsonObject>())!["token"]!.ToString();
        // Kod tek kullanımlık.
        Assert.Equal(HttpStatusCode.Unauthorized, (await h.Client().PostAsJsonAsync("/v1/auth/exchange", new { code })).StatusCode);
        var c = h.Client();
        c.DefaultRequestHeaders.Authorization = new("Bearer", token);
        var list = (await c.GetFromJsonAsync<JsonObject>("/v1/me/projects"))!["projects"]!.AsArray();
        Assert.Contains(list, x => x!["id"]!.ToString() == p.ProjectId.ToString());
        Assert.DoesNotContain(h.GitHubFake.Requests, r => Encoding.UTF8.GetString(r.Body).Contains("gho_test"));

        // Kendi hesabında Relay'e bağlı kurulumu olmayan GitHub kullanıcısı giremez.
        var stranger = await GitHubLoginAsync((long.Parse(ghId) + 1).ToString(), "999999999");
        Assert.Contains("?relay_login_error=yetki", stranger);
    }

    [Fact]
    public async Task Sahip_projeyi_panodan_gizler_uye_olmayan_goremez()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        Assert.Equal(HttpStatusCode.NotFound, (await h.Client(Guid.NewGuid()).PutAsJsonAsync($"/v1/projects/{p.ProjectId}/visibility", new { hidden = true })).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await h.Client(owner).PutAsJsonAsync($"/v1/projects/{p.ProjectId}/visibility", new { hidden = true })).StatusCode);
        var list = (await h.Client(owner).GetFromJsonAsync<JsonObject>("/v1/me/projects"))!["projects"]!.AsArray();
        Assert.True(list.Single(x => x!["id"]!.ToString() == p.ProjectId.ToString())!["hidden"]!.GetValue<bool>());
    }

    [Fact]
    public async Task GitHubda_eklenen_repo_proje_olur_cikarilip_eklenen_eskisine_doner()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var (inst, _) = await SourceIds(p);
        var newRepo = "nr-" + Guid.NewGuid().ToString("N")[..6];
        string Ev(string key) => new JsonObject
        {
            ["action"] = key == "repositories_added" ? "added" : "removed", ["installation"] = new JsonObject { ["id"] = inst },
            [key] = new JsonArray(new JsonObject { ["id"] = newRepo, ["name"] = "kepler-drift" }),
        }.ToJsonString();
        Assert.Equal(HttpStatusCode.OK, (await PostGitHub(Ev("repositories_added"), "add-" + newRepo, "installation_repositories")).StatusCode);
        long Count() => h.ScalarAsync("select count(*) from project_sources where source_ref = $1", newRepo).Result;
        Assert.Equal(1, Count());
        Assert.Equal(HttpStatusCode.OK, (await PostGitHub(Ev("repositories_removed"), "rm-" + newRepo, "installation_repositories")).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await PostGitHub(Ev("repositories_added"), "add2-" + newRepo, "installation_repositories")).StatusCode);
        Assert.Equal(1, Count());
        var list = (await h.Client(owner).GetFromJsonAsync<JsonObject>("/v1/me/projects"))!["projects"]!.AsArray();
        Assert.Contains(list, x => x!["name"]!.ToString() == "Kepler Drift");
    }

    [Fact]
    public async Task Sahip_repoyu_kaldirir_listeden_cikar_github_yeniden_eklerse_geri_gelir()
    {
        var owner = Guid.NewGuid();
        var p = await h.NewProjectAsync(owner);
        var (inst, repo) = await SourceIds(p);
        Assert.Equal(HttpStatusCode.NotFound, (await h.Client(Guid.NewGuid()).DeleteAsync($"/v1/projects/{p.ProjectId}")).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await h.Client(owner).DeleteAsync($"/v1/projects/{p.ProjectId}")).StatusCode);
        async Task<bool> Listed() => (await h.Client(owner).GetFromJsonAsync<JsonObject>("/v1/me/projects"))!["projects"]!.AsArray()
            .Any(x => x!["id"]!.ToString() == p.ProjectId.ToString());
        Assert.False(await Listed());
        Assert.Equal(0, await h.ScalarAsync("select count(*) from project_sources where project_id = $1 and status = 'active'", p.ProjectId));
        var ev = new JsonObject
        {
            ["action"] = "added", ["installation"] = new JsonObject { ["id"] = inst },
            ["repositories_added"] = new JsonArray(new JsonObject { ["id"] = repo, ["name"] = "geri" }),
        }.ToJsonString();
        Assert.Equal(HttpStatusCode.OK, (await PostGitHub(ev, "readd-" + repo, "installation_repositories")).StatusCode);
        Assert.True(await Listed());
    }
}
