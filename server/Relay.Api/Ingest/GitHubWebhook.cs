using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Npgsql;
using Relay.Api.Events;

namespace Relay.Api.Ingest;

/// <summary>POST /v1/webhooks/github (şartname §06). İmza ham gövdede sabit zamanlı doğrulanır;
/// 2xx yalnız olay dayanıklı yazıldıktan sonra döner. Kayıp teslim GitHub'ın redelivery'si
/// ya da kaynak API uzlaştırmasıyla kapanır; aynı X-GitHub-Delivery tekrar gelirse tek olay kalır.</summary>
public static class GitHubWebhook
{
    public const int MaxBodyBytes = 1024 * 1024;

    public static bool VerifySignature(byte[] body, string? header, string secret)
    {
        if (string.IsNullOrEmpty(secret) || header is null || !header.StartsWith("sha256=", StringComparison.Ordinal)) return false;
        byte[] given;
        try { given = Convert.FromHexString(header.AsSpan(7)); }
        catch (FormatException) { return false; }
        var expected = HMACSHA256.HashData(Encoding.UTF8.GetBytes(secret), body);
        return CryptographicOperations.FixedTimeEquals(expected, given);
    }

    public static async Task<IResult> HandleAsync(HttpRequest req, NpgsqlDataSource db, IConfiguration cfg, CancellationToken ct)
    {
        var body = await ReadBodyAsync(req, MaxBodyBytes, ct);
        if (body is null) return Results.StatusCode(413);
        // Ortamda yoksa kurulum sihirbazının GitHub'dan aldığı secret (relay_settings).
        var secret = cfg["Relay:GitHub:WebhookSecret"];
        if (string.IsNullOrEmpty(secret)) secret = await Setup.GetSettingAsync(db, "github_webhook_secret", ct) ?? "";
        if (!VerifySignature(body, req.Headers["X-Hub-Signature-256"], secret))
            return Results.Unauthorized();

        var evt = req.Headers["X-GitHub-Event"].ToString();
        var delivery = req.Headers["X-GitHub-Delivery"].ToString();
        if (string.IsNullOrEmpty(delivery) || delivery.Length > 100) return Results.BadRequest();
        if (JsonNode.Parse(body) is not JsonObject root) return Results.BadRequest();

        var installationId = root["installation"]?["id"]?.ToString();
        if (installationId is null) return Results.Accepted();

        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);

        var integration = await FindIntegrationAsync(conn, tx, installationId, ct);
        if (integration is null) { await tx.RollbackAsync(ct); return Results.Accepted(); }
        var (workspaceId, integrationId, status) = integration.Value;

        // Kurulum/kaldırma kapsamı yeniler. Bağlantı iptalinde ingest durur (§09).
        if (evt == "installation" && root["action"]?.ToString() == "deleted")
        {
            await ExecAsync(conn, tx, "update integrations set status = 'revoked', revoked_at = now() where id = @i", integrationId, ct);
            await tx.CommitAsync(ct);
            return Results.Ok();
        }
        if (evt == "installation_repositories")
        {
            foreach (var r in root["repositories_removed"] as JsonArray ?? new JsonArray())
            {
                await using var cmd = new NpgsqlCommand(
                    "update project_sources set status = 'removed' where integration_id = @i and source_ref = @r", conn, tx);
                cmd.Parameters.AddWithValue("i", integrationId);
                cmd.Parameters.AddWithValue("r", r?["id"]?.ToString() ?? "");
                await cmd.ExecuteNonQueryAsync(ct);
            }
            // GitHub'da repo eklenince Relay'de proje kendiliğinden açılır (2026-12-04, akış A: "Repo ekle").
            // Daha önce çıkarılmış repo eski projesine döner; yeni repo için proje commit'ten sonra açılır.
            var added = new List<(string Id, string Name)>();
            foreach (var r in root["repositories_added"] as JsonArray ?? new JsonArray())
            {
                var rid = r?["id"]?.ToString();
                if (rid is null) continue;
                await using var cmd = new NpgsqlCommand(
                    """
                    with s as (update project_sources set status = 'active' where integration_id = @i and source_ref = @r returning project_id)
                    update projects p set archived_at = null, hidden = false from s where p.id = s.project_id
                    """, conn, tx);
                cmd.Parameters.AddWithValue("i", integrationId);
                cmd.Parameters.AddWithValue("r", rid);
                if (await cmd.ExecuteNonQueryAsync(ct) == 0) added.Add((rid, r!["name"]?.ToString() ?? rid));
            }
            await tx.CommitAsync(ct);
            if (added.Count > 0) await AddProjectsAsync(db, workspaceId, installationId, added, ct);
            return Results.Ok();
        }
        if (status != "active") { await tx.RollbackAsync(ct); return Results.Accepted(); }

