using System.Security.Claims;
using System.Text.Json;
using System.Text.Json.Nodes;
using Npgsql;
using Relay.Api.Infra;
using Relay.Api.Notify;

namespace Relay.Api.Api;

/// <summary>
/// P2 bildirim tercihleri ve P3 işletim uçları: kaynak listesi/iptali (izolasyon, erişim iptali) ve
/// başarısız aktarımı yeniden işleme (§09). Yazan uçlar yalnız sahip; okuma her üye.
/// </summary>
public static class OpsApi
{
    public static void Map(IEndpointRouteBuilder app)
    {
        app.MapGet("/v1/push/config", (Notifier n) => Results.Ok(new { web_push = n.Push is not null, vapid_public_key = n.Push?.PublicKey }));
        var g = app.MapGroup("/v1").RequireAuthorization();
        g.MapGet("/me/projects/{id:guid}/notifications", GetNotificationsAsync);
        g.MapPut("/me/projects/{id:guid}/notifications", PutNotificationsAsync);
        g.MapDelete("/me/projects/{id:guid}/notifications", DeleteNotificationsAsync);
        g.MapGet("/projects/{id:guid}/sources", SourcesAsync);
        g.MapPut("/projects/{id:guid}/visibility", VisibilityAsync);
        g.MapDelete("/projects/{id:guid}", ArchiveAsync);
        g.MapGet("/projects/{id:guid}/clients", ClientsAsync);
        g.MapPost("/projects/{id:guid}/clients/{client:guid}/approve", (Guid id, Guid client, ClaimsPrincipal u, NpgsqlDataSource db, CancellationToken ct) => ClientActionAsync(id, client, true, u, db, ct));
        g.MapPost("/projects/{id:guid}/clients/{client:guid}/revoke", (Guid id, Guid client, ClaimsPrincipal u, NpgsqlDataSource db, CancellationToken ct) => ClientActionAsync(id, client, false, u, db, ct));
        g.MapPost("/projects/{id:guid}/actors/{actor}/notes", NoteAsync);
        g.MapPost("/projects/{id:guid}/workspace-bridge-token", WorkspaceTokenAsync);
        g.MapPost("/projects/{id:guid}/sources/{integration:guid}/revoke", RevokeSourceAsync);
        g.MapGet("/projects/{id:guid}/dead-letters", DeadLettersAsync);
        g.MapPost("/projects/{id:guid}/dead-letters/requeue", RequeueAsync);
    }

    public sealed record PushKeys(string P256dh, string Auth);
    public sealed record PushSub(string Endpoint, PushKeys Keys);
    public sealed record NotificationPrefs(
        string DeviceId, string Platform, bool Enabled, bool Decisions = true, bool Demos = true, bool Failures = false,
        string? QuietStart = null, string? QuietEnd = null, string TimeZone = "Europe/Istanbul", bool HideDetails = true,
        PushSub? Subscription = null);

    static async Task<IResult> GetNotificationsAsync(Guid id, string device_id, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        if (await Authz.ProjectAsync(conn, uid, id, null, ct) is null) return Results.NotFound();
        await using var cmd = new NpgsqlCommand("""
            select enabled, notify_decisions, notify_demos, notify_failures, quiet_start, quiet_end, time_zone, hide_details,
                   push_token is not null, last_error
            from device_subscriptions where user_id = @u and project_id = @p and device_id = @d
            """, conn);
        cmd.Parameters.AddWithValue("u", uid);
        cmd.Parameters.AddWithValue("p", id);
        cmd.Parameters.AddWithValue("d", device_id);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        // Kayıt yoksa varsayılan: kapalı, açılınca yalnız karar + demo (§08).
        if (!await r.ReadAsync(ct))
            return Results.Ok(new { enabled = false, decisions = true, demos = true, failures = false, quiet_start = (string?)null,
                quiet_end = (string?)null, time_zone = "Europe/Istanbul", hide_details = true, subscribed = false, last_error = (string?)null });
        string? T(int i) => r.IsDBNull(i) ? null : TimeOnly.FromTimeSpan(r.GetTimeSpan(i)).ToString("HH:mm");
        return Results.Ok(new
        {
            enabled = r.GetBoolean(0), decisions = r.GetBoolean(1), demos = r.GetBoolean(2), failures = r.GetBoolean(3),
            quiet_start = T(4), quiet_end = T(5), time_zone = r.GetString(6), hide_details = r.GetBoolean(7),
            subscribed = r.GetBoolean(8), last_error = r.IsDBNull(9) ? null : r.GetString(9),
        });
    }

