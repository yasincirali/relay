using System.Security.Claims;
using System.Text.Json;
using System.Text.Json.Nodes;
using Npgsql;
using Relay.Api.Events;
using Relay.Api.Infra;
using Relay.Api.Projection;

namespace Relay.Api.Api;

public static class ReadApi
{
    public static void Map(IEndpointRouteBuilder app)
    {
        var g = app.MapGroup("/v1").RequireAuthorization();
        g.MapGet("/me/projects", MyProjectsAsync);
        g.MapGet("/projects/{id:guid}/snapshot", SnapshotAsync);
        g.MapGet("/projects/{id:guid}/events", EventsAsync);
        g.MapGet("/projects/{id:guid}/stream", StreamAsync);
        g.MapGet("/me/projects/{id:guid}/playback", GetPlaybackAsync);
        g.MapPut("/me/projects/{id:guid}/playback", PutPlaybackAsync);
    }

    static async Task<IResult> MyProjectsAsync(ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        await using var cmd = new NpgsqlCommand("""
            select p.id, p.name, p.slug, p.sprint_label, p.last_verified_at, m.role,
              (select count(*) from decisions d where d.project_id = p.id and d.status = 'open') as open_decisions, p.hidden
            from projects p join memberships m on m.workspace_id = p.workspace_id and m.user_id = @u
            where p.archived_at is null
            order by p.name
            """, conn);
        cmd.Parameters.AddWithValue("u", uid);
        var list = new JsonArray();
        await using var r = await cmd.ExecuteReaderAsync(ct);
        while (await r.ReadAsync(ct))
            list.Add(new JsonObject
            {
                ["id"] = r.GetGuid(0), ["name"] = r.GetString(1), ["slug"] = r.GetString(2),
                ["sprint_label"] = r.IsDBNull(3) ? null : r.GetString(3),
                ["last_verified_at"] = r.IsDBNull(4) ? null : r.GetFieldValue<DateTimeOffset>(4),
                ["role"] = r.GetString(5), ["open_decisions"] = r.GetInt64(6), ["hidden"] = r.GetBoolean(7),
            });
        return Results.Ok(new JsonObject { ["projects"] = list });
    }

    /// <summary>Snapshot = projection durumu + projection'ın gerçekten işlediği high_water_seq (Ek A).
    /// İstemci sonrasını /events?after= ile kapatır.</summary>
    static async Task<IResult> SnapshotAsync(Guid id, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        // Tek tutarlı görüntü: projection, kararlar ve demolar aynı anlık görüntüden.
        await using var tx = await conn.BeginTransactionAsync(System.Data.IsolationLevel.RepeatableRead, ct);
        var access = await Authz.ProjectAsync(conn, uid, id, tx, ct);
        if (access is null) return Results.NotFound();

        var o = new JsonObject { ["role"] = access.Role };
        await using (var cmd = new NpgsqlCommand("""
            select p.name, p.slug, p.sprint_label, p.last_verified_at, coalesce(pp.high_water_seq, 0), coalesce(pp.state::text, '{}')
            from projects p left join project_projection pp on pp.project_id = p.id where p.id = @p
            """, conn, tx))
        {
            cmd.Parameters.AddWithValue("p", id);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            await r.ReadAsync(ct);
            o["project"] = new JsonObject
            {
                ["id"] = id, ["name"] = r.GetString(0), ["slug"] = r.GetString(1),
                ["sprint_label"] = r.IsDBNull(2) ? null : r.GetString(2),
                ["last_verified_at"] = r.IsDBNull(3) ? null : r.GetFieldValue<DateTimeOffset>(3),
            };
            var hw = r.GetInt64(4);
            o["high_water_seq"] = hw;
            o["cursor"] = Cursor.Encode(id, hw);
            o["state"] = JsonNode.Parse(r.GetString(5));
        }

        o["actors"] = await RowsAsync(conn, tx, """
            select actor_key, display_name, role, desk, silhouette, activity, activity_at,
                   (select count(*) from owner_notes n where n.project_id = a.project_id and n.actor_key = a.actor_key and n.delivered_at is null) as pending_notes
            from actors a where project_id = @p order by actor_key
            """, id, ct);
        o["work_items"] = await RowsAsync(conn, tx, """
            select w.id, w.title, w.priority, w.assignee, w.size, w.depends_on, coalesce(wp.status, w.status) as status,
                   wp.holder_actor_id, w.sprint_id
            from work_items w left join work_item_projection wp on wp.project_id = w.project_id and wp.work_item_id = w.id
            where w.project_id = @p order by w.priority, w.id
            """, id, ct);
        o["sprint"] = (await RowsAsync(conn, tx, """
            select s.id, s.label, s.goal, s.starts_on, s.ends_on,
              (select planned from sprint_scope_changes c where c.sprint_id = s.id order by changed_at desc limit 1) as planned,
              (select coalesce(json_agg(json_build_object('changed_at', changed_at, 'planned', planned, 'reason', reason) order by changed_at), '[]')
                 from sprint_scope_changes c where c.sprint_id = s.id) as scope_history
            from sprints s where s.project_id = @p and current_date between s.starts_on and s.ends_on + 7
            order by s.starts_on desc limit 1
            """, id, ct)).FirstOrDefault()?.DeepClone();
        o["decisions"] = await RowsAsync(conn, tx, """
            select id, work_item_id, question, recommendation, impact, pending_step, basis, options, status, version,
                   chosen_option, requested_seq, recorded_at, forwarded_at, applied_at
            from decisions where project_id = @p and (status <> 'applied' or applied_at > now() - interval '7 days')
            order by requested_seq desc
            """, id, ct);
        o["demos"] = await RowsAsync(conn, tx, """
            select id, work_item_id, what_changed, test_steps, build_ref, pr_ref, status, version
            from demos where project_id = @p order by id desc limit 5
            """, id, ct);
        o["evidence"] = await RowsAsync(conn, tx, "select ref, kind, label, url from evidence_links where project_id = @p", id, ct);
        await tx.CommitAsync(ct);
        return Results.Text(o.ToJsonString(), "application/json");
    }

