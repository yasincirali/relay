using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Npgsql;
using Relay.Api.Events;

namespace Relay.Api.Ingest;

/// <summary>Claude Code köprüsü ve CI manifesti için alıcı (§06). Token kısa kapsamlı, tek projeye bağlı;
/// gövdedeki workspace/proje alanları yok sayılır. Transkript, prompt, araç girdisi alınmaz.</summary>
public static class Bridge
{
    public const int MaxBodyBytes = 64 * 1024;
    public const int MaxBatch = 50;

    public sealed record BridgeAuth(Guid WorkspaceId, Guid IntegrationId, string Kind, Guid ProjectId);

    public static string NewToken() => "rly_" + Convert.ToHexString(RandomNumberGenerator.GetBytes(24)).ToLowerInvariant();
    public static byte[] Hash(string token) => SHA256.HashData(Encoding.UTF8.GetBytes(token));

    public static async Task<BridgeAuth?> AuthenticateAsync(HttpRequest req, NpgsqlConnection conn, NpgsqlTransaction? tx, CancellationToken ct)
    {
        var h = req.Headers.Authorization.ToString();
        if (!h.StartsWith("Bearer rly_", StringComparison.Ordinal) || h.Length > 200) return null;
        // Karşılaştırma hash üzerinden indeksle; düz token saklanmaz, zamanlama farkı token'ı sızdırmaz.
        await using var cmd = new NpgsqlCommand("""
            select i.workspace_id, i.id, i.kind, ps.project_id
            from integrations i
            join project_sources ps on ps.integration_id = i.id and ps.status = 'active'
            where i.token_hash = @h and i.status = 'active' and i.kind in ('claude_bridge','ci_manifest','codex_link')
            """, conn, tx);
        cmd.Parameters.AddWithValue("h", Hash(h["Bearer ".Length..]));
        await using (var r = await cmd.ExecuteReaderAsync(ct))
        {
            if (await r.ReadAsync(ct))
            {
                var a = new BridgeAuth(r.GetGuid(0), r.GetGuid(1), r.GetString(2), r.GetGuid(3));
                // Bir token tek projeye bağlıdır; birden çok kaynak eşlenmişse hangisi olduğu belirsizdir, reddet.
                return await r.ReadAsync(ct) ? null : a;
            }
        }
        return await WorkspaceAuthAsync(req, conn, tx, Hash(h["Bearer ".Length..]), ct);
    }

    /// <summary>Çalışma alanı köprü token'ı (2026-12-04, yasin "development'a devam eden user'ları görmek"):
    /// bulut ortamında tek token tüm repolara yeter. Proje, oturumun açıldığı reponun adından
    /// (X-Relay-Repo, proje slug'ı) o çalışma alanı içinde bulunur; başka alana geçemez.</summary>
    static async Task<BridgeAuth?> WorkspaceAuthAsync(HttpRequest req, NpgsqlConnection conn, NpgsqlTransaction? tx, byte[] hash, CancellationToken ct)
    {
        var repo = req.Headers["X-Relay-Repo"].ToString();
        if (string.IsNullOrEmpty(repo) || repo.Length > 100) return null;
        await using var cmd = new NpgsqlCommand("""
            select i.workspace_id, i.id, p.id from integrations i
            join projects p on p.workspace_id = i.workspace_id and p.slug = @s and p.archived_at is null
            where i.token_hash = @h and i.status = 'active' and i.kind = 'claude_bridge' and i.external_id = 'workspace'
            """, conn, tx);
        cmd.Parameters.AddWithValue("h", hash);
        cmd.Parameters.AddWithValue("s", Admin.Slug(repo));
        await using var r = await cmd.ExecuteReaderAsync(ct);
        return await r.ReadAsync(ct) ? new BridgeAuth(r.GetGuid(0), r.GetGuid(1), "claude_bridge", r.GetGuid(2)) : null;
    }

    /// <summary>Çalışma alanı köprü token'ını üretir ya da yeniler; eskisi o anda geçersizleşir. Düz token yalnız dönüşte.</summary>
    public static async Task<string> RotateWorkspaceTokenAsync(NpgsqlConnection conn, Guid workspaceId, CancellationToken ct)
    {
        var token = NewToken();
        await using var cmd = new NpgsqlCommand("""
            insert into integrations(workspace_id, kind, external_id, token_hash) values (@w, 'claude_bridge', 'workspace', @h)
            on conflict (workspace_id, kind, external_id) do update set token_hash = excluded.token_hash, status = 'active', revoked_at = null
            """, conn);
        cmd.Parameters.AddWithValue("w", workspaceId);
        cmd.Parameters.AddWithValue("h", Hash(token));
        await cmd.ExecuteNonQueryAsync(ct);
        return token;
    }

    static readonly string[] CiManifestFields =
        { "repo_id", "workflow_run_id", "head_sha", "apple_app_id", "platform", "marketing_version", "build_number" };

    public static async Task<IResult> IngestAsync(HttpRequest req, NpgsqlDataSource db, CancellationToken ct)
    {
        var body = await GitHubWebhook.ReadBodyAsync(req, MaxBodyBytes, ct);
        if (body is null) return Results.StatusCode(413);

        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);
        var auth = await AuthenticateAsync(req, conn, tx, ct);
        if (auth is null) return Results.Unauthorized();

        List<EventInput> events;
        try { events = Parse(body); }
        catch (Exception ex) when (ex is JsonException or FormatException or InvalidOperationException)
        {
            return Results.BadRequest(new { error = "gövde okunamadı" });
        }
        if (events.Count is 0 or > MaxBatch) return Results.BadRequest(new { error = "1-50 olay" });