    static async Task<IResult> PutNotificationsAsync(Guid id, NotificationPrefs body, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        if (body.DeviceId is not { Length: > 0 and <= 100 }) return Results.BadRequest(new { error = "device_id" });
        if (body.Platform is not ("web" or "ios" or "android")) return Results.BadRequest(new { error = "platform" });
        if (!TimeZoneInfo.TryFindSystemTimeZoneById(body.TimeZone, out _)) return Results.BadRequest(new { error = "time_zone" });
        TimeOnly? Parse(string? s) => s is null ? null : TimeOnly.TryParseExact(s, "HH:mm", out var t) ? t : throw new FormatException();
        TimeOnly? qs, qe;
        try { (qs, qe) = (Parse(body.QuietStart), Parse(body.QuietEnd)); }
        catch (FormatException) { return Results.BadRequest(new { error = "sessiz saat HH:mm" }); }

        string? token = null;
        if (body.Subscription is { } s)
        {
            // İstemcinin verdiği adrese yalnız bilinen push servisleriyse istek atılır (SSRF, §09).
            if (!WebPush.EndpointAllowed(s.Endpoint) || s.Endpoint.Length > 800) return Results.BadRequest(new { error = "push adresi" });
            try
            {
                if (B64.Decode(s.Keys.P256dh).Length != 65 || B64.Decode(s.Keys.Auth).Length != 16) throw new FormatException();
            }
            catch (FormatException) { return Results.BadRequest(new { error = "push anahtarı" }); }
            token = JsonSerializer.Serialize(new { endpoint = s.Endpoint, p256dh = s.Keys.P256dh, auth = s.Keys.Auth });
        }

        await using var conn = await db.OpenConnectionAsync(ct);
        var access = await Authz.ProjectAsync(conn, uid, id, null, ct);
        if (access is null) return Results.NotFound();
        await using var cmd = new NpgsqlCommand("""
            insert into device_subscriptions (user_id, workspace_id, project_id, device_id, platform, push_token, enabled,
              notify_decisions, notify_demos, notify_failures, quiet_start, quiet_end, time_zone, hide_details)
            values (@u, @w, @p, @d, @pl, @tok, @en, @dec, @dem, @fail, @qs, @qe, @tz, @hide)
            on conflict (user_id, project_id, device_id) do update set
              platform = excluded.platform, push_token = coalesce(excluded.push_token, device_subscriptions.push_token),
              enabled = excluded.enabled, notify_decisions = excluded.notify_decisions, notify_demos = excluded.notify_demos,
              notify_failures = excluded.notify_failures, quiet_start = excluded.quiet_start, quiet_end = excluded.quiet_end,
              time_zone = excluded.time_zone, hide_details = excluded.hide_details, last_error = null, updated_at = now()
            """, conn);
        cmd.Parameters.AddWithValue("u", uid);
        cmd.Parameters.AddWithValue("w", access.WorkspaceId);
        cmd.Parameters.AddWithValue("p", id);
        cmd.Parameters.AddWithValue("d", body.DeviceId);
        cmd.Parameters.AddWithValue("pl", body.Platform);
        cmd.Parameters.AddWithValue("tok", (object?)token ?? DBNull.Value);
        cmd.Parameters.AddWithValue("en", body.Enabled);
        cmd.Parameters.AddWithValue("dec", body.Decisions);
        cmd.Parameters.AddWithValue("dem", body.Demos);
        cmd.Parameters.AddWithValue("fail", body.Failures);
        cmd.Parameters.AddWithValue("qs", (object?)qs?.ToTimeSpan() ?? DBNull.Value);
        cmd.Parameters.AddWithValue("qe", (object?)qe?.ToTimeSpan() ?? DBNull.Value);
        cmd.Parameters.AddWithValue("tz", body.TimeZone);
        cmd.Parameters.AddWithValue("hide", body.HideDetails);
        await cmd.ExecuteNonQueryAsync(ct);
        return Results.Ok(new { ok = true });
    }

