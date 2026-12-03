using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text.Json.Nodes;
using Npgsql;

namespace Relay.Api;

/// <summary>GitHub ile giriş (yasin 2026-12-04, akış A: "repoları bağlamanın çok daha kolay yolu olmalı").
/// Kurulumdaki GitHub App'in kullanıcı OAuth'u: kimliği GitHub doğrular, erişim anahtarı kopyalanmaz.
/// GitHub kullanıcı token'ı yalnız kimlik + kurulum listesi için bir kez kullanılır, saklanmaz.
/// Kim girebilir: daha önce eşlenmiş kimlik ya da Relay'e bağlı bir kurulumun hesabının kendisi
/// (kişisel hesapta kurulumu yapan). Eşleşme o kurulumun çalışma alanı sahibine yapılır.</summary>
public static class GitHubLogin
{
    const string StateCookie = "relay_gh_state";
    public static readonly TimeSpan SessionLife = TimeSpan.FromDays(30);

    public static void Map(WebApplication app)
    {
        app.MapGet("/auth/github", StartAsync);
        app.MapGet("/auth/github/callback", CallbackAsync);
        app.MapPost("/v1/auth/exchange", ExchangeAsync);
        app.MapGet("/v1/auth/providers", async (IConfiguration cfg, NpgsqlDataSource db) =>
            Results.Ok(new { github = await ClientAsync(cfg, db) is not null, github_app = await Setup.GetSettingAsync(db, "github_app_slug") }));
    }

    static async Task<(string Id, string Secret)?> ClientAsync(IConfiguration cfg, NpgsqlDataSource db)
    {
        var id = cfg["Relay:GitHub:ClientId"];
        var secret = cfg["Relay:GitHub:ClientSecret"];
        if (string.IsNullOrEmpty(id)) id = await Setup.GetSettingAsync(db, "github_client_id");
        if (string.IsNullOrEmpty(secret)) secret = await Setup.GetSettingAsync(db, "github_client_secret");
        return string.IsNullOrEmpty(id) || string.IsNullOrEmpty(secret) ? null : (id, secret);
    }

    static async Task<IResult> StartAsync(HttpContext ctx, IConfiguration cfg, NpgsqlDataSource db)
    {
        if (await ClientAsync(cfg, db) is not { } client) return Results.NotFound();
        var state = Convert.ToHexString(RandomNumberGenerator.GetBytes(24));
        ctx.Response.Cookies.Append(StateCookie, state, new CookieOptions
        {
            HttpOnly = true, Secure = ctx.Request.IsHttps, SameSite = SameSiteMode.Lax,
            MaxAge = TimeSpan.FromMinutes(10), Path = "/auth/github",
        });
        var back = $"{Setup.BaseUrl(ctx.Request, cfg)}/auth/github/callback";
        return Results.Redirect("https://github.com/login/oauth/authorize?client_id=" + Uri.EscapeDataString(client.Id)
            + "&redirect_uri=" + Uri.EscapeDataString(back) + "&state=" + state + "&allow_signup=false");
    }

