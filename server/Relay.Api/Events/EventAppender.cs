using System.Text.Json.Nodes;
using Npgsql;
using NpgsqlTypes;

namespace Relay.Api.Events;

public sealed record AppendResult(long Seq, bool Duplicate, Guid? EventId);

/// <summary>Olayı event_log'a ve outbox'a aynı işlemde yazar (§07 "olay ve outbox aynı DB işlemi").
/// Çağıran işlemi commit eder; 2xx ancak commit'ten sonra döner.</summary>
public static class EventAppender
{
    public static async Task<AppendResult> AppendAsync(NpgsqlConnection conn, NpgsqlTransaction tx,
        IngestScope scope, EventInput e, CancellationToken ct = default)
    {
        // Hızlı yol: zaten varsa kilit almadan dön. Aynı teslim üç kez gelse de tek satır.
        var existing = await FindAsync(conn, tx, scope, e.SourceEventId, ct);
        if (existing is not null) return existing;

        // Proje satırı kilidi: seq monoton ve commit sırasıyla aynı. İki eşzamanlı aynı teslim
        // kilitte sıraya girer; ikincisi aşağıdaki yeniden kontrolde ilkini görür.
        long lastSeq;
        DateTimeOffset? lastOccurred;
        await using (var cmd = new NpgsqlCommand(
            "select last_seq, last_occurred_at from projects where id = @p and workspace_id = @w for update", conn, tx))
        {
            cmd.Parameters.AddWithValue("p", scope.ProjectId);
            cmd.Parameters.AddWithValue("w", scope.WorkspaceId);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            if (!await r.ReadAsync(ct)) throw new InvalidOperationException("proje yok");
            lastSeq = r.GetInt64(0);
            lastOccurred = r.IsDBNull(1) ? null : r.GetFieldValue<DateTimeOffset>(1);
        }

        existing = await FindAsync(conn, tx, scope, e.SourceEventId, ct);
        if (existing is not null) return existing;

        var seq = lastSeq + 1;
        var late = lastOccurred is { } lo && e.OccurredAt < lo;
        var metadata = EventValidation.CleanMetadata(e.Metadata);
        var id = Guid.NewGuid();

        await using (var cmd = new NpgsqlCommand("""
            insert into event_log (id, workspace_id, project_id, seq, integration_id, schema_version, source,
              source_event_id, type, occurred_at, work_item_id, source_session_id, from_actor_id, to_actor_id,
              causation_id, correlation_id, evidence_ref, late, metadata)
            values (@id, @w, @p, @seq, @i, @sv, @src, @sid, @type, @occ, @wi, @sess, @from, @to, @cause, @corr,
              @ev, @late, @meta)
            """, conn, tx))
        {
            cmd.Parameters.AddWithValue("id", id);
            cmd.Parameters.AddWithValue("w", scope.WorkspaceId);
            cmd.Parameters.AddWithValue("p", scope.ProjectId);
            cmd.Parameters.AddWithValue("seq", seq);
            cmd.Parameters.AddWithValue("i", scope.IntegrationId);
            cmd.Parameters.AddWithValue("sv", e.SchemaVersion);
            cmd.Parameters.AddWithValue("src", e.Source);
            cmd.Parameters.AddWithValue("sid", e.SourceEventId);
            cmd.Parameters.AddWithValue("type", e.Type);
            cmd.Parameters.AddWithValue("occ", e.OccurredAt.ToUniversalTime());
            cmd.Parameters.AddWithValue("wi", (object?)e.WorkItemId ?? DBNull.Value);
            cmd.Parameters.AddWithValue("sess", (object?)e.SourceSessionId ?? DBNull.Value);
            cmd.Parameters.AddWithValue("from", (object?)e.FromActorId ?? DBNull.Value);
            cmd.Parameters.AddWithValue("to", (object?)e.ToActorId ?? DBNull.Value);
            cmd.Parameters.AddWithValue("cause", (object?)e.CausationId ?? DBNull.Value);
            cmd.Parameters.AddWithValue("corr", (object?)e.CorrelationId ?? DBNull.Value);
            cmd.Parameters.AddWithValue("ev", (object?)e.EvidenceRef ?? DBNull.Value);
            cmd.Parameters.AddWithValue("late", late);
            cmd.Parameters.Add(new NpgsqlParameter("meta", NpgsqlDbType.Jsonb) { Value = metadata.ToJsonString() });
            await cmd.ExecuteNonQueryAsync(ct);
        }

        await using (var cmd = new NpgsqlCommand("""
            update projects set last_seq = @seq, last_verified_at = now(),
              last_occurred_at = greatest(coalesce(last_occurred_at, @occ), @occ)
            where id = @p;
            insert into outbox (workspace_id, project_id, seq, kind) values (@w, @p, @seq, 'project');
            select pg_notify('relay_outbox', @p::text);
            """, conn, tx))
        {
            cmd.Parameters.AddWithValue("seq", seq);
            cmd.Parameters.AddWithValue("occ", e.OccurredAt.ToUniversalTime());
            cmd.Parameters.AddWithValue("p", scope.ProjectId);
            cmd.Parameters.AddWithValue("w", scope.WorkspaceId);
            await cmd.ExecuteNonQueryAsync(ct);
        }

        await ApplySideTablesAsync(conn, tx, scope, e, metadata, seq, ct);
        return new AppendResult(seq, false, id);
    }

