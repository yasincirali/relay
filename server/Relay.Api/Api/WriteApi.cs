using System.Security.Claims;
using System.Text.Json;
using System.Text.Json.Nodes;
using Npgsql;
using NpgsqlTypes;
using Relay.Api.Events;
using Relay.Api.Infra;

namespace Relay.Api.Api;

/// <summary>Karar ve demo yanıtları (§07 Uçlar, Ek A Karar uygulama).</summary>
public static class WriteApi
{
    public static void Map(IEndpointRouteBuilder app)
    {
        var g = app.MapGroup("/v1").RequireAuthorization();
        g.MapPost("/decisions/{id:guid}/responses", DecisionResponseAsync);
        g.MapPost("/demos/{id:guid}/responses", DemoResponseAsync);
    }

    public sealed record DecisionResponseBody(string OptionId, int ExpectedVersion);
    public sealed record DemoResponseBody(string Action, int ExpectedVersion);

    /// <summary>Idempotency-Key + expected_version. Aynı anahtar ikinci kez gelirse ilk yanıt aynen döner ve audit
    /// tekrarlanmaz; eşzamanlı eski sürüme 409. Kayıt ≠ iletim ≠ uygulama: burası yalnız "kaydedildi" yapar.</summary>
    static async Task<IResult> DecisionResponseAsync(Guid id, DecisionResponseBody body, HttpRequest req, ClaimsPrincipal user,
        NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        var key = req.Headers["Idempotency-Key"].ToString();
        if (key.Length is < 8 or > 100) return Results.BadRequest(new { error = "Idempotency-Key gerekli" });

        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);

        Guid projectId;
        string status, sourceRef;
        string? workItem, chosen;
        int version;
        JsonArray options;
        await using (var cmd = new NpgsqlCommand("""
            select project_id, status, version, options::text, source_ref, work_item_id, chosen_option
            from decisions where id = @d for update
            """, conn, tx))
        {
            cmd.Parameters.AddWithValue("d", id);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            if (!await r.ReadAsync(ct)) return Results.NotFound();
            projectId = r.GetGuid(0); status = r.GetString(1); version = r.GetInt32(2);
            options = (JsonArray)JsonNode.Parse(r.GetString(3))!; sourceRef = r.GetString(4);
            workItem = r.IsDBNull(5) ? null : r.GetString(5); chosen = r.IsDBNull(6) ? null : r.GetString(6);
        }

        var access = await Authz.ProjectAsync(conn, uid, projectId, tx, ct);
        if (access is null) return Results.NotFound();

        await using (var cmd = new NpgsqlCommand("""
            select response_status, response_body::text from decision_responses
            where decision_id = @d and user_id = @u and idempotency_key = @k
            """, conn, tx))
        {
            cmd.Parameters.AddWithValue("d", id);
            cmd.Parameters.AddWithValue("u", uid);
            cmd.Parameters.AddWithValue("k", key);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            if (await r.ReadAsync(ct)) return Results.Text(r.GetString(1), "application/json", statusCode: r.GetInt32(0));
        }

        // Karar yalnız iş sahibinin. Yetkisiz seçim UI'da gizli, API'de de reddedilir.
        if (access.Role != "owner") return Results.Forbid();
        if (!options.Any(o => o?["id"]?.ToString() == body.OptionId)) return Results.BadRequest(new { error = "seçenek yok" });

        int code;
        JsonObject resp;
        if (status != "open" || version != body.ExpectedVersion)
        {
            code = 409;
            resp = new JsonObject { ["error"] = "karar değişti", ["status"] = status, ["version"] = version, ["chosen_option"] = chosen };
        }
        else
        {
            await using (var cmd = new NpgsqlCommand("""
                update decisions set status = 'recorded', version = version + 1, chosen_option = @o, chosen_by = @u, recorded_at = now()
                where id = @d
                """, conn, tx))
            {
                cmd.Parameters.AddWithValue("o", body.OptionId);
                cmd.Parameters.AddWithValue("u", uid);
                cmd.Parameters.AddWithValue("d", id);
                await cmd.ExecuteNonQueryAsync(ct);
            }
            var scope = new IngestScope(access.WorkspaceId, projectId, await RelayIntegrationAsync(conn, tx, access.WorkspaceId, ct));
            var ev = new EventInput(1, "relay", $"decision:{id}:recorded", "owner.decision_recorded", DateTimeOffset.UtcNow,
                WorkItemId: workItem, FromActorId: "owner", CausationId: sourceRef,
                Metadata: new JsonObject { ["decision_id"] = id.ToString(), ["option_id"] = body.OptionId });
            var res = await EventAppender.AppendAsync(conn, tx, scope, ev, ct);
            await using (var cmd = new NpgsqlCommand(
                "insert into outbox (workspace_id, project_id, seq, kind, payload) values (@w, @p, @s, 'decision_forward', @pl)", conn, tx))
            {
                cmd.Parameters.AddWithValue("w", access.WorkspaceId);
                cmd.Parameters.AddWithValue("p", projectId);
                cmd.Parameters.AddWithValue("s", res.Seq);
                cmd.Parameters.Add(new NpgsqlParameter("pl", NpgsqlDbType.Jsonb) { Value = new JsonObject { ["decision_id"] = id.ToString() }.ToJsonString() });
                await cmd.ExecuteNonQueryAsync(ct);
            }
            code = 200;
            resp = new JsonObject { ["status"] = "recorded", ["version"] = version + 1, ["chosen_option"] = body.OptionId, ["seq"] = res.Seq };
        }

