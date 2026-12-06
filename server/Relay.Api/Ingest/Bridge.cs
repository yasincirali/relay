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

    public sealed record ClientHello(byte[] Hash, string Label, string Repo);

    /// <summary>Anahtarsız istemci başlıkları: X-Relay-Client (64 hex), X-Relay-Repo, isteğe bağlı X-Relay-Client-Label.</summary>
    public static ClientHello? ClientHeaders(HttpRequest req)
    {
        if (req.Headers.Authorization.Count > 0) return null;
        var id = req.Headers["X-Relay-Client"].ToString();
        var repo = req.Headers["X-Relay-Repo"].ToString();
        if (id.Length != 64 || !id.All(Uri.IsHexDigit) || repo.Length is 0 or > 100) return null;
        var label = req.Headers["X-Relay-Client-Label"].ToString();
        label = label.Length is > 0 and <= 60 ? label : "Yapay zekâ istemcisi";
        return new ClientHello(Hash(id.ToLowerInvariant()), label, repo);
    }

    /// <summary>Onaylı istemci: repo adına uyan projenin çalışma alanında onaylanmışsa o projeye yazar.</summary>
    static async Task<BridgeAuth?> ClientAuthAsync(HttpRequest req, NpgsqlConnection conn, NpgsqlTransaction? tx, CancellationToken ct)
    {
        if (ClientHeaders(req) is not { } ch) return null;
        await using var cmd = new NpgsqlCommand("""
            select p.workspace_id, c.integration_id, p.id from projects p
            join bridge_clients c on c.workspace_id = p.workspace_id and c.client_hash = @h and c.status = 'approved'
            join integrations i on i.id = c.integration_id and i.status = 'active'
            where p.slug = @s and p.archived_at is null
            limit 1
            """, conn, tx);
        cmd.Parameters.AddWithValue("h", ch.Hash);
        cmd.Parameters.AddWithValue("s", Admin.Slug(ch.Repo));
        await using var r = await cmd.ExecuteReaderAsync(ct);
        if (!await r.ReadAsync(ct)) return null;
        var a = new BridgeAuth(r.GetGuid(0), r.GetGuid(1), "claude_bridge", r.GetGuid(2));
        await r.CloseAsync();
        await using var seen = new NpgsqlCommand("update bridge_clients set last_seen = now(), last_repo = @r where client_hash = @h and workspace_id = @w", conn, tx);
        seen.Parameters.AddWithValue("r", ch.Repo);
        seen.Parameters.AddWithValue("h", ch.Hash);
        seen.Parameters.AddWithValue("w", a.WorkspaceId);
        await seen.ExecuteNonQueryAsync(ct);
        return a;
    }

    /// <summary>Repo bir projeye uyuyorsa o çalışma alanına onay bekleyen istemci yazar. Reddedilmiş istemci yeniden sormaz;
    /// bir çalışma alanında en çok 20 bekleyen olur ki rastgele istekler listeyi doldurmasın.</summary>
    static async Task<bool> RecordPendingAsync(NpgsqlDataSource db, ClientHello ch, CancellationToken ct)
    {
        await using var conn = await db.OpenConnectionAsync(ct);
        await using var cmd = new NpgsqlCommand("""
            insert into bridge_clients(workspace_id, client_hash, label, last_repo)
            select distinct p.workspace_id, @h, @l, @r from projects p
            where p.slug = @s and p.archived_at is null
              and (select count(*) from bridge_clients b where b.workspace_id = p.workspace_id and b.status = 'pending') < 20
            on conflict (workspace_id, client_hash) do update set last_seen = now(), last_repo = excluded.last_repo, label = excluded.label
              where bridge_clients.status = 'pending'
            """, conn);
        cmd.Parameters.AddWithValue("h", ch.Hash);
        cmd.Parameters.AddWithValue("l", ch.Label);
        cmd.Parameters.AddWithValue("r", ch.Repo);
        cmd.Parameters.AddWithValue("s", Admin.Slug(ch.Repo));
        return await cmd.ExecuteNonQueryAsync(ct) > 0;
    }

    /// <summary>Bekleyen istemciyi onaylar: istemciye özel claude_bridge entegrasyonu açılır (iptal edilebilir).</summary>
    public static async Task<bool> ApproveClientAsync(NpgsqlConnection conn, Guid workspaceId, Guid clientId, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand("""
            with c as (select id, client_hash from bridge_clients where id = @c and workspace_id = @w),
            i as (
              insert into integrations(workspace_id, kind, external_id, token_hash)
              select @w, 'claude_bridge', 'client:' || c.id, c.client_hash from c
              on conflict (workspace_id, kind, external_id) do update set status = 'active', revoked_at = null
              returning id)
            update bridge_clients set status = 'approved', integration_id = (select id from i) where id = @c and workspace_id = @w
            """, conn);
        cmd.Parameters.AddWithValue("c", clientId);
        cmd.Parameters.AddWithValue("w", workspaceId);
        return await cmd.ExecuteNonQueryAsync(ct) > 0;
    }

    /// <summary>İstemciyi kaldırır ya da bekleyeni reddeder: entegrasyon iptal, istemci bir daha sormaz.</summary>
    public static async Task<bool> RevokeClientAsync(NpgsqlConnection conn, Guid workspaceId, Guid clientId, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand("""
            update integrations set status = 'revoked', revoked_at = now()
              where id = (select integration_id from bridge_clients where id = @c and workspace_id = @w);
            update bridge_clients set status = 'revoked' where id = @c and workspace_id = @w;
            """, conn);
        cmd.Parameters.AddWithValue("c", clientId);
        cmd.Parameters.AddWithValue("w", workspaceId);
        return await cmd.ExecuteNonQueryAsync(ct) > 0;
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
        var auth = await AuthenticateAsync(req, conn, tx, ct) ?? await ClientAuthAsync(req, conn, tx, ct);
        if (auth is null)
        {
            // Tanınmayan istemci: olay yazılmaz, sahibin onayına düşer (akış A).
            if (ClientHeaders(req) is { } ch && await RecordPendingAsync(db, ch, ct)) return Results.Accepted(value: new { pending = true });
            return Results.Unauthorized();
        }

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
                if (auth.Kind == "claude_bridge") await SeatAsync(conn, tx, scope, e, ct);
                results.Add(new JsonObject { ["source_event_id"] = e.SourceEventId, ["seq"] = res.Seq, ["duplicate"] = res.Duplicate });
            }
        }
        catch (IngestRejected ex) { return Results.UnprocessableEntity(new { error = ex.Message }); }
        await tx.CommitAsync(ct);
        return Results.Ok(new JsonObject { ["accepted"] = results });
    }

    static readonly string[] AgentLooks = { "bun", "curly", "glasses", "beanie" };

    /// <summary>Ofis yalnız masası (desk) dolu aktörleri çizer. Masayı rol değil aktif thread belirler (yasin 2026-12-04):
    /// köprüden gelen her thread (claude-&lt;oturum6&gt;) başlayınca "aktif" olur, bitince masası boşalır; yeri istemci
    /// aktif sayısına göre dağıtır (5'i aşınca sahne uzaklaşır). Alt ajanlar ana thread'in masasındadır.</summary>
    static async Task SeatAsync(NpgsqlConnection conn, NpgsqlTransaction tx, IngestScope scope, EventInput e, CancellationToken ct)
    {
        // Alt ajan olayı (claude-x/ajan) ana thread'i oturtur: duyurusu kaçmış eski thread ofise ilk alt ajanında düşer.
        var key = e.FromActorId?.Split('/')[0];
        if (string.IsNullOrEmpty(key) || e.Type is "work.consult_answered" or "owner.decision_applied") return;
        if (e.Type == "session.ended")
        {
            await using var free = new NpgsqlCommand("update actors set desk = null where project_id = @p and actor_key = @k and role = 'agent'", conn, tx);
            free.Parameters.AddWithValue("p", scope.ProjectId);
            free.Parameters.AddWithValue("k", key);
            await free.ExecuteNonQueryAsync(ct);
            return;
        }
        // Görünüş: aktiflerde kullanılmayan ilk karakter; hepsi kullanılıyorsa anahtardan sabit seçim.
        var looks = new HashSet<string>();
        await using (var q = new NpgsqlCommand("select silhouette from actors where project_id = @p and desk is not null and silhouette is not null and actor_key <> @k", conn, tx))
        {
            q.Parameters.AddWithValue("p", scope.ProjectId);
            q.Parameters.AddWithValue("k", key);
            await using var r = await q.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct)) looks.Add(r.GetString(0));
        }
        var look = AgentLooks.FirstOrDefault(l => !looks.Contains(l)) ?? AgentLooks[key.Sum(c => c) % AgentLooks.Length];
        await using var up = new NpgsqlCommand("""
            insert into actors(workspace_id, project_id, actor_key, display_name, role, desk, silhouette)
            values (@w, @p, @k, @n, 'agent', 'aktif', @s)
            on conflict (project_id, actor_key) do update set desk = coalesce(actors.desk, 'aktif')
            """, conn, tx);
        up.Parameters.AddWithValue("w", scope.WorkspaceId);
        up.Parameters.AddWithValue("p", scope.ProjectId);
        up.Parameters.AddWithValue("k", key);
        up.Parameters.AddWithValue("n", "Claude " + key.Replace("claude-", ""));
        up.Parameters.AddWithValue("s", look);
        await up.ExecuteNonQueryAsync(ct);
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

    static readonly string[] ActivityFields = { "tool", "target", "commit", "note", "repo", "waiting", "waiting_tool" };

    /// <summary>POST /v1/bridge/activity (2026-12-04, yasin seçenek B): thread'in o anki aracı/dosyası, son commit başlığı
    /// ve kendi tek satırlık notu actors satırına yazılır (olay değil, son değer). Yanıtta sahibin bu thread'e bekleyen
    /// notları döner ve "iletildi" işaretlenir; köprü bunları thread'e verir. Konuşma/komut metni kabul edilmez:
    /// yalnız bilinen alanlar, her biri 200 karakterle sınırlı.</summary>
    public static async Task<IResult> ActivityAsync(HttpRequest req, NpgsqlDataSource db, CancellationToken ct)
    {
        var body = await GitHubWebhook.ReadBodyAsync(req, 4096, ct);
        if (body is null) return Results.StatusCode(413);
        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);
        var auth = await AuthenticateAsync(req, conn, tx, ct) ?? await ClientAuthAsync(req, conn, tx, ct);
        if (auth is null || auth.Kind != "claude_bridge") return Results.Unauthorized();
        JsonObject? o;
        try { o = JsonNode.Parse(body) as JsonObject; }
        catch (JsonException) { return Results.BadRequest(); }
        var actor = o?["actor"]?.ToString();
        if (string.IsNullOrEmpty(actor) || actor.Length > 120 || actor.Contains('/')) return Results.BadRequest(new { error = "actor" });
        var act = new JsonObject();
        if (o!["activity"] is JsonObject a)
            foreach (var f in ActivityFields)
                if (a[f]?.ToString() is { Length: > 0 } v) act[f] = v.Length > 200 ? v[..200] : v;

        // Bekleme sinyali (2026-12-05) son aracı ve notu silmez, üstüne yazılır; sonraki araç bildirimi onu temizler.
        await using (var up = new NpgsqlCommand("""
            update actors set activity = case when @a::jsonb ? 'waiting' then (coalesce(activity, '{}'::jsonb) - 'waiting_tool' - 'notified') || @a::jsonb
                                              when @a::jsonb ? 'note' or activity is null then @a::jsonb
                                              else @a::jsonb || jsonb_build_object('note', activity->'note') end,
                              activity_at = now()
            where project_id = @p and actor_key = @k
            """, conn, tx))
        {
            up.Parameters.AddWithValue("a", NpgsqlTypes.NpgsqlDbType.Jsonb, act.ToJsonString());
            up.Parameters.AddWithValue("p", auth.ProjectId);
            up.Parameters.AddWithValue("k", actor);
            await up.ExecuteNonQueryAsync(ct);
        }
        var notes = new JsonArray();
        await using (var q = new NpgsqlCommand("""
            update owner_notes set delivered_at = now()
            where project_id = @p and actor_key = @k and delivered_at is null
            returning body, created_at
            """, conn, tx))
        {
            q.Parameters.AddWithValue("p", auth.ProjectId);
            q.Parameters.AddWithValue("k", actor);
            await using var r = await q.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct)) notes.Add(new JsonObject { ["body"] = r.GetString(0), ["at"] = r.GetFieldValue<DateTimeOffset>(1).ToString("O") });
        }
        await tx.CommitAsync(ct);
        return Results.Ok(new JsonObject { ["notes"] = notes });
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
