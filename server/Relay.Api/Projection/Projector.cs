using System.Text.Json;
using System.Text.Json.Nodes;
using Npgsql;
using NpgsqlTypes;
using Relay.Api.Events;

namespace Relay.Api.Projection;

/// <summary>Outbox'ı işler: projection'ı günceller, sonra canlı sinyal (pg_notify relay_project) yollar.
/// Telefonun açık kalmasına dayanmaz (§08). Hata: retry + backoff + jitter, 8 denemede dead-letter.</summary>
public sealed class Projector(NpgsqlDataSource db, ILogger<Projector> log) : BackgroundService
{
    const int MaxAttempts = 8;
    readonly SemaphoreSlim _wake = new(0);

    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        _ = ListenAsync(ct);
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var worked = await DrainOnceAsync(ct);
                if (!worked) await _wake.WaitAsync(TimeSpan.FromSeconds(1), ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { }
            catch (Exception ex)
            {
                log.LogError(ex, "projector döngüsü");
                await Task.Delay(1000, ct);
            }
        }
    }

    async Task ListenAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                await using var conn = await db.OpenConnectionAsync(ct);
                conn.Notification += (_, _) => _wake.Release();
                await using (var cmd = new NpgsqlCommand("listen relay_outbox", conn)) await cmd.ExecuteNonQueryAsync(ct);
                while (!ct.IsCancellationRequested) await conn.WaitAsync(ct);
            }
            catch (OperationCanceledException) { return; }
            catch (Exception ex)
            {
                // LISTEN koparsa 1 sn'lik yoklama zaten sürer; sinyal kaybı kayıp değil, gecikmedir.
                log.LogWarning(ex, "relay_outbox listen koptu");
                await Task.Delay(2000, ct);
            }
        }
    }

    /// <summary>Testler de çağırır: bekleyen outbox'ı bir tur işler.</summary>
    public async Task<bool> DrainOnceAsync(CancellationToken ct = default)
    {
        await using var conn = await db.OpenConnectionAsync(ct);
        await using var tx = await conn.BeginTransactionAsync(ct);
        var rows = new List<(long Id, Guid Project, string Kind, int Attempts)>();
        await using (var cmd = new NpgsqlCommand("""
            select id, project_id, kind, attempts from outbox
            where done_at is null and dead_at is null and next_attempt_at <= now()
            order by id limit 100 for update skip locked
            """, conn, tx))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct)) rows.Add((r.GetInt64(0), r.GetGuid(1), r.GetString(2), r.GetInt32(3)));
        if (rows.Count == 0) return false;

        foreach (var projectId in rows.Where(x => x.Kind == "project").Select(x => x.Project).Distinct())
        {
            var ids = rows.Where(x => x.Project == projectId && x.Kind == "project").ToList();
            try
            {
                await tx.SaveAsync("proj", ct);
                await ProjectAsync(conn, tx, projectId, ct);
                await tx.ReleaseAsync("proj", ct);
                await MarkAsync(conn, tx, ids.Select(x => x.Id), null, ct);
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                await tx.RollbackAsync("proj", ct);
                log.LogError(ex, "projection hatası {Project}", projectId);
                foreach (var row in ids) await FailAsync(conn, tx, row.Id, row.Attempts, ex.GetType().Name, ct);
            }
        }
        // Diğer türler (decision_forward, notify) köprünün çekmesiyle tamamlanır; burada yalnız kapanır.
        await MarkAsync(conn, tx, rows.Where(x => x.Kind != "project").Select(x => x.Id), null, ct);
        await tx.CommitAsync(ct);
        return true;
    }

    static async Task MarkAsync(NpgsqlConnection conn, NpgsqlTransaction tx, IEnumerable<long> ids, string? _, CancellationToken ct)
    {
        var arr = ids.ToArray();
        if (arr.Length == 0) return;
        await using var cmd = new NpgsqlCommand("update outbox set done_at = now() where id = any(@ids)", conn, tx);
        cmd.Parameters.AddWithValue("ids", arr);
        await cmd.ExecuteNonQueryAsync(ct);
    }

    static async Task FailAsync(NpgsqlConnection conn, NpgsqlTransaction tx, long id, int attempts, string error, CancellationToken ct)
    {
        var next = attempts + 1;
        var delay = TimeSpan.FromSeconds(Math.Pow(2, next)) + TimeSpan.FromMilliseconds(Random.Shared.Next(0, 1000));
        await using var cmd = new NpgsqlCommand("""
            update outbox set attempts = @n, last_error = @e,
              next_attempt_at = now() + @d, dead_at = case when @n >= @max then now() end
            where id = @id
            """, conn, tx);
        cmd.Parameters.AddWithValue("n", next);
        cmd.Parameters.AddWithValue("e", error);
        cmd.Parameters.AddWithValue("d", delay);
        cmd.Parameters.AddWithValue("max", MaxAttempts);
        cmd.Parameters.AddWithValue("id", id);
        await cmd.ExecuteNonQueryAsync(ct);
    }

    /// <summary>high_water_seq'ten sonraki olayları sırayla uygular. Proje başına advisory kilit:
    /// iki worker aynı projeyi aynı anda işlemez.</summary>
    public static async Task ProjectAsync(NpgsqlConnection conn, NpgsqlTransaction tx, Guid projectId, CancellationToken ct)
    {
        await using (var lk = new NpgsqlCommand("select pg_advisory_xact_lock(hashtextextended(@p::text, 0))", conn, tx))
        {
            lk.Parameters.AddWithValue("p", projectId);
            await lk.ExecuteNonQueryAsync(ct);
        }

        Guid workspaceId;
        long hw = 0;
        ProjectState state = new();
        await using (var cmd = new NpgsqlCommand("""
            select p.workspace_id, pp.high_water_seq, pp.state
            from projects p left join project_projection pp on pp.project_id = p.id where p.id = @p
            """, conn, tx))
        {
            cmd.Parameters.AddWithValue("p", projectId);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            if (!await r.ReadAsync(ct)) return;
            workspaceId = r.GetGuid(0);
            if (!r.IsDBNull(1))
            {
                hw = r.GetInt64(1);
                state = JsonSerializer.Deserialize<ProjectState>(r.GetString(2), Json.Options) ?? new();
            }
        }

        var events = new List<StoredEvent>();
        await using (var cmd = new NpgsqlCommand("""
            select seq, type, occurred_at, received_at, work_item_id, source_session_id, from_actor_id, to_actor_id,
                   causation_id, correlation_id, evidence_ref, late, metadata::text
            from event_log where project_id = @p and seq > @hw order by seq
            """, conn, tx))
        {
            cmd.Parameters.AddWithValue("p", projectId);
            cmd.Parameters.AddWithValue("hw", hw);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct)) events.Add(Read(r));
        }
        if (events.Count == 0) return;

        foreach (var e in events) Reducer.Apply(state, e);
        var newHw = events[^1].Seq;

        await using (var cmd = new NpgsqlCommand("""
            insert into project_projection (project_id, workspace_id, high_water_seq, state, updated_at)
            values (@p, @w, @hw, @state, now())
            on conflict (project_id) do update set high_water_seq = excluded.high_water_seq, state = excluded.state, updated_at = now()
            """, conn, tx))
        {
            cmd.Parameters.AddWithValue("p", projectId);
            cmd.Parameters.AddWithValue("w", workspaceId);
            cmd.Parameters.AddWithValue("hw", newHw);
            cmd.Parameters.Add(new NpgsqlParameter("state", NpgsqlDbType.Jsonb) { Value = JsonSerializer.Serialize(state, Json.Options) });
            await cmd.ExecuteNonQueryAsync(ct);
        }

        foreach (var (id, it) in state.WorkItems.Where(kv => kv.Value.LastSeq > hw))
        {
            await using var cmd = new NpgsqlCommand("""
                insert into work_item_projection (workspace_id, project_id, work_item_id, status, holder_actor_id, last_event_seq)
                values (@w, @p, @id, @st, @h, @seq)
                on conflict (project_id, work_item_id) do update set status = excluded.status,
                  holder_actor_id = excluded.holder_actor_id, last_event_seq = excluded.last_event_seq
                """, conn, tx);
            cmd.Parameters.AddWithValue("w", workspaceId);
            cmd.Parameters.AddWithValue("p", projectId);
            cmd.Parameters.AddWithValue("id", id);
            cmd.Parameters.AddWithValue("st", it.Status);
            cmd.Parameters.AddWithValue("h", (object?)it.Holder ?? DBNull.Value);
            cmd.Parameters.AddWithValue("seq", it.LastSeq);
            await cmd.ExecuteNonQueryAsync(ct);
        }

        // Canlı sinyal yalnız "değişti, şu seq'e kadar çek" der; veri cursor fetch ile gelir (§05).
        await using (var cmd = new NpgsqlCommand("select pg_notify('relay_project', @payload)", conn, tx))
        {
            cmd.Parameters.AddWithValue("payload", $"{projectId}:{newHw}");
            await cmd.ExecuteNonQueryAsync(ct);
        }
    }

    public static StoredEvent Read(NpgsqlDataReader r) => new(
        r.GetInt64(0), r.GetString(1), r.GetFieldValue<DateTimeOffset>(2), r.GetFieldValue<DateTimeOffset>(3),
        r.IsDBNull(4) ? null : r.GetString(4), r.IsDBNull(5) ? null : r.GetString(5),
        r.IsDBNull(6) ? null : r.GetString(6), r.IsDBNull(7) ? null : r.GetString(7),
        r.IsDBNull(8) ? null : r.GetString(8), r.IsDBNull(9) ? null : r.GetString(9),
        r.IsDBNull(10) ? null : r.GetString(10), r.GetBoolean(11),
        JsonNode.Parse(r.GetString(12)) as JsonObject ?? new JsonObject());
}