    static async Task<IResult> CallbackAsync(HttpContext ctx, IConfiguration cfg, NpgsqlDataSource db, IHttpClientFactory http,
        string? code, string? state, CancellationToken ct)
    {
        ctx.Response.Headers.CacheControl = "no-store";
        var want = ctx.Request.Cookies[StateCookie];
        ctx.Response.Cookies.Delete(StateCookie, new CookieOptions { Path = "/auth/github" });
        if (await ClientAsync(cfg, db) is not { } client || string.IsNullOrEmpty(code) || code.Length > 100
            || want is null || state is null || !CryptographicOperations.FixedTimeEquals(System.Text.Encoding.UTF8.GetBytes(want), System.Text.Encoding.UTF8.GetBytes(state)))
            return Fail(ctx, cfg, "oturum");

        var gh = http.CreateClient("github");
        var tokenRes = await gh.PostAsJsonAsync("https://github.com/login/oauth/access_token",
            new { client_id = client.Id, client_secret = client.Secret, code }, ct);
        var userToken = tokenRes.IsSuccessStatusCode ? (await tokenRes.Content.ReadFromJsonAsync<JsonObject>(ct))?["access_token"]?.ToString() : null;
        if (string.IsNullOrEmpty(userToken)) return Fail(ctx, cfg, "github");

        async Task<JsonObject?> Get(string path)
        {
            var req = new HttpRequestMessage(HttpMethod.Get, path);
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", userToken);
            var res = await gh.SendAsync(req, ct);
            return res.IsSuccessStatusCode ? await res.Content.ReadFromJsonAsync<JsonObject>(ct) : null;
        }
        var me = await Get("user");
        var ghId = me?["id"]?.ToString();
        if (ghId is null) return Fail(ctx, cfg, "github");

        var uid = await ResolveUserAsync(db, ghId, me!["login"]?.ToString(), () => Get("user/installations?per_page=100"), ct);
        if (uid is null) return Fail(ctx, cfg, "yetki");
        // Oturum anahtarı adrese yazılmaz: 2 dakikalık tek kullanımlık kod, uygulama /v1/auth/exchange ile alır.
        var loginCode = Convert.ToHexString(RandomNumberGenerator.GetBytes(24));
        await using (var cmd = db.CreateCommand("insert into login_codes(code_hash, user_id, expires_at) values ($1, $2, now() + interval '2 minutes')"))
        {
            cmd.Parameters.AddWithValue(SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(loginCode)));
            cmd.Parameters.AddWithValue(uid.Value);
            await cmd.ExecuteNonQueryAsync(ct);
        }
        return Results.Redirect($"{Setup.BaseUrl(ctx.Request, cfg)}/?relay_login={loginCode}");
    }

    public sealed record Exchange(string Code);

    static async Task<IResult> ExchangeAsync(Exchange body, IConfiguration cfg, NpgsqlDataSource db, CancellationToken ct)
    {
        if (string.IsNullOrEmpty(body.Code) || body.Code.Length > 100) return Results.BadRequest();
        await using var cmd = db.CreateCommand("delete from login_codes where code_hash = $1 returning user_id, expires_at > now()");
        cmd.Parameters.AddWithValue(SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(body.Code)));
        await using var r = await cmd.ExecuteReaderAsync(ct);
        if (!await r.ReadAsync(ct) || !r.GetBoolean(1)) return Results.Unauthorized();
        return Results.Ok(new { token = Admin.DevToken(cfg, r.GetGuid(0), SessionLife) });
    }

    /// <summary>Eşlenmiş kimlik varsa o; yoksa kullanıcının kendi hesabına kurulu ve Relay'e bağlı bir
    /// GitHub kurulumu varsa o kurulumun çalışma alanı sahibine eşlenir.</summary>
    internal static async Task<Guid?> ResolveUserAsync(NpgsqlDataSource db, string ghId, string? login,
        Func<Task<JsonObject?>> installations, CancellationToken ct)
    {
        await using var conn = await db.OpenConnectionAsync(ct);
        await using (var cmd = new NpgsqlCommand("select user_id from user_identities where provider = 'github' and external_id = @x", conn))
        {
            cmd.Parameters.AddWithValue("x", ghId);
            if (await cmd.ExecuteScalarAsync(ct) is Guid known) return known;
        }
        // shortcut: yalnız kişisel hesaptaki kurulum (account.id = kullanıcı); org kurulumunda üyeler için davet akışı gerekir.
        var own = new List<string>();
        foreach (var i in (await installations())?["installations"] as JsonArray ?? new JsonArray())
            if (i?["account"]?["id"]?.ToString() == ghId && i["id"]?.ToString() is { } id) own.Add(id);
        if (own.Count == 0) return null;

        await using var find = new NpgsqlCommand("""
            select m.user_id from integrations i
            join memberships m on m.workspace_id = i.workspace_id and m.role = 'owner'
            where i.kind = 'github' and i.status = 'active' and i.external_id = any(@ids)
            order by m.created_at limit 1
            """, conn);
        find.Parameters.AddWithValue("ids", own.ToArray());
        if (await find.ExecuteScalarAsync(ct) is not Guid owner) return null;
        await using var ins = new NpgsqlCommand("""
            insert into user_identities(provider, external_id, user_id, login) values ('github', @x, @u, @l)
            on conflict (provider, external_id) do nothing
            """, conn);
        ins.Parameters.AddWithValue("x", ghId);
        ins.Parameters.AddWithValue("u", owner);
        ins.Parameters.AddWithValue("l", (object?)login ?? DBNull.Value);
        await ins.ExecuteNonQueryAsync(ct);
        return owner;
    }

    static IResult Fail(HttpContext ctx, IConfiguration cfg, string why) =>
        Results.Redirect($"{Setup.BaseUrl(ctx.Request, cfg)}/?relay_login_error={why}");
}
