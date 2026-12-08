using System.Text;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.IdentityModel.Tokens;
using Npgsql;
using Relay.Api;
using Relay.Api.Api;
using Relay.Api.Infra;
using Relay.Api.Ingest;
using Relay.Api.Projection;
using Relay.Api.Notify;
using Relay.Api.Apple;

var builder = WebApplication.CreateBuilder(args);
// Barındırma (Render vb.) dinlenecek portu PORT ile verir; varsa ASPNETCORE_URLS'in 8080'ini ezer (2026-12-03, Render 10000 yokladı).
if (Environment.GetEnvironmentVariable("PORT") is { Length: > 0 } port) builder.WebHost.UseUrls($"http://+:{port}");
var cfg = builder.Configuration;

var connString = Setup.NormalizeConnectionString(
    cfg.GetConnectionString("Relay") ?? throw new InvalidOperationException("ConnectionStrings:Relay gerekli"));
var dataSource = new NpgsqlDataSourceBuilder(connString).Build();
builder.Services.AddSingleton(dataSource);

// CLI komutları sunucuyu başlatmaz.
if (args.Length > 0 && !args[0].StartsWith('-'))
    return await Admin.RunAsync(args, cfg, dataSource);

// Relay oturumu Supabase Auth JWT'si (HS256 proje secret'ı ya da JWKS için Authority). Sağlayıcı
// (GitHub/Apple) bağlantıları bundan ayrıdır; onların anahtarı istemciye hiç gelmez (§05 Kimlik).
builder.Services.AddAuthentication(JwtBearerDefaults.AuthenticationScheme).AddJwtBearer(o =>
{
    o.MapInboundClaims = false;
    var authority = cfg["Relay:Auth:Authority"];
    if (!string.IsNullOrEmpty(authority)) o.Authority = authority;
    o.TokenValidationParameters = new TokenValidationParameters
    {
        ValidateIssuer = !string.IsNullOrEmpty(cfg["Relay:Auth:Issuer"]),
        ValidIssuer = cfg["Relay:Auth:Issuer"],
        ValidateAudience = !string.IsNullOrEmpty(cfg["Relay:Auth:Audience"]),
        ValidAudience = cfg["Relay:Auth:Audience"],
        IssuerSigningKey = string.IsNullOrEmpty(cfg["Relay:Auth:JwtSecret"]) ? null
            : new SymmetricSecurityKey(Encoding.UTF8.GetBytes(cfg["Relay:Auth:JwtSecret"]!)),
        ClockSkew = TimeSpan.FromSeconds(30),
    };
});
builder.Services.AddAuthorization();

// Alıcı uçlarında IP başına sınır (§09 payload/hız sınırı). GitHub tek IP'den yoğun gelebilir; sınır cömert.
builder.Services.AddRateLimiter(o =>
{
    o.RejectionStatusCode = 429;
    o.AddPolicy("ingest", ctx => RateLimitPartition.GetFixedWindowLimiter(
        ctx.Connection.RemoteIpAddress?.ToString() ?? "?", _ => new FixedWindowRateLimiterOptions { PermitLimit = 600, Window = TimeSpan.FromMinutes(1) }));
});

builder.Services.AddSingleton<ProjectSignals>();
builder.Services.AddHostedService(sp => sp.GetRequiredService<ProjectSignals>());
builder.Services.AddSingleton<Projector>();
if (cfg.GetValue("Relay:RunWorker", true))
    builder.Services.AddHostedService(sp => sp.GetRequiredService<Projector>());
