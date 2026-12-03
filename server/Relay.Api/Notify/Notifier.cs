using System.Net;
using System.Text.Json;
using Npgsql;

namespace Relay.Api.Notify;

/// <summary>
/// Opt-in bildirim (§08, P2). Varsayılan yalnız karar ve demo; CI hatası isteğe bağlı. Bir turda biriken
/// olaylar abone başına tek bildirimde birleşir; sessiz saatte gönderilmez (uygulama açılınca catch-up gösterir).
/// Kilit ekranında PR/başlık varsayılan gizli. Otomatik onay yok: bildirim yalnız kartı açar.
/// </summary>
public sealed class Notifier(NpgsqlDataSource db, IHttpClientFactory http, IConfiguration cfg, ILogger<Notifier> log) : BackgroundService
{
    public WebPush? Push { get; } = cfg["Relay:Push:VapidPublicKey"] is { Length: > 0 } pub && cfg["Relay:Push:VapidPrivateKey"] is { Length: > 0 } priv
        ? new WebPush(pub, priv, cfg["Relay:Push:Subject"] ?? throw new InvalidOperationException("Relay:Push:Subject gerekli (mailto: ya da https:)"))
        : null;

    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        if (Push is null) { log.LogInformation("Web Push kapalı: VAPID anahtarı yok"); return; }
        while (!ct.IsCancellationRequested)
        {
            try { await RunOnceAsync(DateTimeOffset.UtcNow, ct); }
            catch (Exception ex) when (ex is not OperationCanceledException) { log.LogError(ex, "bildirim turu"); }
            await Task.Delay(TimeSpan.FromSeconds(3), ct);
        }
    }

    sealed record Pending(long Seq, string Type, bool Failure, Guid? DecisionId, string? Question);
    sealed record Sub(Guid Id, Guid UserId, string Token, bool Decisions, bool Demos, bool Failures,
        TimeOnly? QuietStart, TimeOnly? QuietEnd, string TimeZone, bool HideDetails);

    /// <summary>Testler de çağırır. Gönderilen bildirim sayısını döner.</summary>
    public async Task<int> RunOnceAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        if (Push is null) return 0;
        var sent = 0;
        await using var conn = await db.OpenConnectionAsync(ct);
        var projects = new List<(Guid Id, string Name, long LastSeq)>();
        await using (var cmd = new NpgsqlCommand("""
            select distinct p.id, p.name, p.last_seq from projects p
            join device_subscriptions s on s.project_id = p.id and s.enabled and s.push_token is not null
            """, conn))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct)) projects.Add((r.GetGuid(0), r.GetString(1), r.GetInt64(2)));

        foreach (var (projectId, name, lastSeq) in projects)
        {
            await using var tx = await conn.BeginTransactionAsync(ct);
            long? cursor;
            await using (var cmd = new NpgsqlCommand("select last_seq from notify_cursor where project_id = @p for update", conn, tx))
            {
                cmd.Parameters.AddWithValue("p", projectId);
                cursor = (long?)await cmd.ExecuteScalarAsync(ct);
            }
            if (cursor is null)
            {
                // İlk abonelikte geçmiş olaylar bildirilmez; bildirim bundan sonrası içindir.
                await SetCursorAsync(conn, tx, projectId, lastSeq, ct);
                await tx.CommitAsync(ct);
                continue;
            }

            var pending = new List<Pending>();
            await using (var cmd = new NpgsqlCommand("""
                select e.seq, e.type, coalesce(e.metadata->>'conclusion', '') <> 'success', d.id, d.question
                from event_log e
                left join decisions d on d.project_id = e.project_id and d.requested_seq = e.seq
                where e.project_id = @p and e.seq > @c
                  and e.type in ('owner.decision_requested', 'demo.ready', 'ci.completed')
                order by e.seq limit 200
                """, conn, tx))
            {
                cmd.Parameters.AddWithValue("p", projectId);
                cmd.Parameters.AddWithValue("c", cursor.Value);
                await using var r = await cmd.ExecuteReaderAsync(ct);
                while (await r.ReadAsync(ct))
                    pending.Add(new(r.GetInt64(0), r.GetString(1), r.GetBoolean(2),
                        r.IsDBNull(3) ? null : r.GetGuid(3), r.IsDBNull(4) ? null : r.GetString(4)));
            }
            // Sayfa doluysa kalan bir sonraki turda; değilse projenin sonuna kadar (filtre dışı olaylar dahil) ilerle.
            var newCursor = pending.Count == 200 ? pending[^1].Seq
                : Math.Max(Math.Max(cursor.Value, lastSeq), pending.Count > 0 ? pending[^1].Seq : 0);
            if (pending.Count > 0)
            {
                var subs = new List<Sub>();
                await using (var cmd = new NpgsqlCommand("""
                    select s.id, s.user_id, s.push_token, s.notify_decisions, s.notify_demos, s.notify_failures,
                           s.quiet_start, s.quiet_end, s.time_zone, s.hide_details
                    from device_subscriptions s
                    join projects p on p.id = s.project_id
                    join memberships m on m.workspace_id = p.workspace_id and m.user_id = s.user_id
                    where s.project_id = @p and s.enabled and s.push_token is not null
                    """, conn, tx))
                {
                    cmd.Parameters.AddWithValue("p", projectId);
                    await using var r = await cmd.ExecuteReaderAsync(ct);
                    while (await r.ReadAsync(ct))
                        subs.Add(new(r.GetGuid(0), r.GetGuid(1), r.GetString(2), r.GetBoolean(3), r.GetBoolean(4), r.GetBoolean(5),
                            r.IsDBNull(6) ? null : TimeOnly.FromTimeSpan(r.GetTimeSpan(6)),
                            r.IsDBNull(7) ? null : TimeOnly.FromTimeSpan(r.GetTimeSpan(7)), r.GetString(8), r.GetBoolean(9)));
                }
                foreach (var s in subs)
                {
                    var mine = pending.Where(p => p.Type switch
                    {
                        "owner.decision_requested" => s.Decisions,
                        "demo.ready" => s.Demos,
                        _ => s.Failures && p.Failure,
                    }).ToList();
                    if (mine.Count == 0 || InQuietHours(now, s.TimeZone, s.QuietStart, s.QuietEnd)) continue;
                    var error = await SendAsync(s, projectId, name, mine, ct);
                    await using var up = new NpgsqlCommand(error == "gone"
                        ? "update device_subscriptions set enabled = false, push_token = null, last_error = 'abonelik bitti', updated_at = now() where id = @id"
                        : "update device_subscriptions set last_error = @e, updated_at = now() where id = @id", conn, tx);
                    up.Parameters.AddWithValue("id", s.Id);
                    up.Parameters.AddWithValue("e", (object?)error ?? DBNull.Value);
                    await up.ExecuteNonQueryAsync(ct);
                    if (error is null) sent++;
                }
            }
            await SetCursorAsync(conn, tx, projectId, newCursor, ct);
            await tx.CommitAsync(ct);
        }
        return sent;
    }

    async Task<string?> SendAsync(Sub s, Guid projectId, string projectName, List<Pending> items, CancellationToken ct)
    {
        PushSubscription sub;
        try
        {
            var j = JsonDocument.Parse(s.Token).RootElement;
            sub = new(j.GetProperty("endpoint").GetString()!, j.GetProperty("p256dh").GetString()!, j.GetProperty("auth").GetString()!);
        }
        catch (Exception) { return "gone"; }

        var payload = Compose(projectId, projectName, items, s.HideDetails);
        try
        {
            using var req = Push!.BuildRequest(sub, payload, "p" + projectId.ToString("N")[..20], TimeSpan.FromHours(12));
            using var res = await http.CreateClient("push").SendAsync(req, ct);
            if (res.StatusCode is HttpStatusCode.NotFound or HttpStatusCode.Gone) return "gone";
            return res.IsSuccessStatusCode ? null : $"push {(int)res.StatusCode}";
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or ArgumentException)
        {
            return ex.GetType().Name;
        }
    }

    static object Compose(Guid projectId, string projectName, List<Pending> items, bool hideDetails)
    {
        int Count(string t) => items.Count(i => i.Type == t);
        var parts = new List<string>();
        if (Count("owner.decision_requested") is var d and > 0) parts.Add($"{d} karar bekliyor");
        if (Count("demo.ready") is var m and > 0) parts.Add($"{m} demo hazır");
        if (Count("ci.completed") is var f and > 0) parts.Add($"{f} CI hatası");
        var summary = string.Join(" · ", parts);
        var single = items.Count == 1 ? items[0] : null;
        // Göreli: web uygulaması alt yolda (murphysoft.app/relay/) da barınsa service worker kendi kapsamına göre çözer.
        var url = $"./?project={projectId}" + (single?.DecisionId is { } did ? $"&decision={did}" : "");
        // Ajan metni güvenilmeyen içeriktir; yalnız düz metin, kısaltılmış ve gizlilik açıksa hiç yok.
        var body = !hideDetails && single?.Question is { } q ? (q.Length > 120 ? q[..119] + "…" : q) : summary;
        return new { title = hideDetails ? "Relay" : projectName, body, url, tag = "relay-" + projectId.ToString("N")[..12] };
    }

    public static bool InQuietHours(DateTimeOffset now, string timeZone, TimeOnly? start, TimeOnly? end)
    {
        if (start is null || end is null || start == end) return false;
        if (!TimeZoneInfo.TryFindSystemTimeZoneById(timeZone, out var tz)) tz = TimeZoneInfo.Utc;
        var t = TimeOnly.FromDateTime(TimeZoneInfo.ConvertTime(now, tz).DateTime);
        return start < end ? t >= start && t < end : t >= start || t < end;
    }

    static async Task SetCursorAsync(NpgsqlConnection conn, NpgsqlTransaction tx, Guid project, long seq, CancellationToken ct)
    {
        await using var cmd = new NpgsqlCommand("""
            insert into notify_cursor (project_id, last_seq) values (@p, @s)
            on conflict (project_id) do update set last_seq = excluded.last_seq, updated_at = now()
            """, conn, tx);
        cmd.Parameters.AddWithValue("p", project);
        cmd.Parameters.AddWithValue("s", seq);
        await cmd.ExecuteNonQueryAsync(ct);
    }
}