    static async Task<JsonArray> RowsAsync(NpgsqlConnection conn, NpgsqlTransaction tx, string sql, Guid projectId, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand($"select coalesce(json_agg(t), '[]')::text from ({sql}) t", conn, tx);
        cmd.Parameters.AddWithValue("p", projectId);
        return (JsonArray)JsonNode.Parse((string)(await cmd.ExecuteScalarAsync(ct))!)!;
    }

    static async Task<IResult> EventsAsync(Guid id, string? after, int? limit, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        if (Cursor.Decode(id, after) is not { } afterSeq) return Results.BadRequest(new { error = "cursor geçersiz" });
        var take = Math.Clamp(limit ?? 100, 1, 500);
        await using var conn = await db.OpenConnectionAsync(ct);
        if (await Authz.ProjectAsync(conn, uid, id, ct: ct) is null) return Results.NotFound();

        await using var cmd = new NpgsqlCommand("""
            select seq, id, source, type, occurred_at, received_at, work_item_id, source_session_id, from_actor_id,
                   to_actor_id, causation_id, correlation_id, evidence_ref, late, metadata
            from event_log where project_id = @p and seq > @after order by seq limit @n
            """, conn);
        cmd.Parameters.AddWithValue("p", id);
        cmd.Parameters.AddWithValue("after", afterSeq);
        cmd.Parameters.AddWithValue("n", take + 1);
        var list = new JsonArray();
        long last = afterSeq;
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct))
            {
                if (list.Count == take) break;
                last = r.GetInt64(0);
                var meta = JsonNode.Parse(r.GetString(14)) as JsonObject ?? new JsonObject();
                // İç işaretleme alanları istemciye gerekmez.
                foreach (var k in new[] { "evidence_kind", "evidence_label", "evidence_url" }) meta.Remove(k);
                list.Add(new JsonObject
                {
                    ["seq"] = last, ["id"] = r.GetGuid(1), ["source"] = r.GetString(2), ["type"] = r.GetString(3),
                    ["occurred_at"] = r.GetFieldValue<DateTimeOffset>(4), ["received_at"] = r.GetFieldValue<DateTimeOffset>(5),
                    ["work_item_id"] = Str(r, 6), ["source_session_id"] = Str(r, 7), ["from_actor_id"] = Str(r, 8),
                    ["to_actor_id"] = Str(r, 9), ["causation_id"] = Str(r, 10), ["correlation_id"] = Str(r, 11),
                    ["evidence_ref"] = Str(r, 12), ["late"] = r.GetBoolean(13), ["metadata"] = meta,
                });
            }
        return Results.Ok(new JsonObject
        {
            ["events"] = list, ["next_cursor"] = Cursor.Encode(id, last), ["has_more"] = list.Count == take,
        });
    }

    static string? Str(NpgsqlDataReader r, int i) => r.IsDBNull(i) ? null : r.GetString(i);

    /// <summary>SSE: yalnız "değişti" sinyali. Veri cursor fetch ile gelir; sinyal kaybolsa da resume uzlaştırır.</summary>
    static async Task StreamAsync(Guid id, HttpContext ctx, ClaimsPrincipal user, NpgsqlDataSource db, ProjectSignals signals, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) { ctx.Response.StatusCode = 401; return; }
        long hw;
        await using (var conn = await db.OpenConnectionAsync(ct))
        {
            if (await Authz.ProjectAsync(conn, uid, id, ct: ct) is null) { ctx.Response.StatusCode = 404; return; }
            await using var cmd = new NpgsqlCommand("select coalesce((select high_water_seq from project_projection where project_id = @p), 0)", conn);
            cmd.Parameters.AddWithValue("p", id);
            hw = (long)(await cmd.ExecuteScalarAsync(ct))!;
        }

        ctx.Response.Headers.ContentType = "text/event-stream";
        ctx.Response.Headers.CacheControl = "no-cache";
        ctx.Response.Headers["X-Accel-Buffering"] = "no";
        using var sub = signals.Subscribe(id, out var reader);
        await ctx.Response.WriteAsync($"retry: 3000\nevent: signal\ndata: {{\"high_water_seq\":{hw}}}\n\n", ct);
        await ctx.Response.Body.FlushAsync(ct);

        // Uzun açık bağlantı üyelik iptalinden sonra veri taşımasın diye 5 dk'da kapanır; istemci yeniden bağlanır
        // ve üyelik baştan denetlenir.
        using var life = CancellationTokenSource.CreateLinkedTokenSource(ct);
        life.CancelAfter(TimeSpan.FromMinutes(5));
        try
        {
            while (!life.IsCancellationRequested)
            {
                using var beat = CancellationTokenSource.CreateLinkedTokenSource(life.Token);
                beat.CancelAfter(TimeSpan.FromSeconds(15));
                try
                {
                    var seq = await reader.ReadAsync(beat.Token);
                    await ctx.Response.WriteAsync($"event: signal\ndata: {{\"high_water_seq\":{seq}}}\n\n", life.Token);
                }
                catch (OperationCanceledException) when (!life.IsCancellationRequested)
                {
                    await ctx.Response.WriteAsync(": beat\n\n", life.Token);
                }
                await ctx.Response.Body.FlushAsync(life.Token);
            }
        }
        catch (OperationCanceledException) { }
    }

    public sealed record PlaybackBody(string DeviceId, long LastSyncedSeq, long LastViewedSeq);

    static async Task<IResult> GetPlaybackAsync(Guid id, string device_id, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        await using var conn = await db.OpenConnectionAsync(ct);
        if (await Authz.ProjectAsync(conn, uid, id, ct: ct) is null) return Results.NotFound();
        await using var cmd = new NpgsqlCommand(
            "select last_synced_seq, last_viewed_seq from user_project_playback where user_id = @u and project_id = @p and device_id = @d", conn);
        cmd.Parameters.AddWithValue("u", uid);
        cmd.Parameters.AddWithValue("p", id);
        cmd.Parameters.AddWithValue("d", device_id);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        return await r.ReadAsync(ct)
            ? Results.Ok(new { last_synced_seq = r.GetInt64(0), last_viewed_seq = r.GetInt64(1) })
            : Results.Ok(new { last_synced_seq = 0L, last_viewed_seq = 0L });
    }

    /// <summary>İlerleme geri gitmez (greatest); görüldü, alındıyı geçemez. Atlanan olay görülmüş sayılmaz:
    /// istemci yalnız sırayla gösterdiği son seq'i yazar.</summary>
    static async Task<IResult> PutPlaybackAsync(Guid id, PlaybackBody body, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        if (string.IsNullOrWhiteSpace(body.DeviceId) || body.DeviceId.Length > 100 || body.LastViewedSeq > body.LastSyncedSeq || body.LastViewedSeq < 0)
            return Results.BadRequest();
        await using var conn = await db.OpenConnectionAsync(ct);
        var access = await Authz.ProjectAsync(conn, uid, id, ct: ct);
        if (access is null) return Results.NotFound();
        await using var cmd = new NpgsqlCommand("""
            insert into user_project_playback (user_id, workspace_id, project_id, device_id, last_synced_seq, last_viewed_seq)
            values (@u, @w, @p, @d, least(@s, (select last_seq from projects where id = @p)), least(@v, @s, (select last_seq from projects where id = @p)))
            on conflict (user_id, project_id, device_id) do update set
              last_synced_seq = greatest(user_project_playback.last_synced_seq, excluded.last_synced_seq),
              last_viewed_seq = greatest(user_project_playback.last_viewed_seq, excluded.last_viewed_seq),
              updated_at = now()
            returning last_synced_seq, last_viewed_seq
            """, conn);
        cmd.Parameters.AddWithValue("u", uid);
        cmd.Parameters.AddWithValue("w", access.WorkspaceId);
        cmd.Parameters.AddWithValue("p", id);
        cmd.Parameters.AddWithValue("d", body.DeviceId);
        cmd.Parameters.AddWithValue("s", body.LastSyncedSeq);
        cmd.Parameters.AddWithValue("v", body.LastViewedSeq);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        await r.ReadAsync(ct);
        return Results.Ok(new { last_synced_seq = r.GetInt64(0), last_viewed_seq = r.GetInt64(1) });
    }
}