        // Eşleme sabit repo id ile; ad değişse de proje aynı kalır.
        var repoId = root["repository"]?["id"]?.ToString();
        var projectId = repoId is null ? null : await FindProjectAsync(conn, tx, integrationId, repoId, ct);
        if (projectId is null) { await tx.RollbackAsync(ct); return Results.Accepted(); }

        var scope = new IngestScope(workspaceId, projectId.Value, integrationId);
        foreach (var e in Map(evt, delivery, root))
        {
            if (EventValidation.Validate(e) is { } err) { await tx.RollbackAsync(ct); return Results.BadRequest(new { error = err }); }
            await EventAppender.AppendAsync(conn, tx, scope, e, ct);
        }
        await tx.CommitAsync(ct);
        return Results.Ok();
    }

    /// Hat haritası işin adını gösterir (yasin 2026-12-04): "PR #12" tek başına neyin yapıldığını söylemiyor.
    /// Başlık GitHub'da zaten görünen meta veri; 120 karakterde kesilir.
    public static string PrLabel(string? number, string? title) =>
        string.IsNullOrWhiteSpace(title) ? $"PR #{number}" : $"PR #{number} · {(title.Length > 120 ? title[..120] : title).Trim()}";

    /// <summary>GitHub yükünü normalize olaylara çevirir. Saf; testte doğrudan çağrılır.
    /// Aynı teslim içindeki alt olaylar tür ekiyle ayrışır (§07 Tekilleştirme).</summary>
    public static IEnumerable<EventInput> Map(string evt, string delivery, JsonObject root)
    {
        var action = root["action"]?.ToString();
        string? S(JsonNode? n) => n?.ToString();
        string Gh(JsonNode? user) => $"gh:{S(user?["login"]) ?? "unknown"}";
        DateTimeOffset At(JsonNode? n) => DateTimeOffset.TryParse(S(n), out var d) ? d : DateTimeOffset.UtcNow;
        EventInput Ev(string type, DateTimeOffset at, string? evidence, JsonObject meta, string? from = null, string? to = null,
            string? correlation = null) =>
            new(1, "github", $"{delivery}:{type}", type, at, FromActorId: from, ToActorId: to, CorrelationId: correlation,
                EvidenceRef: evidence, Metadata: meta);

        switch (evt)
        {
            case "pull_request" when root["pull_request"] is JsonObject pr:
            {
                var number = S(pr["number"]);
                var ev = $"pr:{number}";
                JsonObject Meta() => new()
                {
                    ["number"] = number, ["head_sha"] = S(pr["head"]?["sha"]), ["url"] = S(pr["html_url"]),
                    ["evidence_kind"] = "pr", ["evidence_label"] = PrLabel(number, S(pr["title"])), ["evidence_url"] = S(pr["html_url"]),
                };
                if (action is "opened" or "reopened")
                    yield return Ev("pr.opened", At(pr["updated_at"]), ev, Meta(), Gh(pr["user"]), correlation: ev);
                else if (action == "closed" && pr["merged"]?.GetValue<bool>() == true)
                {
                    var m = Meta();
                    m["merge_commit_sha"] = S(pr["merge_commit_sha"]);
                    yield return Ev("pr.merged", At(pr["merged_at"]), ev, m, Gh(pr["merged_by"]), correlation: ev);
                }
                else if (action == "review_requested" && root["requested_reviewer"] is JsonObject rr)
                    yield return Ev("review.requested", At(pr["updated_at"]), ev, Meta(), Gh(root["sender"]), Gh(rr), ev);
                break;
            }
            case "pull_request_review" when action == "submitted" && root["review"] is JsonObject rv:
            {
                var number = S(root["pull_request"]?["number"]);
                var meta = new JsonObject { ["state"] = S(rv["state"])?.ToLowerInvariant(), ["url"] = S(rv["html_url"]) };
                yield return Ev("review.completed", At(rv["submitted_at"]), $"pr:{number}", meta, Gh(rv["user"]),
                    correlation: $"pr:{number}");
                break;
            }
            case "workflow_run" when root["workflow_run"] is JsonObject run:
            {
                var type = action switch { "requested" => "ci.queued", "in_progress" => "ci.running", "completed" => "ci.completed", _ => null };
                if (type is null) break;
                var runId = S(run["id"]);
                var meta = new JsonObject
                {
                    ["run_id"] = runId, ["head_sha"] = S(run["head_sha"]), ["head_branch"] = S(run["head_branch"]), ["name"] = S(run["name"]),
                    ["conclusion"] = S(run["conclusion"]), ["url"] = S(run["html_url"]),
                    ["evidence_kind"] = "ci_run", ["evidence_label"] = $"{S(run["name"])} #{S(run["run_number"])}",
                    ["evidence_url"] = S(run["html_url"]),
                };
                yield return Ev(type, At(run["updated_at"]), $"ci:{runId}", meta, correlation: $"sha:{S(run["head_sha"])}");
                break;
            }
        }
    }

    public static async Task<byte[]?> ReadBodyAsync(HttpRequest req, int max, CancellationToken ct)
    {
        if (req.ContentLength > max) return null;
        using var ms = new MemoryStream();
        var buf = new byte[16 * 1024];
        int n;
        while ((n = await req.Body.ReadAsync(buf, ct)) > 0)
        {
            if (ms.Length + n > max) return null;
            ms.Write(buf, 0, n);
        }
        return ms.ToArray();
    }

    static async Task AddProjectsAsync(NpgsqlDataSource db, Guid workspaceId, string installationId,
        List<(string Id, string Name)> repos, CancellationToken ct)
    {
        await using var conn = await db.OpenConnectionAsync(ct);
        await using var ownerCmd = new NpgsqlCommand(
            "select user_id from memberships where workspace_id = @w and role = 'owner' order by created_at limit 1", conn);
        ownerCmd.Parameters.AddWithValue("w", workspaceId);
        if (await ownerCmd.ExecuteScalarAsync(ct) is not Guid owner) return;
        foreach (var (id, name) in repos)
        {
            var slug = Admin.Slug(name);
            await using var taken = new NpgsqlCommand("select count(*) from projects where workspace_id = @w and slug = @s", conn);
            taken.Parameters.AddWithValue("w", workspaceId);
            taken.Parameters.AddWithValue("s", slug);
            if ((long)(await taken.ExecuteScalarAsync(ct))! > 0) slug += "-" + id;
            await Admin.CreateProjectAsync(db, owner, "-", Setup.Names.GetValueOrDefault(name, name), slug, null, installationId, id, null, workspaceId);
        }
    }

    static async Task<(Guid, Guid, string)?> FindIntegrationAsync(NpgsqlConnection c, NpgsqlTransaction tx, string inst, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand(
            "select workspace_id, id, status from integrations where kind = 'github' and external_id = @x", c, tx);
        cmd.Parameters.AddWithValue("x", inst);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        return await r.ReadAsync(ct) ? (r.GetGuid(0), r.GetGuid(1), r.GetString(2)) : null;
    }

    static async Task<Guid?> FindProjectAsync(NpgsqlConnection c, NpgsqlTransaction tx, Guid integrationId, string sourceRef, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand(
            "select project_id from project_sources where integration_id = @i and source_ref = @r and status = 'active'", c, tx);
        cmd.Parameters.AddWithValue("i", integrationId);
        cmd.Parameters.AddWithValue("r", sourceRef);
        return await cmd.ExecuteScalarAsync(ct) as Guid?;
    }

    static async Task ExecAsync(NpgsqlConnection c, NpgsqlTransaction tx, string sql, Guid id, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand(sql, c, tx);
        cmd.Parameters.AddWithValue("i", id);
        await cmd.ExecuteNonQueryAsync(ct);
    }
}
