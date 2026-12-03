using System.Net;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.IdentityModel.Tokens;
using Npgsql;

namespace Relay.Api;

/// <summary>
/// Tek tıkla kurulum (yasin 2026-12-03: "bunları sen yap"). Render düğmesi sunucuyu ve veritabanını açar;
/// sonra iş sahibi /setup?key=... adresinden üç adımla biter:
///   1. GitHub App manifest akışı: izinler hazır, "Create" → GitHub webhook secret'ı ve anahtarı buraya döner.
///   2. App'i repolara kurar → kurulumun repo listesi okunur, her repo bir proje olur (aynı alan).
///   3. Tek seferlik sayfa: iş sahibinin erişim anahtarı ve projelerin köprü/CI token'ları.
/// Kapı: Relay__SetupKey (Render üretir, yalnız iş sahibi panelde görür) + akış boyunca tek kullanımlık state.
/// Kurulum bitince bütün uçlar 404; App özel anahtarı silinir. Token'lar loglanmaz, yalnız o sayfada bir kez.
/// </summary>
public static class Setup
{
    internal static readonly Dictionary<string, string> Names = new()
    {
        ["sandikapp"] = "Sandık", ["birdie-smash"] = "Birdie Smash", ["piggy-crew"] = "Harçlıklarım",
        ["warranty-vault"] = "Rafım", ["kepler-drift"] = "Kepler Drift", ["murphysoft"] = "Murphysoft", ["relay"] = "Relay",
    };

    /// Render/Heroku biçimi postgres://kullanıcı:parola@host:port/db → Npgsql anahtar=değer.
    public static string NormalizeConnectionString(string cs)
    {
        if (!cs.StartsWith("postgres://") && !cs.StartsWith("postgresql://")) return cs;
        var u = new Uri(cs);
        var userInfo = u.UserInfo.Split(':', 2);
        var b = new NpgsqlConnectionStringBuilder
        {
            Host = u.Host,
            Port = u.Port > 0 ? u.Port : 5432,
            Database = u.AbsolutePath.TrimStart('/'),
            Username = Uri.UnescapeDataString(userInfo[0]),
            Password = userInfo.Length > 1 ? Uri.UnescapeDataString(userInfo[1]) : null,
            SslMode = u.Host.Contains('.') ? SslMode.Prefer : SslMode.Disable,
        };
        return b.ConnectionString;
    }

    public static async Task<string?> GetSettingAsync(NpgsqlDataSource db, string key, CancellationToken ct = default)
    {
        await using var cmd = db.CreateCommand("select value from relay_settings where key = $1");
        cmd.Parameters.AddWithValue(key);
        return await cmd.ExecuteScalarAsync(ct) as string;
    }

    internal static async Task SetAsync(NpgsqlDataSource db, string key, string? value)
    {
        await using var cmd = db.CreateCommand(value is null
            ? "delete from relay_settings where key = $1"
            : "insert into relay_settings(key, value) values ($1, $2) on conflict (key) do update set value = excluded.value, updated_at = now()");
        cmd.Parameters.AddWithValue(key);
        if (value is not null) cmd.Parameters.AddWithValue(value);
        await cmd.ExecuteNonQueryAsync();
    }

    public static void Map(WebApplication app)
    {
        app.MapGet("/setup", StartAsync);
        app.MapGet("/setup/github/callback", CallbackAsync);
        app.MapGet("/setup/installed", InstalledAsync);
    }