    static async Task<IResult> DeleteNotificationsAsync(Guid id, string device_id, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        if (await Authz.ProjectAsync(conn, uid, id, null, ct) is null) return Results.NotFound();
        await using var cmd = new NpgsqlCommand("delete from device_subscriptions where user_id = @u and project_id = @p and device_id = @d", conn);
        cmd.Parameters.AddWithValue("u", uid);
        cmd.Parameters.AddWithValue("p", id);
        cmd.Parameters.AddWithValue("d", device_id);
        await cmd.ExecuteNonQueryAsync(ct);
        return Results.NoContent();
    }

    static async Task<IResult> SourcesAsync(Guid id, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        var access = await Authz.ProjectAsync(conn, uid, id, null, ct);
        if (access is null) return Results.NotFound();
        // Projeye bağlı kaynaklar + çalışma alanı düzeyindeki iç kaynaklar (Relay, Apple). Başka projenin köprüsü görünmez.
        await using var cmd = new NpgsqlCommand("""
            select i.id, i.kind, i.external_id, i.status, i.revoked_at,
                   (select max(e.received_at) from event_log e where e.project_id = @p and e.integration_id = i.id)
            from integrations i
            where i.workspace_id = @w and (i.kind in ('relay','apple')
               or exists (select 1 from project_sources ps where ps.integration_id = i.id and ps.project_id = @p))
            order by i.kind, i.created_at
            """, conn);
        cmd.Parameters.AddWithValue("w", access.WorkspaceId);
        cmd.Parameters.AddWithValue("p", id);
        var list = new JsonArray();
        await using var r = await cmd.ExecuteReaderAsync(ct);
        while (await r.ReadAsync(ct))
            list.Add(new JsonObject
            {
                ["id"] = r.GetGuid(0).ToString(), ["kind"] = r.GetString(1), ["name"] = r.GetString(2), ["status"] = r.GetString(3),
                ["revoked_at"] = r.IsDBNull(4) ? null : r.GetFieldValue<DateTimeOffset>(4).ToString("O"),
                ["last_event_at"] = r.IsDBNull(5) ? null : r.GetFieldValue<DateTimeOffset>(5).ToString("O"),
                ["revocable"] = r.GetString(1) != "relay" && access.Role == "owner",
            });
        return Results.Ok(new JsonObject { ["sources"] = list, ["can_manage"] = access.Role == "owner" });
    }

    public sealed record Visibility(bool Hidden);

    /// <summary>Pano'da göster/gizle (2026-12-04, akış A). Yalnız sahip; olay alımı sürer, yalnız görünüm.</summary>
    static async Task<IResult> VisibilityAsync(Guid id, Visibility body, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        var access = await Authz.ProjectAsync(conn, uid, id, ct: ct);
        if (access is null) return Results.NotFound();
        if (access.Role != "owner") return Results.Forbid();
        await using var cmd = new NpgsqlCommand("update projects set hidden = @h where id = @p", conn);
        cmd.Parameters.AddWithValue("h", body.Hidden);
        cmd.Parameters.AddWithValue("p", id);
        await cmd.ExecuteNonQueryAsync(ct);
        return Results.NoContent();
    }

