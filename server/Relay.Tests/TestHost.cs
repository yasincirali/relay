using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Npgsql;
using Relay.Api;
using Relay.Api.Infra;
using Relay.Api.Projection;

namespace Relay.Tests;

/// <summary>Gerçek PostgreSQL'e karşı koşar (RELAY_TEST_DB, varsayılan yerel relay_test). Şema her koşuda sıfırlanır.</summary>
public sealed class TestHost : IAsyncLifetime
{
    public const string WebhookSecret = "test-webhook-secret";
    public const string JwtSecret = "test-jwt-secret-en-az-otuz-iki-bayt-uzunlugunda-0123";
    public WebApplicationFactory<Program> Factory { get; private set; } = null!;
    public NpgsqlDataSource Db => Factory.Services.GetRequiredService<NpgsqlDataSource>();
    public Projector Projector => Factory.Services.GetRequiredService<Projector>();
    public IConfiguration Config => Factory.Services.GetRequiredService<IConfiguration>();

    public async Task InitializeAsync()
    {
        var cs = Environment.GetEnvironmentVariable("RELAY_TEST_DB") ?? "Host=localhost;Database=relay_test;Username=relay;Password=relay";
        Environment.SetEnvironmentVariable("ConnectionStrings__Relay", cs);
        Environment.SetEnvironmentVariable("Relay__RunWorker", "false");
        Environment.SetEnvironmentVariable("Relay__MigrateOnStart", "false");
        Environment.SetEnvironmentVariable("Relay__Auth__JwtSecret", JwtSecret);
        Environment.SetEnvironmentVariable("Relay__GitHub__WebhookSecret", WebhookSecret);
        await using (var raw = NpgsqlDataSource.Create(cs))
        {
            await using var cmd = raw.CreateCommand("drop schema public cascade; create schema public;");
            await cmd.ExecuteNonQueryAsync();
            await Migrations.RunAsync(raw, Migrations.FindDir());
        }
        Factory = new WebApplicationFactory<Program>().WithWebHostBuilder(b => b.UseEnvironment("Testing"));
        _ = Factory.Server;
    }

    public Task DisposeAsync() { Factory.Dispose(); return Task.CompletedTask; }

    public HttpClient Client(Guid? user = null)
    {
        var c = Factory.CreateClient();
        if (user is { } u) c.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", Admin.DevToken(Config, u));
        return c;
    }

    public async Task<Admin.CreatedProject> NewProjectAsync(Guid owner)
    {
        var tag = Guid.NewGuid().ToString("N")[..8];
        return await Admin.CreateProjectAsync(Db, owner, "WS " + tag, "Birdie " + tag, "birdie-" + tag, "S12", "inst-" + tag, "repo-" + tag, null);
    }

    public async Task AddMemberAsync(Guid workspace, Guid user, string role)
    {
        await using var cmd = Db.CreateCommand("insert into memberships(workspace_id, user_id, role) values ($1, $2, $3)");
        cmd.Parameters.AddWithValue(workspace);
        cmd.Parameters.AddWithValue(user);
        cmd.Parameters.AddWithValue(role);
        await cmd.ExecuteNonQueryAsync();
    }

    public async Task<long> ScalarAsync(string sql, params object[] ps)
    {
        await using var cmd = Db.CreateCommand(sql);
        foreach (var p in ps) cmd.Parameters.AddWithValue(p);
        return Convert.ToInt64(await cmd.ExecuteScalarAsync());
    }

    public static string Sign(string body) =>
        "sha256=" + Convert.ToHexString(HMACSHA256.HashData(Encoding.UTF8.GetBytes(WebhookSecret), Encoding.UTF8.GetBytes(body))).ToLowerInvariant();
}

[CollectionDefinition("db")]
public sealed class DbCollection : ICollectionFixture<TestHost>;