    static bool KeyOk(IConfiguration cfg, string? given)
    {
        var key = cfg["Relay:SetupKey"];
        if (string.IsNullOrEmpty(key) || string.IsNullOrEmpty(given)) return false;
        return CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(key), Encoding.UTF8.GetBytes(given));
    }

    static async Task<bool> OpenAsync(IConfiguration cfg, NpgsqlDataSource db) =>
        !string.IsNullOrEmpty(cfg["Relay:SetupKey"]) && await GetSettingAsync(db, "setup_done") is null;

    static async Task<bool> StateOk(NpgsqlDataSource db, string? state)
    {
        var want = await GetSettingAsync(db, "setup_state");
        return want is not null && state is not null
            && CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(want), Encoding.UTF8.GetBytes(state));
    }

    // Son adım tek seferlik: state atomik silinir ki çift tıklama projeleri iki kez açmasın.
    static async Task<bool> ClaimStateAsync(NpgsqlDataSource db, string? state)
    {
        if (!await StateOk(db, state)) return false;
        await using var cmd = db.CreateCommand("delete from relay_settings where key = 'setup_state' and value = $1");
        cmd.Parameters.AddWithValue(state!);
        return await cmd.ExecuteNonQueryAsync() == 1;
    }

    internal static string BaseUrl(HttpRequest req, IConfiguration cfg) =>
        (cfg["Relay:PublicUrl"] ?? Environment.GetEnvironmentVariable("RENDER_EXTERNAL_URL") ?? $"{req.Scheme}://{req.Host}").TrimEnd('/');

    static IResult Page(string title, string body) => Results.Content($$"""
        <!doctype html><html lang="tr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="referrer" content="no-referrer"><title>{{title}}</title>
        <style>body{font:16px/1.5 system-ui,sans-serif;background:#15172C;color:#EDEBFA;max-width:640px;margin:0 auto;padding:24px 16px}
        a,button{color:#15172C;background:#FFE0A4;border:0;border-radius:10px;padding:12px 18px;font:inherit;font-weight:600;display:inline-block;min-height:44px;cursor:pointer;text-decoration:none}
        code{background:#1E2140;padding:2px 6px;border-radius:6px;word-break:break-all}table{border-collapse:collapse;width:100%}td{border-top:1px solid #2C3058;padding:8px 4px;vertical-align:top}
        .muted{color:#A9A6C9}</style></head><body><h1>{{title}}</h1>{{body}}</body></html>
        """, "text/html; charset=utf-8");

    static void NoStore(HttpContext ctx) => ctx.Response.Headers.CacheControl = "no-store";

    // 1. Manifest formu GitHub'a gider; izinler yalnız okuma (§09 salt okunur ilk bağlantı).
    static async Task<IResult> StartAsync(HttpContext ctx, IConfiguration cfg, NpgsqlDataSource db, string? key)
    {
        if (!await OpenAsync(cfg, db) || !KeyOk(cfg, key)) return Results.NotFound();
        NoStore(ctx);
        var state = Convert.ToHexString(RandomNumberGenerator.GetBytes(24));
        await SetAsync(db, "setup_state", state);
        var b = BaseUrl(ctx.Request, cfg);
        var manifest = JsonSerializer.Serialize(new
        {
            name = $"Relay {Convert.ToHexString(RandomNumberGenerator.GetBytes(3))}",
            url = b,
            hook_attributes = new { url = $"{b}/v1/webhooks/github", active = true },
            redirect_url = $"{b}/setup/github/callback",
            // GitHub ile giriş (2026-12-04) aynı uygulamanın OAuth'u; dönüş adresi baştan kayıtlı olsun.
            callback_urls = new[] { $"{b}/auth/github/callback" },
            setup_url = $"{b}/setup/installed",
            setup_on_update = false,
            @public = false,
            default_permissions = new { metadata = "read", pull_requests = "read", actions = "read" },
            default_events = new[] { "pull_request", "pull_request_review", "workflow_run" },
        });
        return Page("Relay kurulumu", $"""
            <p>1/2 · GitHub'da Relay için salt okunur bir uygulama oluşturulacak: PR, inceleme ve iş akışı olaylarını okur, hiçbir şey yazmaz.</p>
            <form action="https://github.com/settings/apps/new?state={state}" method="post">
              <input type="hidden" name="manifest" value="{WebUtility.HtmlEncode(manifest)}">
              <button type="submit">GitHub uygulamasını oluştur</button>
            </form>
            <p class="muted">GitHub'da "Create GitHub App" de; sonra hangi repolara kurulacağını seçeceksin.</p>
            """);
    }

    // 2. GitHub geçici kodu verir; uygulamanın kimliği, webhook secret'ı ve anahtarı bir kez alınır.
    static async Task<IResult> CallbackAsync(HttpContext ctx, IConfiguration cfg, NpgsqlDataSource db, IHttpClientFactory http, string? code, string? state)
    {
        if (!await OpenAsync(cfg, db) || !await StateOk(db, state) || string.IsNullOrEmpty(code) || code.Length > 100) return Results.NotFound();
        NoStore(ctx);
        var res = await http.CreateClient("github").PostAsync($"app-manifests/{Uri.EscapeDataString(code)}/conversions", null);
        if (!res.IsSuccessStatusCode) return Page("Relay kurulumu", "<p>GitHub uygulaması doğrulanamadı. Kurulum sayfasını baştan aç.</p>");
        var app = (await res.Content.ReadFromJsonAsync<JsonObject>())!;
        await SetAsync(db, "github_app_id", app["id"]!.ToString());
        await SetAsync(db, "github_app_slug", app["slug"]!.ToString());
        // GitHub ile giriş için; ortamda Relay:GitHub:ClientId/ClientSecret varsa onlar kazanır.
        await SetAsync(db, "github_client_id", app["client_id"]?.ToString());
        await SetAsync(db, "github_client_secret", app["client_secret"]?.ToString());
        await SetAsync(db, "github_webhook_secret", app["webhook_secret"]!.ToString());
        await SetAsync(db, "github_app_pem", app["pem"]!.ToString());
        return Results.Redirect($"https://github.com/apps/{Uri.EscapeDataString(app["slug"]!.ToString())}/installations/new?state={state}");
    }

    // 3. Kurulumun repoları okunur, her biri proje olur; anahtarlar tek seferlik sayfada.
    static async Task<IResult> InstalledAsync(HttpContext ctx, IConfiguration cfg, NpgsqlDataSource db, IHttpClientFactory http,
        string? installation_id, string? state)
    {
        if (!await OpenAsync(cfg, db) || !long.TryParse(installation_id, out var inst) || !await ClaimStateAsync(db, state)) return Results.NotFound();
        NoStore(ctx);
        var appId = await GetSettingAsync(db, "github_app_id");
        var pem = await GetSettingAsync(db, "github_app_pem");
        if (appId is null || pem is null) return Results.NotFound();

        var gh = http.CreateClient("github");
        var tokenReq = new HttpRequestMessage(HttpMethod.Post, $"app/installations/{inst}/access_tokens");
        tokenReq.Headers.Authorization = new("Bearer", AppJwt(appId, pem));
        var tokenRes = await gh.SendAsync(tokenReq);
        if (!tokenRes.IsSuccessStatusCode) return Page("Relay kurulumu", "<p>Kurulum doğrulanamadı. Kurulum sayfasını baştan aç.</p>");
        var instToken = (await tokenRes.Content.ReadFromJsonAsync<JsonObject>())!["token"]!.ToString();

        var repos = new List<(string Id, string Name)>();
        for (var page = 1; page <= 10; page++)
        {
            var r = new HttpRequestMessage(HttpMethod.Get, $"installation/repositories?per_page=100&page={page}");
            r.Headers.Authorization = new("Bearer", instToken);
            var list = (await (await gh.SendAsync(r)).Content.ReadFromJsonAsync<JsonObject>())!["repositories"]!.AsArray();
            foreach (var x in list) repos.Add((x!["id"]!.ToString(), x["name"]!.ToString()));
            if (list.Count < 100) break;
        }
        if (repos.Count == 0) return Page("Relay kurulumu", "<p>Uygulama hiçbir repoya kurulmamış. GitHub'da repo seçip tekrar kur.</p>");

        var owner = Guid.NewGuid();
        Guid? ws = null;
        var rows = new StringBuilder();
        foreach (var (id, name) in repos.OrderBy(r => r.Name))
        {
            var title = Names.GetValueOrDefault(name, name);
            var p = await Admin.CreateProjectAsync(db, owner, "Murphysoft", title, Admin.Slug(name), null, inst.ToString(), id, null, ws);
            ws ??= p.WorkspaceId;
            rows.Append($"<tr><td><b>{WebUtility.HtmlEncode(title)}</b><br><span class=muted>{WebUtility.HtmlEncode(name)}</span></td>" +
                        $"<td>Köprü: <code>{p.Bridge}</code><br>CI: <code>{p.Ci}</code></td></tr>");
        }
        await SetAsync(db, "owner_id", owner.ToString());
        await SetAsync(db, "setup_done", DateTimeOffset.UtcNow.ToString("O"));
        await SetAsync(db, "github_app_pem", null);

        var access = Admin.DevToken(cfg, owner, TimeSpan.FromDays(365));
        var b = BaseUrl(ctx.Request, cfg);
        return Page("Relay hazır", $"""
            <p><b>Bu sayfa bir kez gösterilir.</b> Kapatmadan önce aşağıdakileri kaydet; Relay bunları bir daha gösteremez (yalnız özetleri saklanır).</p>
            <h2>Uygulamaya giriş</h2>
            <p>Sunucu adresi: <code>{b}</code><br>Erişim anahtarı (1 yıl): <code>{access}</code></p>
            <p><a href="{b}/">Relay'i aç</a></p>
            <h2>Projeler ({repos.Count})</h2>
            <p class="muted">PR, inceleme ve iş akışı olayları şimdiden akıyor. Ajan durumu için köprü token'ı Claude ortamına, TestFlight zinciri için CI token'ı o reponun Actions secret'ına girer.</p>
            <table>{rows}</table>
            """);
    }

    /// GitHub App JWT'si (RS256, 9 dk): yalnız kurulumun repo listesini okumak için bir kez.
    static string AppJwt(string appId, string pem)
    {
        using var rsa = RSA.Create();
        rsa.ImportFromPem(pem);
        var now = DateTimeOffset.UtcNow;
        var handler = new System.IdentityModel.Tokens.Jwt.JwtSecurityTokenHandler();
        var token = handler.CreateJwtSecurityToken(issuer: appId, notBefore: now.AddSeconds(-60).UtcDateTime,
            expires: now.AddMinutes(9).UtcDateTime, issuedAt: now.AddSeconds(-60).UtcDateTime,
            signingCredentials: new SigningCredentials(new RsaSecurityKey(rsa.ExportParameters(true)), SecurityAlgorithms.RsaSha256));
        return handler.WriteToken(token);
    }
}