    /// <summary>Çalışma alanının yapay zekâ istemcileri (bekleyen + onaylı), yalnız sahip. İstemci kimliği dönmez.</summary>
    static async Task<IResult> ClientsAsync(Guid id, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        var access = await Authz.ProjectAsync(conn, uid, id, ct: ct);
        if (access is null) return Results.NotFound();
        if (access.Role != "owner") return Results.Forbid();
        await using var cmd = new NpgsqlCommand("""
            select c.id, c.label, c.last_repo, c.status, c.first_seen, c.last_seen from bridge_clients c
            join projects p on p.workspace_id = c.workspace_id and p.id = @p
            where c.status in ('pending','approved') order by c.status desc, c.last_seen desc
            """, conn);
        cmd.Parameters.AddWithValue("p", id);
        var list = new JsonArray();
        await using var r = await cmd.ExecuteReaderAsync(ct);
        while (await r.ReadAsync(ct))
            list.Add(new JsonObject
            {
                ["id"] = r.GetGuid(0), ["label"] = r.GetString(1), ["repo"] = r.IsDBNull(2) ? null : r.GetString(2),
                ["status"] = r.GetString(3), ["first_seen"] = r.GetFieldValue<DateTimeOffset>(4), ["last_seen"] = r.GetFieldValue<DateTimeOffset>(5),
            });
        return Results.Ok(new JsonObject { ["clients"] = list });
    }

    static async Task<IResult> ClientActionAsync(Guid id, Guid client, bool approve, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        var access = await Authz.ProjectAsync(conn, uid, id, ct: ct);
        if (access is null) return Results.NotFound();
        if (access.Role != "owner") return Results.Forbid();
        var ok = approve
            ? await Ingest.Bridge.ApproveClientAsync(conn, access.WorkspaceId, client, ct)
            : await Ingest.Bridge.RevokeClientAsync(conn, access.WorkspaceId, client, ct);
        return ok ? Results.NoContent() : Results.NotFound();
    }

    public sealed record NoteBody(string Body);

    /// <summary>Sahibin thread'e notu (2026-12-04): kuyruğa girer, köprü thread'in bir sonraki adımında alır.
    /// Yalnız sahip; thread'i yarıda kesmez, sıradaki araç çağrısından önce ulaşır.</summary>
    static async Task<IResult> NoteAsync(Guid id, string actor, NoteBody body, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        var text = body.Body?.Trim() ?? "";
        if (text.Length is 0 or > 1000) return Results.BadRequest(new { error = "1-1000 karakter" });
        await using var conn = await db.OpenConnectionAsync(ct);
        var access = await Authz.ProjectAsync(conn, uid, id, ct: ct);
        if (access is null) return Results.NotFound();
        if (access.Role != "owner") return Results.Forbid();
        await using var cmd = new NpgsqlCommand("""
            insert into owner_notes(project_id, actor_key, body, created_by)
            select @p, @k, @b, @u where exists (select 1 from actors where project_id = @p and actor_key = @k and role = 'agent')
            """, conn);
        cmd.Parameters.AddWithValue("p", id);
        cmd.Parameters.AddWithValue("k", actor);
        cmd.Parameters.AddWithValue("b", text);
        cmd.Parameters.AddWithValue("u", uid);
        return await cmd.ExecuteNonQueryAsync(ct) == 1 ? Results.NoContent() : Results.NotFound();
    }

    /// <summary>Repoyu Relay'den kaldırır (yalnız sahip): proje arşivlenir, kaynakları durur, geçmiş silinmez.</summary>
    static async Task<IResult> ArchiveAsync(Guid id, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        var access = await Authz.ProjectAsync(conn, uid, id, ct: ct);
        if (access is null) return Results.NotFound();
        if (access.Role != "owner") return Results.Forbid();
        await using var cmd = new NpgsqlCommand("""
            update projects set archived_at = now(), hidden = true where id = @p;
            update project_sources set status = 'removed' where project_id = @p;
            """, conn);
        cmd.Parameters.AddWithValue("p", id);
        await cmd.ExecuteNonQueryAsync(ct);
        return Results.NoContent();
    }

    /// <summary>Projenin çalışma alanı için tek köprü token'ı üretir/yeniler (yalnız sahip). Token yalnız bu yanıtta görünür.</summary>
    static async Task<IResult> WorkspaceTokenAsync(Guid id, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        var access = await Authz.ProjectAsync(conn, uid, id, ct: ct);
        if (access is null) return Results.NotFound();
        if (access.Role != "owner") return Results.Forbid();
        return Results.Ok(new { token = await Ingest.Bridge.RotateWorkspaceTokenAsync(conn, access.WorkspaceId, ct) });
    }

