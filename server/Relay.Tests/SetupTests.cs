using System.Net;
using Microsoft.AspNetCore.Mvc.Testing;
using Relay.Api;

namespace Relay.Tests;

// Tek tık kurulum (2026-12-03): bir GitHub App kurulumu tüm repoları kapsar, sihirbaz anahtarsız ve kurulumdan sonra görünmez.
public sealed partial class AcceptanceTests
{
    [Fact]
    public async Task Ayni_kurulumdaki_ikinci_repo_kendi_projesine_duser()
    {
        var owner = Guid.NewGuid();
        var tag = Guid.NewGuid().ToString("N")[..8];
        var inst = "inst-" + tag;
        var first = await Admin.CreateProjectAsync(h.Db, owner, "WS " + tag, "Sandık", "sandik-" + tag, null, inst, "r1-" + tag, null);
        var second = await Admin.CreateProjectAsync(h.Db, owner, "-", "Birdie", "birdie-" + tag, null, inst, "r2-" + tag, null, first.WorkspaceId);
        Assert.Equal(HttpStatusCode.OK, (await PostGitHub(PrOpened("r2-" + tag, inst), "dlv-" + tag)).StatusCode);
        Assert.Equal(0, await h.ScalarAsync("select count(*) from event_log where project_id = $1", first.ProjectId));
        Assert.Equal(1, await h.ScalarAsync("select count(*) from event_log where project_id = $1", second.ProjectId));
    }

    [Fact]
    public async Task Kurulum_sihirbazi_anahtarsiz_ve_kurulumdan_sonra_gorunmez()
    {
        Assert.Equal(HttpStatusCode.NotFound, (await h.Client().GetAsync("/setup?key=x")).StatusCode);
        using var withKey = h.Factory.WithWebHostBuilder(b => b.UseSetting("Relay:SetupKey", "dogru-anahtar"));
        var c = withKey.CreateClient();
        Assert.Equal(HttpStatusCode.NotFound, (await c.GetAsync("/setup?key=yanlis")).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await c.GetAsync("/setup/installed?installation_id=1&state=x")).StatusCode);
        var ok = await c.GetAsync("/setup?key=dogru-anahtar");
        Assert.Equal(HttpStatusCode.OK, ok.StatusCode);
        var html = await ok.Content.ReadAsStringAsync();
        Assert.Contains("github.com/settings/apps/new", html);
        Assert.DoesNotContain("write", html);
        Assert.Equal("no-store", ok.Headers.CacheControl?.ToString());
        await h.ScalarAsync("insert into relay_settings(key, value) values ('setup_done', 'test') on conflict (key) do update set value = excluded.value returning 1");
        try { Assert.Equal(HttpStatusCode.NotFound, (await c.GetAsync("/setup?key=dogru-anahtar")).StatusCode); }
        finally { await h.ScalarAsync("with d as (delete from relay_settings where key in ('setup_done','setup_state') returning 1) select count(*) from d"); }
    }

    [Theory]
    [InlineData("postgres://u:p%40ss@dpg-abc-a/relay", "Host=dpg-abc-a", "Password=p@ss", "SSL Mode=Disable")]
    [InlineData("postgresql://u:p@db.example.com:6543/relay", "Port=6543", "Database=relay", "SSL Mode=Prefer")]
    [InlineData("Host=localhost;Database=x", "Host=localhost", "Database=x", "")]
    public void Baglanti_dizesi_URI_bicimi_cevrilir(string input, string a, string b, string c)
    {
        var cs = Setup.NormalizeConnectionString(input);
        Assert.Contains(a, cs);
        Assert.Contains(b, cs);
        Assert.Contains(c, cs);
    }
}