        await using (var cmd = new NpgsqlCommand("""
            insert into decision_responses (decision_id, user_id, idempotency_key, option_id, response_status, response_body)
            values (@d, @u, @k, @o, @c, @b)
            """, conn, tx))
        {
            cmd.Parameters.AddWithValue("d", id);
            cmd.Parameters.AddWithValue("u", uid);
            cmd.Parameters.AddWithValue("k", key);
            cmd.Parameters.AddWithValue("o", body.OptionId);
            cmd.Parameters.AddWithValue("c", code);
            cmd.Parameters.Add(new NpgsqlParameter("b", NpgsqlDbType.Jsonb) { Value = resp.ToJsonString() });
            await cmd.ExecuteNonQueryAsync(ct);
        }
        await tx.CommitAsync(ct);
        return Results.Text(resp.ToJsonString(), "application/json", statusCode: code);
    }

    /// <summary>Demo kabulü iş durumunu değiştirir; hiçbir aşamada yayın tetiklemez (Ek A).</summary>
    static async Task<IResult> DemoResponseAsync(Guid id, DemoResponseBody body, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct)
    {
        if (Authz.UserId(user) is not { } uid) return Results.Unauthorized();
        var type = body.Action switch { "accept" => "demo.accepted", "revise" => "demo.revision_requested", _ => null };
        if (type is null) return Results.BadRequest();

        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);
        Guid projectId;
        string status;
        int version;
        string? workItem;
        await using (var cmd = new NpgsqlCommand("select project_id, status, version, work_item_id from demos where id = @d for update", conn, tx))
        {
            cmd.Parameters.AddWithValue("d", id);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            if (!await r.ReadAsync(ct)) return Results.NotFound();
            projectId = r.GetGuid(0); status = r.GetString(1); version = r.GetInt32(2);
            workItem = r.IsDBNull(3) ? null : r.GetString(3);
        }
        var access = await Authz.ProjectAsync(conn, uid, projectId, tx, ct);
        if (access is null) return Results.NotFound();
        if (access.Role == "viewer") return Results.Forbid();
        if (status != "ready" || version != body.ExpectedVersion) return Results.Conflict(new { status, version });

        await using (var cmd = new NpgsqlCommand("""
            update demos set status = @s, version = version + 1, decided_by = @u, decided_at = now() where id = @d
            """, conn, tx))
        {
            cmd.Parameters.AddWithValue("s", body.Action == "accept" ? "accepted" : "revision_requested");
            cmd.Parameters.AddWithValue("u", uid);
            cmd.Parameters.AddWithValue("d", id);
            await cmd.ExecuteNonQueryAsync(ct);
        }
        var scope = new IngestScope(access.WorkspaceId, projectId, await RelayIntegrationAsync(conn, tx, access.WorkspaceId, ct));
        await EventAppender.AppendAsync(conn, tx, scope, new EventInput(1, "relay", $"demo:{id}:{body.Action}", type,
            DateTimeOffset.UtcNow, WorkItemId: workItem, FromActorId: "owner",
            Metadata: new JsonObject { ["demo_id"] = id.ToString() }), ct);
        await tx.CommitAsync(ct);
        return Results.Ok(new { status = body.Action == "accept" ? "accepted" : "revision_requested", version = version + 1 });
    }

    public static async Task<Guid> RelayIntegrationAsync(NpgsqlConnection conn, NpgsqlTransaction tx, Guid workspaceId, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand("""
            insert into integrations (workspace_id, kind, external_id) values (@w, 'relay', 'relay')
            on conflict (workspace_id, kind, external_id) do update set external_id = excluded.external_id
            returning id
            """, conn, tx);
        cmd.Parameters.AddWithValue("w", workspaceId);
        return (Guid)(await cmd.ExecuteScalarAsync(ct))!;
    }
}