        var allowed = auth.Kind switch
        {
            "claude_bridge" => EventTypes.ClaudeBridge,
            "codex_link" => EventTypes.CodexLink,
            _ => EventTypes.CiManifest,
        };
        var scope = new IngestScope(auth.WorkspaceId, auth.ProjectId, auth.IntegrationId);
        var results = new JsonArray();
        try
        {
            foreach (var e in events)
            {
                if (EventValidation.Validate(e) is { } err) return Results.BadRequest(new { error = err, e.SourceEventId });
                if (!allowed.Contains(e.Type)) return Results.BadRequest(new { error = "bu köprü bu türü gönderemez", e.Type });
                if (auth.Kind == "ci_manifest" && CiManifestFields.Any(f => e.Metadata?[f] is null))
                    return Results.BadRequest(new { error = "CI manifesti eksik", required = CiManifestFields });
                // "Apple API doğruladı" işaretini yalnız Relay'in kendi doğrulayıcısı koyar; köprü beyanı bunu taşıyamaz.
                e.Metadata?.Remove("verified_by");
                var res = await EventAppender.AppendAsync(conn, tx, scope, e with { Source = auth.Kind }, ct);
                results.Add(new JsonObject { ["source_event_id"] = e.SourceEventId, ["seq"] = res.Seq, ["duplicate"] = res.Duplicate });
            }
        }
        catch (IngestRejected ex) { return Results.UnprocessableEntity(new { error = ex.Message }); }
        await tx.CommitAsync(ct);
        return Results.Ok(new JsonObject { ["accepted"] = results });
    }

    public static List<EventInput> Parse(byte[] body)
    {
        var node = JsonNode.Parse(body);
        var arr = node is JsonObject o && o["events"] is JsonArray a ? a : node is JsonArray top ? top : new JsonArray(node!.DeepClone());
        return arr.Select(n => n as JsonObject ?? throw new FormatException()).Select(o => new EventInput(
            SchemaVersion: o["schema_version"]?.GetValue<int>() ?? 0,
            Source: o["source"]?.ToString() ?? "bridge",
            SourceEventId: o["source_event_id"]?.ToString() ?? "",
            Type: o["type"]?.ToString() ?? "",
            OccurredAt: DateTimeOffset.Parse(o["occurred_at"]?.ToString() ?? throw new FormatException()),
            WorkItemId: o["work_item_id"]?.ToString(),
            SourceSessionId: o["source_session_id"]?.ToString(),
            FromActorId: o["from_actor_id"]?.ToString(),
            ToActorId: o["to_actor_id"]?.ToString(),
            CausationId: o["causation_id"]?.ToString(),
            CorrelationId: o["correlation_id"]?.ToString(),
            EvidenceRef: o["evidence_ref"]?.ToString(),
            Metadata: o["metadata"] as JsonObject)).ToList();
    }

    /// <summary>GET /v1/bridge/decisions: kaydedilmiş ama iletilmemiş kararlar. İş akışı Relay'den çeker;
    /// Relay dışarıya URL çağırmaz (SSRF yüzeyi yok).</summary>
    public static async Task<IResult> PendingDecisionsAsync(HttpRequest req, NpgsqlDataSource db, CancellationToken ct)
    {
        await using var conn = await db.OpenConnectionAsync(ct);
        var auth = await AuthenticateAsync(req, conn, null, ct);
        if (auth is null || auth.Kind != "claude_bridge") return Results.Unauthorized();
        await using var cmd = new NpgsqlCommand("""
            select id, source_ref, work_item_id, chosen_option, version from decisions
            where project_id = @p and status = 'recorded' order by recorded_at
            """, conn);
        cmd.Parameters.AddWithValue("p", auth.ProjectId);
        var list = new JsonArray();
        await using var r = await cmd.ExecuteReaderAsync(ct);
        while (await r.ReadAsync(ct))
            list.Add(new JsonObject
            {
                ["decision_id"] = r.GetGuid(0), ["source_event_id"] = r.GetString(1),
                ["work_item_id"] = r.IsDBNull(2) ? null : r.GetString(2), ["chosen_option"] = r.GetString(3),
                ["version"] = r.GetInt32(4),
            });
        return Results.Ok(new JsonObject { ["decisions"] = list });
    }

    /// <summary>POST /v1/bridge/decisions/{id}/forwarded: iş akışı kararı aldı. "İletildi" ≠ "uygulandı".</summary>
    public static async Task<IResult> ForwardedAsync(Guid id, HttpRequest req, NpgsqlDataSource db, CancellationToken ct)
    {
        await using var conn = await db.OpenConnectionAsync(ct);
        var auth = await AuthenticateAsync(req, conn, null, ct);
        if (auth is null || auth.Kind != "claude_bridge") return Results.Unauthorized();
        await using var cmd = new NpgsqlCommand("""
            update decisions set status = 'forwarded', forwarded_at = now(), version = version + 1
            where id = @d and project_id = @p and status = 'recorded'
            """, conn);
        cmd.Parameters.AddWithValue("d", id);
        cmd.Parameters.AddWithValue("p", auth.ProjectId);
        if (await cmd.ExecuteNonQueryAsync(ct) != 1) return Results.Conflict();
        // Karar durumu event_log dışında değişti; istemci snapshot'ı yenilesin diye sinyal.
        await using var n = new NpgsqlCommand(
            "select pg_notify('relay_project', @p::text || ':' || coalesce((select high_water_seq from project_projection where project_id = @p), 0))", conn);
        n.Parameters.AddWithValue("p", auth.ProjectId);
        await n.ExecuteNonQueryAsync(ct);
        return Results.Ok();
    }
}