    static async Task<AppendResult?> FindAsync(NpgsqlConnection conn, NpgsqlTransaction tx, IngestScope s,
        string sourceEventId, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand("""
            select seq, id from event_log
            where workspace_id = @w and integration_id = @i and source_event_id = @sid
            """, conn, tx);
        cmd.Parameters.AddWithValue("w", s.WorkspaceId);
        cmd.Parameters.AddWithValue("i", s.IntegrationId);
        cmd.Parameters.AddWithValue("sid", sourceEventId);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        return await r.ReadAsync(ct) ? new AppendResult(r.GetInt64(0), true, r.GetGuid(1)) : null;
    }

    /// <summary>Karar, demo ve kanıt satırları olayla aynı işlemde açılır; kartın verisi kaybolmaz.</summary>
    static async Task ApplySideTablesAsync(NpgsqlConnection conn, NpgsqlTransaction tx, IngestScope s,
        EventInput e, JsonObject m, long seq, CancellationToken ct)
    {
        string? Str(string k) => m[k]?.GetValueKind() == System.Text.Json.JsonValueKind.String ? m[k]!.GetValue<string>() : m[k]?.ToJsonString();

        if (e.EvidenceRef is { } evRef && Str("evidence_kind") is { } kind && Str("evidence_label") is { } label)
        {
            await using var cmd = new NpgsqlCommand("""
                insert into evidence_links (workspace_id, project_id, ref, kind, label, url)
                values (@w, @p, @ref, @kind, @label, @url)
                on conflict (project_id, ref) do update set label = excluded.label, url = coalesce(excluded.url, evidence_links.url)
                """, conn, tx);
            cmd.Parameters.AddWithValue("w", s.WorkspaceId);
            cmd.Parameters.AddWithValue("p", s.ProjectId);
            cmd.Parameters.AddWithValue("ref", evRef);
            cmd.Parameters.AddWithValue("kind", kind);
            cmd.Parameters.AddWithValue("label", label);
            cmd.Parameters.AddWithValue("url", (object?)SafeUrl(Str("evidence_url")) ?? DBNull.Value);
            await cmd.ExecuteNonQueryAsync(ct);
        }

        switch (e.Type)
        {
            case "owner.decision_requested":
            {
                var options = m["options"] as JsonArray;
                if (options is null || options.Count is < 2 or > 4 || Str("question") is null || Str("recommendation") is null)
                    throw new IngestRejected("karar için question, recommendation ve 2-4 options gerekli");
                await using var cmd = new NpgsqlCommand("""
                    insert into decisions (workspace_id, project_id, source_ref, work_item_id, question, recommendation,
                      impact, pending_step, basis, options, requested_seq)
                    values (@w, @p, @ref, @wi, @q, @rec, @impact, @step, @basis, @opts, @seq)
                    on conflict (project_id, source_ref) do nothing
                    """, conn, tx);
                cmd.Parameters.AddWithValue("w", s.WorkspaceId);
                cmd.Parameters.AddWithValue("p", s.ProjectId);
                cmd.Parameters.AddWithValue("ref", e.SourceEventId);
                cmd.Parameters.AddWithValue("wi", (object?)e.WorkItemId ?? DBNull.Value);
                cmd.Parameters.AddWithValue("q", Str("question")!);
                cmd.Parameters.AddWithValue("rec", Str("recommendation")!);
                cmd.Parameters.AddWithValue("impact", (object?)Str("impact") ?? DBNull.Value);
                cmd.Parameters.AddWithValue("step", (object?)Str("pending_step") ?? DBNull.Value);
                cmd.Parameters.AddWithValue("basis", (object?)Str("basis") ?? DBNull.Value);
                cmd.Parameters.Add(new NpgsqlParameter("opts", NpgsqlDbType.Jsonb) { Value = options.ToJsonString() });
                cmd.Parameters.AddWithValue("seq", seq);
                await cmd.ExecuteNonQueryAsync(ct);
                break;
            }
            case "owner.decision_applied":
            {
                // "Uygulandı" yalnız iş akışının geri bildirimiyle (§03 Karar kartı). Kaydedilmemiş karar uygulanmış sayılmaz.
                if (!Guid.TryParse(Str("decision_id"), out var decisionId)) throw new IngestRejected("decision_id gerekli");
                await using var cmd = new NpgsqlCommand("""
                    update decisions set status = 'applied', applied_at = now(), version = version + 1
                    where id = @d and project_id = @p and status in ('recorded','forwarded')
                    """, conn, tx);
                cmd.Parameters.AddWithValue("d", decisionId);
                cmd.Parameters.AddWithValue("p", s.ProjectId);
                if (await cmd.ExecuteNonQueryAsync(ct) == 0) throw new IngestRejected("karar kaydedilmemiş ya da başka projede");
                break;
            }
            case "demo.ready":
            {
                if (Str("what_changed") is null || Str("test_steps") is null)
                    throw new IngestRejected("demo için what_changed ve test_steps gerekli");
                await using var cmd = new NpgsqlCommand("""
                    insert into demos (workspace_id, project_id, source_ref, work_item_id, what_changed, test_steps, build_ref, pr_ref)
                    values (@w, @p, @ref, @wi, @what, @steps, @build, @pr)
                    on conflict (project_id, source_ref) do nothing
                    """, conn, tx);
                cmd.Parameters.AddWithValue("w", s.WorkspaceId);
                cmd.Parameters.AddWithValue("p", s.ProjectId);
                cmd.Parameters.AddWithValue("ref", e.SourceEventId);
                cmd.Parameters.AddWithValue("wi", (object?)e.WorkItemId ?? DBNull.Value);
                cmd.Parameters.AddWithValue("what", Str("what_changed")!);
                cmd.Parameters.AddWithValue("steps", Str("test_steps")!);
                cmd.Parameters.AddWithValue("build", (object?)Str("build_ref") ?? DBNull.Value);
                cmd.Parameters.AddWithValue("pr", (object?)e.EvidenceRef ?? DBNull.Value);
                await cmd.ExecuteNonQueryAsync(ct);
                break;
            }
        }
    }

    /// <summary>Yalnız https bağlantısı saklanır; javascript:/data: gibi şemalar kanıt olamaz (§09 URL doğrulama).</summary>
    public static string? SafeUrl(string? url) =>
        Uri.TryCreate(url, UriKind.Absolute, out var u) && u.Scheme == Uri.UriSchemeHttps ? u.ToString() : null;
}

public sealed class IngestRejected(string message) : Exception(message);