builder.Services.AddHttpClient("push", c => c.Timeout = TimeSpan.FromSeconds(10));
builder.Services.AddHttpClient("apple", c => c.Timeout = TimeSpan.FromSeconds(20));
builder.Services.AddSingleton<Notifier>();
builder.Services.AddSingleton<AppleVerifier>();
if (cfg.GetValue("Relay:RunWorker", true))
{
    builder.Services.AddHostedService(sp => sp.GetRequiredService<Notifier>());
    builder.Services.AddHostedService(sp => sp.GetRequiredService<AppleVerifier>());
}
// Web istemcisi en iyi aynı adresten servis edilir (wwwroot, CORS gerekmez). Ayrı alan adında barınıyorsa
// yalnız listelenen kökenlere izin verilir; joker yok, çerez yok (yetki Bearer başlığında).
var corsOrigins = (cfg["Relay:Cors:Origins"] ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
builder.Services.AddCors(o => o.AddDefaultPolicy(p => p.WithOrigins(corsOrigins)
    .WithHeaders("Authorization", "Content-Type", "Idempotency-Key", "Accept").WithMethods("GET", "POST", "PUT", "DELETE")));
builder.Services.ConfigureHttpJsonOptions(o =>
{
    o.SerializerOptions.PropertyNamingPolicy = System.Text.Json.JsonNamingPolicy.SnakeCaseLower;
});

// Render vb. barındırmada TLS proxy'de biter: şema ve istemci IP'si başlıktan (yalnız açıkça istenince).
if (cfg.GetValue("Relay:BehindProxy", false))
    builder.Services.Configure<Microsoft.AspNetCore.Builder.ForwardedHeadersOptions>(o =>
    {
        o.ForwardedHeaders = Microsoft.AspNetCore.HttpOverrides.ForwardedHeaders.XForwardedFor | Microsoft.AspNetCore.HttpOverrides.ForwardedHeaders.XForwardedProto;
        o.KnownNetworks.Clear();
        o.KnownProxies.Clear();
    });
builder.Services.AddHttpClient("github", c =>
{
    c.BaseAddress = new Uri("https://api.github.com/");
    c.DefaultRequestHeaders.UserAgent.ParseAdd("relay-setup");
    c.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
    c.Timeout = TimeSpan.FromSeconds(15);
});

var app = builder.Build();
if (cfg.GetValue("Relay:BehindProxy", false)) app.UseForwardedHeaders();

if (cfg.GetValue("Relay:MigrateOnStart", false))
    await Migrations.RunAsync(dataSource, Migrations.FindDir());

app.Use(async (ctx, next) =>
{
    ctx.Response.Headers.XContentTypeOptions = "nosniff";
    ctx.Response.Headers["Referrer-Policy"] = "no-referrer";
    await next();
});
app.UseDefaultFiles();
app.UseStaticFiles();
// Yönlendirme statik dosyalardan sonra: yoksa index.html yedeği gerçek dosyaları (main.dart.js) yutar.
app.UseRouting();
app.UseCors();
app.UseRateLimiter();
app.UseAuthentication();
app.UseAuthorization();

// Hangi commit canlıda (tur 20, 2026-12-08): Render otomatik dağıtmadığı için elle deploy sonrası doğrulanabilsin.
// Render RENDER_GIT_COMMIT'i kendisi verir; yoksa null. Sır değil (repo açık).
var deployedCommit = Environment.GetEnvironmentVariable("RENDER_GIT_COMMIT") is { Length: >= 7 } gc ? gc[..7] : null;
app.MapGet("/healthz", () => Results.Ok(new { ok = true, commit = deployedCommit }));
app.MapPost("/v1/webhooks/github", GitHubWebhook.HandleAsync).RequireRateLimiting("ingest");
app.MapPost("/v1/ingest/bridge", Bridge.IngestAsync).RequireRateLimiting("ingest");
app.MapGet("/v1/bridge/decisions", Bridge.PendingDecisionsAsync).RequireRateLimiting("ingest");
app.MapPost("/v1/bridge/activity", Bridge.ActivityAsync).RequireRateLimiting("ingest");
app.MapPost("/v1/bridge/decisions/{id:guid}/forwarded", Bridge.ForwardedAsync).RequireRateLimiting("ingest");
Setup.Map(app);
GitHubLogin.Map(app);
ReadApi.Map(app);
WriteApi.Map(app);
OpsApi.Map(app);
// Web uygulamasının derin linkleri (/?project=...) index.html'e düşer; /v1 ve /healthz asla.
app.MapFallbackToFile("{*path:regex(^(?!v1/|healthz|setup|auth/).*$)}", "index.html");

app.Run();
return 0;

public partial class Program;
