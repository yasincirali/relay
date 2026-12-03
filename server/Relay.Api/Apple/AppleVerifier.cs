using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Npgsql;
using Relay.Api.Events;
using Relay.Api.Projection;

namespace Relay.Api.Apple;

/// <summary>
/// P2: CI manifestinin beyanını App Store Connect'ten bağımsız doğrular (§06 "API'de processing ve seçilen
/// beta grup ilişkisini ayrıca doğrula"). Yalnız okur; yayın anahtarı telefona ya da istemciye gitmez.
/// Anahtar yoksa kapalıdır ve zincir CI beyanıyla "doğrulanmadı" etiketiyle görünür.
/// Bulduğunu normal olay olarak yazar (kaynak apple, verified_by=apple_api); deterministik id ile tekrar yoklama tek olay.
/// </summary>
public sealed class AppleVerifier(NpgsqlDataSource db, IHttpClientFactory http, IConfiguration cfg, ILogger<AppleVerifier> log) : BackgroundService
{
    public bool Enabled => KeyId is { Length: > 0 } && IssuerId is { Length: > 0 } && PrivateKeyPem is { Length: > 0 };
    string? KeyId => cfg["Relay:Apple:KeyId"];
    string? IssuerId => cfg["Relay:Apple:IssuerId"];
    string? PrivateKeyPem => cfg["Relay:Apple:PrivateKey"] is { Length: > 0 } k ? k
        : cfg["Relay:Apple:PrivateKeyPath"] is { Length: > 0 } p && File.Exists(p) ? File.ReadAllText(p) : null;
    string BaseUrl => cfg["Relay:Apple:BaseUrl"] ?? "https://api.appstoreconnect.apple.com";

    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        if (!Enabled) { log.LogInformation("Apple doğrulaması kapalı: App Store Connect anahtarı yok"); return; }
        while (!ct.IsCancellationRequested)
        {
            try { await RunOnceAsync(ct); }
            catch (Exception ex) when (ex is not OperationCanceledException) { log.LogWarning(ex, "Apple uzlaştırma hatası"); }
            await Task.Delay(TimeSpan.FromSeconds(60), ct);
        }
    }

    sealed record Target(Guid WorkspaceId, Guid ProjectId, string AppId, string GroupId, ReleaseChain Chain);

    /// <summary>Testler de çağırır. Yazılan yeni olay sayısını döner.</summary>
    public async Task<int> RunOnceAsync(CancellationToken ct = default)
    {
        if (!Enabled) return 0;
        var targets = new List<Target>();
        await using (var conn = await db.OpenConnectionAsync(ct))
        await using (var cmd = new NpgsqlCommand("""
            select p.workspace_id, p.id, p.apple_app_id, p.apple_beta_group_id, pp.state::text
            from projects p join project_projection pp on pp.project_id = p.id
            where p.apple_app_id is not null and p.apple_beta_group_id is not null
            """, conn))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct))
            {
                var state = JsonSerializer.Deserialize<ProjectState>(r.GetString(4), Json.Options) ?? new();
                // Bitmiş zincir (Apple doğruladı + grup hazır) ya da Apple'ın reddettiği build yeniden sorulmaz.
                foreach (var ch in state.Releases.Values
                             .Where(c => c.BuildNumber is not null && (c.AppleAppId is null || c.AppleAppId == r.GetString(2)))
                             .Where(c => c.Apple != "failed" && !(c.AppleVerified && c.ReadyForTest))
                             .OrderByDescending(c => c.LastSeq).Take(10))
                    targets.Add(new(r.GetGuid(0), r.GetGuid(1), r.GetString(2), r.GetString(3), ch));
            }

        var written = 0;
        var client = http.CreateClient("apple");
        foreach (var t in targets) written += await VerifyAsync(client, t, ct);
        return written;
    }

    async Task<int> VerifyAsync(HttpClient client, Target t, CancellationToken ct)
    {
        var q = $"/v1/builds?filter[app]={Uri.EscapeDataString(t.AppId)}&filter[version]={Uri.EscapeDataString(t.Chain.BuildNumber!)}"
              + (t.Chain.MarketingVersion is { } mv ? $"&filter[preReleaseVersion.version]={Uri.EscapeDataString(mv)}" : "")
              + "&include=betaGroups,betaAppReviewSubmission&limit=2";
        using var req = new HttpRequestMessage(HttpMethod.Get, BaseUrl + q);
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", Token());
        using var res = await client.SendAsync(req, ct);
        if (!res.IsSuccessStatusCode)
        {
            // Hata gövdesi loglanmaz (Apple yanıtında hesap bilgisi olabilir); yalnız kod.
            log.LogWarning("App Store Connect {Code}", (int)res.StatusCode);
            return 0;
        }
        var doc = JsonNode.Parse(await res.Content.ReadAsStringAsync(ct))!;
        if (doc["data"] is not JsonArray { Count: > 0 } data) return 0;
        var build = data[0]!;
        var buildId = build["id"]!.ToString();
        var processing = build["attributes"]?["processingState"]?.ToString() ?? "PROCESSING";
        var included = doc["included"] as JsonArray ?? new JsonArray();
        var groupIds = (build["relationships"]?["betaGroups"]?["data"] as JsonArray ?? new JsonArray()).Select(g => g?["id"]?.ToString()).ToHashSet();
        var group = included.FirstOrDefault(i => i?["type"]?.ToString() == "betaGroups" && i["id"]?.ToString() == t.GroupId);
        var review = included.FirstOrDefault(i => i?["type"]?.ToString() == "betaAppReviewSubmissions")?["attributes"]?["betaReviewState"]?.ToString();

        var events = new List<EventInput>();
        JsonObject Meta() => new()
        {
            ["head_sha"] = t.Chain.Sha, ["build_number"] = t.Chain.BuildNumber, ["marketing_version"] = t.Chain.MarketingVersion,
            ["apple_app_id"] = t.AppId, ["verified_by"] = "apple_api",
        };
        var now = DateTimeOffset.UtcNow;
        var m = Meta(); m["processing_state"] = processing;
        events.Add(new(1, "apple", $"apple:{buildId}:processing:{processing}", "build.processing", now, Metadata: m));
        // Seçilen grup bu build'e bağlı değilse "hazır" olayı yazılmaz; bilinmiyor/bekliyor kalır.
        if (processing == "VALID" && groupIds.Contains(t.GroupId) && group is not null)
        {
            var external = group["attributes"]?["isInternalGroup"]?.GetValue<bool>() == false;
            var g = Meta();
            g["group_name"] = group["attributes"]?["name"]?.ToString();
            g["group_type"] = external ? "external" : "internal";
            if (review is not null) g["beta_review_state"] = review.ToLowerInvariant();
            events.Add(new(1, "apple", $"apple:{buildId}:group:{t.GroupId}:{review ?? "-"}", "beta.group_ready", now.AddMilliseconds(1), Metadata: g));
        }

        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);
        // Sahip Apple kaynağını iptal ettiyse doğrulama durur (§09 "bağlantı iptalinde ingest durur").
        if (await IntegrationAsync(conn, tx, t.WorkspaceId, ct) is not { } integration) return 0;
        var scope = new IngestScope(t.WorkspaceId, t.ProjectId, integration);
        var written = 0;
        foreach (var e in events)
            if (!(await EventAppender.AppendAsync(conn, tx, scope, e, ct)).Duplicate) written++;
        // Kaynak gerçekten yanıt verdi: "Son doğrulama" ilerler (§09, sahte canlı nokta yok).
        await using (var cmd = new NpgsqlCommand("update projects set last_verified_at = now() where id = @p", conn, tx))
        {
            cmd.Parameters.AddWithValue("p", t.ProjectId);
            await cmd.ExecuteNonQueryAsync(ct);
        }
        await tx.CommitAsync(ct);
        return written;
    }

    /// <summary>App Store Connect JWT'si: ES256, en çok 20 dk (Apple sınırı). Anahtar loglanmaz.</summary>
    string Token()
    {
        using var ec = ECDsa.Create();
        ec.ImportFromPem(PrivateKeyPem);
        string B(byte[] b) => Notify.B64.Encode(b);
        var header = B(JsonSerializer.SerializeToUtf8Bytes(new { alg = "ES256", kid = KeyId, typ = "JWT" }));
        var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        var claims = B(JsonSerializer.SerializeToUtf8Bytes(new { iss = IssuerId, iat = now, exp = now + 15 * 60, aud = "appstoreconnect-v1" }));
        return $"{header}.{claims}.{B(ec.SignData(Encoding.ASCII.GetBytes($"{header}.{claims}"), HashAlgorithmName.SHA256))}";
    }

    static async Task<Guid?> IntegrationAsync(NpgsqlConnection conn, NpgsqlTransaction tx, Guid workspaceId, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand("""
            insert into integrations (workspace_id, kind, external_id) values (@w, 'apple', 'app-store-connect')
            on conflict (workspace_id, kind, external_id) do update set external_id = excluded.external_id
            returning id, status
            """, conn, tx);
        cmd.Parameters.AddWithValue("w", workspaceId);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        await r.ReadAsync(ct);
        return r.GetString(1) == "active" ? r.GetGuid(0) : null;
    }
}