    static async Task<IResult> RevokeSourceAsync(Guid id, Guid integration, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);
        var access = await Authz.ProjectAsync(conn, uid, id, tx, ct);
        if (access is null) return Results.NotFound();
        if (access.Role != "owner") return Results.Forbid();
        // İptal geri alınmaz: yeni token/kurulum gerekir. Geçmiş olaylar kalır (olay düzenlenmez), yeni ingest durur.
        await using var cmd = new NpgsqlCommand("""
            with i as (
              update integrations set status = 'revoked', revoked_at = coalesce(revoked_at, now())
              where id = @i and workspace_id = @w and kind <> 'relay'
                and (kind = 'apple' or exists (select 1 from project_sources ps where ps.integration_id = @i and ps.project_id = @p))
              returning id)
            update project_sources set status = 'removed' where integration_id in (select id from i)
            returning 1
            """, conn, tx);
        cmd.Parameters.AddWithValue("i", integration);
        cmd.Parameters.AddWithValue("w", access.WorkspaceId);
        cmd.Parameters.AddWithValue("p", id);
        await cmd.ExecuteNonQueryAsync(ct);
        await using (var chk = new NpgsqlCommand("select status from integrations where id = @i and workspace_id = @w", conn, tx))
        {
            chk.Parameters.AddWithValue("i", integration);
            chk.Parameters.AddWithValue("w", access.WorkspaceId);
            if (await chk.ExecuteScalarAsync(ct) as string != "revoked") return Results.NotFound();
        }
        await tx.CommitAsync(ct);
        return Results.Ok(new { status = "revoked" });
    }

    static async Task<IResult> DeadLettersAsync(Guid id, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        if (await Authz.ProjectAsync(conn, uid, id, null, ct) is null) return Results.NotFound();
        await using var c2 = new NpgsqlCommand("""
            select count(*) filter (where dead_at is not null), max(dead_at),
                   (array_agg(last_error order by dead_at desc) filter (where dead_at is not null))[1],
                   extract(epoch from now() - min(created_at) filter (where done_at is null and dead_at is null))::bigint
            from outbox where project_id = @p
            """, conn);
        c2.Parameters.AddWithValue("p", id);
        await using var r2 = await c2.ExecuteReaderAsync(ct);
        await r2.ReadAsync(ct);
        return Results.Ok(new
        {
            dead = r2.GetInt64(0),
            last_dead_at = r2.IsDBNull(1) ? null : r2.GetFieldValue<DateTimeOffset>(1).ToString("O"),
            last_error = r2.IsDBNull(2) ? null : r2.GetString(2),
            oldest_pending_seconds = r2.IsDBNull(3) ? (long?)null : r2.GetInt64(3),
        });
    }

    static async Task<IResult> RequeueAsync(Guid id, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        var access = await Authz.ProjectAsync(conn, uid, id, null, ct);
        if (access is null) return Results.NotFound();
        if (access.Role != "owner") return Results.Forbid();
        var n = await Ops.RequeueDeadAsync(conn, id, ct);
        return Results.Ok(new { requeued = n });
    }
}

public static class Ops
{
    /// <summary>Kontrollü yeniden oynatma (§09): ölü outbox kaydı sıfırlanır; projection idempotent olduğundan
    /// zaten işlenmiş olay ikinci kez görünmez (high_water ilerisi uygulanır).</summary>
    public static async Task<int> RequeueDeadAsync(NpgsqlConnection conn, Guid? projectId, CancellationToken ct = default)
    {
        await using var cmd = new NpgsqlCommand("""
            with r as (
              update outbox set dead_at = null, attempts = 0, next_attempt_at = now(), last_error = null
              where dead_at is not null and done_at is null and (@p::uuid is null or project_id = @p)
              returning 1)
            select count(*) from r
            """, conn);
        cmd.Parameters.Add(new NpgsqlParameter("p", NpgsqlTypes.NpgsqlDbType.Uuid) { Value = (object?)projectId ?? DBNull.Value });
        var n = Convert.ToInt32(await cmd.ExecuteScalarAsync(ct));
        await using (var nt = new NpgsqlCommand("select pg_notify('relay_outbox', 'requeue')", conn)) await nt.ExecuteNonQueryAsync(ct);
        return n;
    }
}
