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
            try { await RunOnceAsync(DateTimeOffset.UtcNow, ct); await DigestAsync(DateTimeOffset.UtcNow, ct); await DigestAsync(DateTimeOffset.UtcNow, ct, morning: true); }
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
                -- Hata: kırmızı CI ya da Apple'ın dış grup beta incelemesinde reddi (tur 8, 2026-12-06).
                select e.seq, e.type, case when e.type = 'beta.group_ready' then coalesce(e.metadata->>'beta_review_state' = 'rejected', false)
                                           else coalesce(e.metadata->>'conclusion', '') <> 'success' end, d.id,
                       -- TestFlight bildirimi hangi PR olduğunu söyler (tur 5): build'in commit'i birleşen PR'ın merge commit'i.
                       coalesce(d.question, case when e.type = 'beta.group_ready' then (case when e.metadata->>'beta_review_state' = 'rejected'
                           then 'Apple reddetti: ' else 'TestFlight''ta: ' end) || (
                           select m.metadata->>'evidence_label' from event_log m
                           where m.project_id = e.project_id and m.type = 'pr.merged' and m.metadata->>'merge_commit_sha' = e.metadata->>'head_sha'
                           order by m.seq desc limit 1)
                           -- CI kırmızı (tur 13, 2026-12-07): hangi iş ve hangi PR; PR'ı commit'inden bul (açılış ya da güncelleme olayı).
                           when e.type = 'ci.completed' then (case when e.metadata->>'conclusion' = 'success' then 'CI düzeldi' || coalesce(' (' || (
                               -- Kırmızı ne kadar sürdü (tur 15): son kırmızıdan bu yeşile.
                               case when e.occurred_at - prev.at < interval '1 hour' then greatest(1, extract(epoch from e.occurred_at - prev.at)::int / 60) || ' dk'
                                    else (extract(epoch from e.occurred_at - prev.at)::int / 3600) || ' sa' end) || ' sonra)', '') || ': ' else 'CI kırmızı: ' end) || coalesce(e.metadata->>'evidence_label', 'CI') || coalesce(' · ' || (
                           select m.metadata->>'evidence_label' from event_log m
                           where m.project_id = e.project_id and m.type like 'pr.%' and m.metadata->>'head_sha' = e.metadata->>'head_sha'
                           order by m.seq desc limit 1), '') end)
                from event_log e
                left join decisions d on d.project_id = e.project_id and d.requested_seq = e.seq
                -- CI düzeldi (tur 14, 2026-12-08): aynı dal ve aynı iş bir önceki koşuda kırmızıydı. Dalı olmayan eski olay eşleşmez.
                left join lateral (select x.metadata->>'conclusion' as conclusion, x.occurred_at as at from event_log x
                    where e.type = 'ci.completed' and x.project_id = e.project_id and x.type = 'ci.completed' and x.seq < e.seq
                      and x.metadata->>'name' = e.metadata->>'name' and x.metadata->>'head_branch' = e.metadata->>'head_branch'
                    order by x.seq desc limit 1) prev on true
                where e.project_id = @p and e.seq > @c
                  and e.type in ('owner.decision_requested', 'demo.ready', 'ci.completed', 'beta.group_ready')
                  -- TestFlight'ta (tur 4, 2026-12-06): yalnız Apple'ın kendi sözüyle ve test edilebilir an
                  -- (CI beyanı teste hazır değildir; dış grupta beta onayı gelmeden değil).
                  and (e.type <> 'beta.group_ready' or e.source = 'apple' and (e.metadata->>'group_type' = 'internal' or e.metadata->>'beta_review_state' in ('approved', 'rejected')))
                  and (e.type <> 'ci.completed' or coalesce(e.metadata->>'conclusion', '') <> 'success' or coalesce(prev.conclusion, 'success') <> 'success')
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
                var subs = await SubsAsync(conn, tx, projectId, ct);
                foreach (var s in subs)
                {
                    var mine = pending.Where(p => p.Type switch
                    {
                        "owner.decision_requested" => s.Decisions,
                        "demo.ready" => s.Demos,
                        "beta.group_ready" => p.Failure ? s.Failures : s.Demos,
                        "ci.completed" => s.Failures, // kırmızı ya da düzeldi
                        _ => s.Failures && p.Failure,
                    }).ToList();
                    if (mine.Count == 0 || InQuietHours(now, s.TimeZone, s.QuietStart, s.QuietEnd)) continue;
                    if (await DeliverAsync(conn, tx, s, projectId, Compose(projectId, name, mine, s.HideDetails), ct)) sent++;
                }
            }
            await SetCursorAsync(conn, tx, projectId, newCursor, ct);
            await tx.CommitAsync(ct);
        }
        return sent + await WaitingAsync(conn, now, ct);
    }

    static async Task<List<Sub>> SubsAsync(NpgsqlConnection conn, NpgsqlTransaction tx, Guid projectId, CancellationToken ct)
    {
        var subs = new List<Sub>();
        await using var cmd = new NpgsqlCommand("""
            select s.id, s.user_id, s.push_token, s.notify_decisions, s.notify_demos, s.notify_failures,
                   s.quiet_start, s.quiet_end, s.time_zone, s.hide_details
            from device_subscriptions s
            join projects p on p.id = s.project_id
            join memberships m on m.workspace_id = p.workspace_id and m.user_id = s.user_id
            where s.project_id = @p and s.enabled and s.push_token is not null
            """, conn, tx);
        cmd.Parameters.AddWithValue("p", projectId);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        while (await r.ReadAsync(ct))
            subs.Add(new(r.GetGuid(0), r.GetGuid(1), r.GetString(2), r.GetBoolean(3), r.GetBoolean(4), r.GetBoolean(5),
                r.IsDBNull(6) ? null : TimeOnly.FromTimeSpan(r.GetTimeSpan(6)),
                r.IsDBNull(7) ? null : TimeOnly.FromTimeSpan(r.GetTimeSpan(7)), r.GetString(8), r.GetBoolean(9)));
        return subs;
    }

    /// <summary>Gönderir, sonucu aboneliğe yazar; biten abonelik kapanır.</summary>
    async Task<bool> DeliverAsync(NpgsqlConnection conn, NpgsqlTransaction tx, Sub s, Guid projectId, object payload, CancellationToken ct)
    {
        var error = await SendAsync(s, projectId, payload, ct);
        await using var up = new NpgsqlCommand(error == "gone"
            ? "update device_subscriptions set enabled = false, push_token = null, last_error = 'abonelik bitti', updated_at = now() where id = @id"
            : "update device_subscriptions set last_error = @e, updated_at = now() where id = @id", conn, tx);
        up.Parameters.AddWithValue("id", s.Id);
        up.Parameters.AddWithValue("e", (object?)error ?? DBNull.Value);
        await up.ExecuteNonQueryAsync(ct);
        return error is null;
    }

    public const int DigestHour = 21;
    public const int MorningHour = 8;

    /// <summary>Gün sonu özeti (tur 7, 2026-12-06: "ajan bugün neyi bitirdi, teste ne gitti"): yerel 21:00'den sonra,
    /// günde bir kez, "Demo ya da TestFlight" tercihi açık aboneye; o gün bir şey bittiyse. Sessiz saatteyse o gün atlanır.
    /// Testler doğrudan çağırır; RunOnceAsync çağırmaz ki saat dilimine göre diğer testlerin sayısı değişmesin.
    /// morning (tur 10, 2026-12-07): yerel 08:00-12:00 arası, dün 21:00'den bu 08:00'e biten işler ("gece ajan ne yaptı");
    /// öğleden sonra açılan sunucu dünün gecesini geç bildirmesin diye pencere 12:00'de kapanır.</summary>
    public async Task<int> DigestAsync(DateTimeOffset now, CancellationToken ct = default, bool morning = false)
    {
        if (Push is null) return 0;
        await using var conn = await db.OpenConnectionAsync(ct);
        var rows = new List<(Guid Project, string Name, DateOnly? Last)>();
        var subs = new List<Sub>();
        await using (var cmd = new NpgsqlCommand($"""
            select s.id, s.user_id, s.push_token, s.notify_decisions, s.notify_demos, s.notify_failures,
                   s.quiet_start, s.quiet_end, s.time_zone, s.hide_details, s.project_id, p.name, s.{(morning ? "last_morning_on" : "last_digest_on")}
            from device_subscriptions s
            join projects p on p.id = s.project_id
            join memberships m on m.workspace_id = p.workspace_id and m.user_id = s.user_id
            where s.enabled and s.push_token is not null and s.notify_demos
            """, conn))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct))
            {
                subs.Add(new(r.GetGuid(0), r.GetGuid(1), r.GetString(2), r.GetBoolean(3), r.GetBoolean(4), r.GetBoolean(5),
                    r.IsDBNull(6) ? null : TimeOnly.FromTimeSpan(r.GetTimeSpan(6)),
                    r.IsDBNull(7) ? null : TimeOnly.FromTimeSpan(r.GetTimeSpan(7)), r.GetString(8), r.GetBoolean(9)));
                rows.Add((r.GetGuid(10), r.GetString(11), r.IsDBNull(12) ? null : DateOnly.FromDateTime(r.GetDateTime(12))));
            }
        // Aynı tarayıcı (push token) birden çok projeye aboneyse tek özet gider (tur 9, 2026-12-07): bildirim kutusu dolmasın.
        var sent = 0;
        foreach (var group in Enumerable.Range(0, subs.Count).GroupBy(i => subs[i].Token))
        {
            var due = new List<(Sub S, Guid Project, string Name, DateOnly Day, DateTimeOffset Start)>();
            foreach (var i in group)
            {
                var (s, (project, name, last)) = (subs[i], rows[i]);
                if (!TimeZoneInfo.TryFindSystemTimeZoneById(s.TimeZone, out var tz)) tz = TimeZoneInfo.Utc;
                var local = TimeZoneInfo.ConvertTime(now, tz);
                var day = DateOnly.FromDateTime(local.DateTime);
                if (last >= day || (morning ? local.Hour is < MorningHour or >= 12 : local.Hour < DigestHour)) continue;
                var midnight = new DateTimeOffset(local.DateTime.Date, local.Offset);
                due.Add((s, project, name, day, morning ? midnight.AddHours(DigestHour - 24) : midnight));
            }
            if (due.Count == 0) continue;
            await using var tx = await conn.BeginTransactionAsync(ct);
            var lines = new List<(string Name, Guid Project, long Merged, long TestFlight)>();
            foreach (var d in due.Where(d => !InQuietHours(now, d.S.TimeZone, d.S.QuietStart, d.S.QuietEnd)))
            {
                await using var c = new NpgsqlCommand("""
                    select count(*) filter (where type = 'pr.merged'),
                           count(*) filter (where type = 'beta.group_ready' and source = 'apple'
                                            and (metadata->>'group_type' = 'internal' or metadata->>'beta_review_state' = 'approved'))
                    from event_log where project_id = @p and occurred_at >= @a and occurred_at < @b
                    """, conn, tx);
                c.Parameters.AddWithValue("p", d.Project);
                c.Parameters.AddWithValue("a", d.Start.UtcDateTime);
                c.Parameters.AddWithValue("b", (morning ? d.Start.AddHours(24 - DigestHour + MorningHour) : d.Start.AddDays(1)).UtcDateTime);
                await using var r = await c.ExecuteReaderAsync(ct);
                await r.ReadAsync(ct);
                if (r.GetInt64(0) + r.GetInt64(1) > 0) lines.Add((d.Name, d.Project, r.GetInt64(0), r.GetInt64(1)));
            }
            if (lines.Count > 0)
            {
                static string Words(long merged, long testFlight) => string.Join(", ", new[]
                {
                    merged > 0 ? $"{merged} PR birleşti" : null,
                    testFlight > 0 ? $"{testFlight} build TestFlight'a gitti" : null,
                }.Where(x => x is not null));
                var first = due.First(d => d.Project == lines[0].Project).S;
                var hide = due.Any(d => d.S.HideDetails);
                var single = lines.Count == 1 ? lines[0] : default;
                var payload = new
                {
                    title = hide ? "Relay" : lines.Count == 1 ? $"{single.Name}: {(morning ? "gece" : "gün sonu")}" : morning ? "Gece" : "Gün sonu",
                    // Ayrıntı gizliyse proje adı yok, yalnız toplam.
                    body = hide || lines.Count == 1
                        ? (morning ? "Gece " : "Bugün ") + Words(lines.Sum(l => l.Merged), lines.Sum(l => l.TestFlight))
                        : string.Join(" · ", lines.Select(l => $"{l.Name}: {Words(l.Merged, l.TestFlight)}")),
                    url = lines.Count == 1 ? $"./?project={single.Project}" : "./",
                    tag = (morning ? "relay-m-" : "relay-d-") + (lines.Count == 1 ? single.Project.ToString("N")[..12] : "hepsi"),
                };
                if (await DeliverAsync(conn, tx, first, lines[0].Project, payload, ct)) sent++;
            }
            foreach (var d in due)
            {
                await using var up = new NpgsqlCommand("update device_subscriptions set " + (morning ? "last_morning_on" : "last_digest_on") + " = @d where id = @id", conn, tx);
                up.Parameters.AddWithValue("d", d.Day);
                up.Parameters.AddWithValue("id", d.S.Id);
                await up.ExecuteNonQueryAsync(ct);
            }
            await tx.CommitAsync(ct);
        }
        return sent;
    }

    public static readonly TimeSpan WaitingDelay = TimeSpan.FromSeconds(30);

    /// <summary>Ajan seni bekliyor (2026-12-06, tur 2): bekleme olay değil actors.activity'deki canlı durumdur.
    /// 30 sn sürerse (hemen cevap verdiysen bildirim gelmez) "kararlar" tercihi açık aboneye bir kez gider. 'notified'
    /// işaretini köprü bir sonraki bekleme ya da araç sinyalinde siler.</summary>
    async Task<int> WaitingAsync(NpgsqlConnection conn, DateTimeOffset now, CancellationToken ct)
    {
        var rows = new List<(Guid Project, string Name, string Key, string Actor, string Waiting, string? Tool, DateTime At, string? Note)>();
        await using (var cmd = new NpgsqlCommand("""
            select a.project_id, p.name, a.actor_key, a.display_name, a.activity->>'waiting', a.activity->>'waiting_tool', a.activity_at, a.activity->>'note'
            from actors a join projects p on p.id = a.project_id
            where a.activity->>'waiting' in ('permission', 'input') and not a.activity ? 'notified' and a.activity_at < @t
              and exists (select 1 from device_subscriptions s where s.project_id = a.project_id and s.enabled and s.push_token is not null)
            limit 50
            """, conn))
        {
            cmd.Parameters.AddWithValue("t", now.UtcDateTime - WaitingDelay);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct))
                rows.Add((r.GetGuid(0), r.GetString(1), r.GetString(2), r.GetString(3), r.GetString(4), r.IsDBNull(5) ? null : r.GetString(5), r.GetDateTime(6), r.IsDBNull(7) ? null : r.GetString(7)));
        }
        var sent = 0;
        foreach (var w in rows)
        {
            await using var tx = await conn.BeginTransactionAsync(ct);
            // İşaret önce: aynı bekleme iki kez bildirilmez; arada yeni sinyal geldiyse (activity_at değişti) satır atlanır.
            await using (var mark = new NpgsqlCommand("""
                update actors set activity = activity || '{"notified":"1"}'::jsonb
                where project_id = @p and actor_key = @k and activity_at = @at and not activity ? 'notified'
                """, conn, tx))
            {
                mark.Parameters.AddWithValue("p", w.Project);
                mark.Parameters.AddWithValue("k", w.Key);
                mark.Parameters.AddWithValue("at", w.At);
                if (await mark.ExecuteNonQueryAsync(ct) == 0) { await tx.RollbackAsync(ct); continue; }
            }
            var word = w.Waiting == "permission" ? (w.Tool is { } t ? $"iznini bekliyor: {t}" : "iznini bekliyor") : "cevabını bekliyor";
            // Thread notu (tur 11, 2026-12-07): bildirimden hangi işte beklediği anlaşılsın. Not ajanın kendi tek satırı; gizlilikte yazılmaz.
            var note = string.IsNullOrWhiteSpace(w.Note) ? "" : " · " + (w.Note.Length > 60 ? w.Note[..59] + "…" : w.Note);
            foreach (var s in await SubsAsync(conn, tx, w.Project, ct))
            {
                if (!s.Decisions || InQuietHours(now, s.TimeZone, s.QuietStart, s.QuietEnd)) continue;
                // Ajan adı güvenilmeyen içerik değil (köprünün ürettiği anahtar/ad); gizlilik açıksa yine de yazılmaz.
                var payload = new
                {
                    title = s.HideDetails ? "Relay" : w.Name,
                    body = s.HideDetails ? "Bir ajan seni bekliyor" : $"{w.Actor} {word}{note}",
                    url = $"./?project={w.Project}",
                    tag = "relay-w-" + w.Project.ToString("N")[..12] + "-" + w.Key,
                };
                if (await DeliverAsync(conn, tx, s, w.Project, payload, ct)) sent++;
            }
            await tx.CommitAsync(ct);
        }
        return sent;
    }
    async Task<string?> SendAsync(Sub s, Guid projectId, object payload, CancellationToken ct)
    {
        PushSubscription sub;
        try
        {
            var j = JsonDocument.Parse(s.Token).RootElement;
            sub = new(j.GetProperty("endpoint").GetString()!, j.GetProperty("p256dh").GetString()!, j.GetProperty("auth").GetString()!);
        }
        catch (Exception) { return "gone"; }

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
        if (items.Count(i => i.Type == "beta.group_ready" && !i.Failure) is var tf and > 0) parts.Add($"{tf} build TestFlight'ta");
        if (items.Count(i => i.Type == "beta.group_ready" && i.Failure) is var rj and > 0) parts.Add($"{rj} build Apple reddetti");
        if (items.Count(i => i.Type == "ci.completed" && i.Failure) is var f and > 0) parts.Add($"{f} CI hatası");
        if (items.Count(i => i.Type == "ci.completed" && !i.Failure) is var ok and > 0) parts.Add($"{ok} CI düzeldi");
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
