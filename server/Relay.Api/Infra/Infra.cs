using System.Collections.Concurrent;
using System.Security.Claims;
using System.Threading.Channels;
using Npgsql;

namespace Relay.Api.Infra;

public static class Migrations
{
    /// <summary>db/migrations altındaki .sql dosyalarını ad sırasıyla bir kez uygular.</summary>
    public static async Task RunAsync(NpgsqlDataSource db, string dir, CancellationToken ct = default)
    {
        await using var conn = await db.OpenConnectionAsync(ct);
        await using (var c = new NpgsqlCommand(
            "create table if not exists schema_migrations (name text primary key, applied_at timestamptz not null default now())", conn))
            await c.ExecuteNonQueryAsync(ct);
        foreach (var file in Directory.GetFiles(dir, "*.sql").OrderBy(f => f, StringComparer.Ordinal))
        {
            var name = Path.GetFileName(file);
            await using var tx = await conn.BeginTransactionAsync(ct);
            await using (var lk = new NpgsqlCommand("select pg_advisory_xact_lock(4242)", conn, tx)) await lk.ExecuteNonQueryAsync(ct);
            await using (var chk = new NpgsqlCommand("select 1 from schema_migrations where name = @n", conn, tx))
            {
                chk.Parameters.AddWithValue("n", name);
                if (await chk.ExecuteScalarAsync(ct) is not null) { await tx.RollbackAsync(ct); continue; }
            }
            await using (var run = new NpgsqlCommand(await File.ReadAllTextAsync(file, ct), conn, tx)) await run.ExecuteNonQueryAsync(ct);
            await using (var ins = new NpgsqlCommand("insert into schema_migrations(name) values (@n)", conn, tx))
            {
                ins.Parameters.AddWithValue("n", name);
                await ins.ExecuteNonQueryAsync(ct);
            }
            await tx.CommitAsync(ct);
        }
    }

    public static string FindDir()
    {
        for (var d = new DirectoryInfo(AppContext.BaseDirectory); d is not null; d = d.Parent)
        {
            var p = Path.Combine(d.FullName, "db", "migrations");
            if (Directory.Exists(p)) return p;
        }
        throw new DirectoryNotFoundException("db/migrations bulunamadı");
    }
}

/// <summary>Tek LISTEN bağlantısı, SSE abonelerine proje bazında yayar.</summary>
public sealed class ProjectSignals(NpgsqlDataSource db, ILogger<ProjectSignals> log) : BackgroundService
{
    readonly ConcurrentDictionary<Guid, ConcurrentDictionary<Channel<long>, byte>> _subs = new();

    public IDisposable Subscribe(Guid projectId, out ChannelReader<long> reader)
    {
        // Yavaş istemci sinyalleri biriktirmez: yalnız sonuncusu önemli, çünkü istemci cursor'dan çeker.
        var ch = Channel.CreateBounded<long>(new BoundedChannelOptions(1) { FullMode = BoundedChannelFullMode.DropOldest });
        _subs.GetOrAdd(projectId, _ => new()).TryAdd(ch, 0);
        reader = ch.Reader;
        return new Unsub(() => { if (_subs.TryGetValue(projectId, out var set)) set.TryRemove(ch, out _); });
    }

    public void Publish(Guid projectId, long seq)
    {
        if (_subs.TryGetValue(projectId, out var set))
            foreach (var ch in set.Keys) ch.Writer.TryWrite(seq);
    }

    protected override async Task ExecuteAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                await using var conn = await db.OpenConnectionAsync(ct);
                conn.Notification += (_, e) =>
                {
                    var parts = e.Payload.Split(':');
                    if (parts.Length == 2 && Guid.TryParse(parts[0], out var p) && long.TryParse(parts[1], out var s)) Publish(p, s);
                };
                await using (var cmd = new NpgsqlCommand("listen relay_project", conn)) await cmd.ExecuteNonQueryAsync(ct);
                while (!ct.IsCancellationRequested) await conn.WaitAsync(ct);
            }
            catch (OperationCanceledException) { return; }
            catch (Exception ex)
            {
                // Sinyal kaybı veri kaybı değil: istemci açılış/resume'da ve periyodik olarak cursor'dan uzlaştırır.
                log.LogWarning(ex, "relay_project listen koptu");
                await Task.Delay(2000, ct);
            }
        }
    }

    sealed class Unsub(Action a) : IDisposable { public void Dispose() => a(); }
}

public sealed record ProjectAccess(Guid WorkspaceId, string Role);

public static class Authz
{
    public static Guid? UserId(ClaimsPrincipal user) =>
        Guid.TryParse(user.FindFirstValue("sub") ?? user.FindFirstValue(ClaimTypes.NameIdentifier), out var id) ? id : null;

    /// <summary>Üyelik her okumada ve işlemde yeniden denetlenir (§05). Üye olmayana proje "yok"tur (404),
    /// varlığı sızdırılmaz.</summary>
    public static async Task<ProjectAccess?> ProjectAsync(NpgsqlConnection conn, Guid userId, Guid projectId,
        NpgsqlTransaction? tx = null, CancellationToken ct = default)
    {
        await using var cmd = new NpgsqlCommand("""
            select p.workspace_id, m.role from projects p
            join memberships m on m.workspace_id = p.workspace_id and m.user_id = @u
            where p.id = @p
            """, conn, tx);
        cmd.Parameters.AddWithValue("u", userId);
        cmd.Parameters.AddWithValue("p", projectId);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        return await r.ReadAsync(ct) ? new ProjectAccess(r.GetGuid(0), r.GetString(1)) : null;
    }
}

public static class Cursor
{
    // Opak ve proje kapsamlı. Başka projenin cursor'ı reddedilir; istemci içini yorumlamaz.
    public static string Encode(Guid projectId, long seq) =>
        Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes($"v1:{projectId:N}:{seq}"))
            .TrimEnd('=').Replace('+', '-').Replace('/', '_');

    public static long? Decode(Guid projectId, string? cursor)
    {
        if (string.IsNullOrEmpty(cursor)) return 0;
        try
        {
            var b64 = cursor.Replace('-', '+').Replace('_', '/');
            b64 += new string('=', (4 - b64.Length % 4) % 4);
            var parts = System.Text.Encoding.UTF8.GetString(Convert.FromBase64String(b64)).Split(':');
            if (parts is ["v1", var p, var s] && p == projectId.ToString("N") && long.TryParse(s, out var seq) && seq >= 0) return seq;
        }
        catch (FormatException) { }
        return null;
    }
}
