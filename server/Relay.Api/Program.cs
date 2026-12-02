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

var builder = WebApplication.CreateBuilder(args);
var cfg = builder.Configuration;

var connString = cfg.GetConnectionString("Relay") ?? throw new InvalidOperationException("ConnectionStrings:Relay gerekli");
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
builder.Services.ConfigureHttpJsonOptions(o =>
{
    o.SerializerOptions.PropertyNamingPolicy = System.Text.Json.JsonNamingPolicy.SnakeCaseLower;
});

var app = builder.Build();

if (cfg.GetValue("Relay:MigrateOnStart", false))
    await Migrations.RunAsync(dataSource, Migrations.FindDir());

app.UseRateLimiter();
app.UseAuthentication();
app.UseAuthorization();

app.MapGet("/healthz", () => Results.Ok(new { ok = true }));
app.MapPost("/v1/webhooks/github", GitHubWebhook.HandleAsync).RequireRateLimiting("ingest");
app.MapPost("/v1/ingest/bridge", Bridge.IngestAsync).RequireRateLimiting("ingest");
app.MapGet("/v1/bridge/decisions", Bridge.PendingDecisionsAsync).RequireRateLimiting("ingest");
app.MapPost("/v1/bridge/decisions/{id:guid}/forwarded", Bridge.ForwardedAsync).RequireRateLimiting("ingest");
ReadApi.Map(app);
WriteApi.Map(app);

app.Run();
return 0;

public partial class Program;
