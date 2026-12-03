using System.IdentityModel.Tokens.Jwt;
using System.Text;
using System.Text.Json.Nodes;
using Microsoft.IdentityModel.Tokens;
using Npgsql;
using Relay.Api.Events;
using Relay.Api.Infra;
using Relay.Api.Projection;

namespace Relay.Api;

/// <summary>Komut satırı: migrate, bootstrap (gerçek pilot), seed-demo (örnek veri), dev-token (yalnız yerel).</summary>
public static class Admin
{
    public static readonly Guid DemoOwner = Guid.Parse("00000000-0000-4000-8000-000000000001");

    public static async Task<int> RunAsync(string[] args, IConfiguration cfg, NpgsqlDataSource db)
    {
        string? Arg(string name) { var i = Array.IndexOf(args, name); return i >= 0 && i + 1 < args.Length ? args[i + 1] : null; }
        switch (args[0])
        {
            case "migrate":
                await Migrations.RunAsync(db, Migrations.FindDir());
                Console.WriteLine("migrate tamam");
                return 0;

            case "bootstrap":
            {
                // Gerçek pilot: GitHub kurulumu + repo id ile proje, Claude köprüsü ve CI manifesti token'ları.
                // Token'lar yalnız bir kez ekrana yazılır; hash saklanır.
                var owner = Guid.Parse(Arg("--owner") ?? throw new ArgumentException("--owner <supabase user uuid>"));
                var name = Arg("--project") ?? "Birdie-Smash";
                await Migrations.RunAsync(db, Migrations.FindDir());
                var tokens = await CreateProjectAsync(db, owner, "Murphysoft", name, Slug(name), Arg("--sprint"),
                    Arg("--github-installation") ?? throw new ArgumentException("--github-installation"),
                    Arg("--repo-id") ?? throw new ArgumentException("--repo-id"), Arg("--apple-app-id"),
                    Arg("--workspace") is { } wsArg ? Guid.Parse(wsArg) : null);
                // Sonraki projeler aynı alana --workspace ile eklenir (bridge/bootstrap_all.sh).
                Console.WriteLine($"workspace_id={tokens.WorkspaceId}");
                Console.WriteLine($"project_id={tokens.ProjectId}");
                Console.WriteLine($"RELAY_BRIDGE_TOKEN={tokens.Bridge}   # Claude Code köprüsü (ortam secret'ı)");
                Console.WriteLine($"RELAY_CI_TOKEN={tokens.Ci}   # GitHub Actions secret'ı");
                Console.WriteLine("Token'lar bir daha gösterilmez.");
                return 0;
            }

            case "seed-demo":
            {
                var path = Arg("--fixture") ?? Path.Combine(Path.GetDirectoryName(Migrations.FindDir())!, "..", "fixtures", "birdie_pilot.json");
                await Migrations.RunAsync(db, Migrations.FindDir());
                var projectId = await SeedFixtureAsync(db, File.ReadAllText(path), DemoOwner, DateOnly.FromDateTime(DateTime.UtcNow));
                Console.WriteLine($"demo project_id={projectId} owner={DemoOwner}");
                return 0;
            }

            case "vapid-keys":
            {
                // Web Push için bir kez üretilir; özel anahtar yalnız sunucu ortamına girer, repoya yazılmaz.
                var (pub, priv) = Notify.WebPush.GenerateVapidKeys();
                Console.WriteLine($"Relay__Push__VapidPublicKey={pub}");
                Console.WriteLine($"Relay__Push__VapidPrivateKey={priv}   # gizli");
                return 0;
            }

            case "add-source":
            {
                // P3 ikinci kaynak: aynı projeye ek köprü (ör. codex_link). Token bir kez gösterilir.
                var project = Guid.Parse(Arg("--project") ?? throw new ArgumentException("--project"));
                var kind = Arg("--kind") ?? throw new ArgumentException("--kind claude_bridge|ci_manifest|codex_link");
                var token = await AddSourceAsync(db, project, kind, Arg("--name") ?? kind);
                Console.WriteLine($"RELAY_{kind.ToUpperInvariant()}_TOKEN={token}");
                return 0;
            }

            case "revoke-source":
            {
                await using var conn = await db.OpenConnectionAsync();
                await using var cmd = new NpgsqlCommand("""
                    with i as (update integrations set status = 'revoked', revoked_at = coalesce(revoked_at, now()) where id = @i returning id)
                    update project_sources set status = 'removed' where integration_id in (select id from i)
                    """, conn);
                cmd.Parameters.AddWithValue("i", Guid.Parse(Arg("--integration") ?? throw new ArgumentException("--integration")));
                await cmd.ExecuteNonQueryAsync();
                Console.WriteLine("kaynak iptal edildi; yeni ingest reddedilir");
                return 0;
            }

            case "remove-member":
            {
                await using var conn = await db.OpenConnectionAsync();
                await using var cmd = new NpgsqlCommand("delete from memberships where workspace_id = @w and user_id = @u", conn);
                cmd.Parameters.AddWithValue("w", Guid.Parse(Arg("--workspace") ?? throw new ArgumentException("--workspace")));
                cmd.Parameters.AddWithValue("u", Guid.Parse(Arg("--user") ?? throw new ArgumentException("--user")));
                Console.WriteLine(await cmd.ExecuteNonQueryAsync() == 1 ? "üyelik kaldırıldı" : "üyelik yok");
                return 0;
            }

            case "requeue-dead":
            {
                await using var conn = await db.OpenConnectionAsync();
                var n = await Api.Ops.RequeueDeadAsync(conn, Arg("--project") is { } pr ? Guid.Parse(pr) : null);
                Console.WriteLine($"{n} kayıt yeniden kuyrukta");
                return 0;
            }

            case "set-apple":
            {
                await using var conn = await db.OpenConnectionAsync();
                await using var cmd = new NpgsqlCommand("update projects set apple_app_id = @a, apple_beta_group_id = @g where id = @p", conn);
                cmd.Parameters.AddWithValue("p", Guid.Parse(Arg("--project") ?? throw new ArgumentException("--project")));
                cmd.Parameters.AddWithValue("a", Arg("--app-id") ?? throw new ArgumentException("--app-id"));
                cmd.Parameters.AddWithValue("g", Arg("--beta-group-id") ?? throw new ArgumentException("--beta-group-id"));
                await cmd.ExecuteNonQueryAsync();
                Console.WriteLine("Apple uygulama ve beta grubu bağlandı");
                return 0;
            }

            case "dev-token":
            {
                if (cfg["ASPNETCORE_ENVIRONMENT"] is not ("Development" or null) && cfg["DOTNET_ENVIRONMENT"] != "Development")
                    throw new InvalidOperationException("dev-token yalnız Development");
                Console.WriteLine(DevToken(cfg, Guid.Parse(Arg("--user") ?? DemoOwner.ToString())));
                return 0;
            }
        }
        Console.Error.WriteLine("komutlar: migrate | bootstrap | add-source | revoke-source | remove-member | requeue-dead | set-apple | vapid-keys | seed-demo | dev-token");
        return 2;
    }

    public static string DevToken(IConfiguration cfg, Guid user, TimeSpan? life = null)
    {
        var key = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(cfg["Relay:Auth:JwtSecret"]!));
        var token = new JwtSecurityToken(cfg["Relay:Auth:Issuer"], cfg["Relay:Auth:Audience"],
            new[] { new System.Security.Claims.Claim("sub", user.ToString()) },
            expires: DateTime.UtcNow.Add(life ?? TimeSpan.FromHours(12)),
            signingCredentials: new SigningCredentials(key, SecurityAlgorithms.HmacSha256));
        return new JwtSecurityTokenHandler().WriteToken(token);
    }

    public static string Slug(string s) => new string(s.ToLowerInvariant().Select(c => char.IsLetterOrDigit(c) ? c : '-').ToArray()).Trim('-');

    public sealed record CreatedProject(Guid WorkspaceId, Guid ProjectId, string Bridge, string Ci,
        Guid GithubIntegration, Guid BridgeIntegration, Guid CiIntegration);

    public static async Task<CreatedProject> CreateProjectAsync(NpgsqlDataSource db, Guid owner, string workspace, string project,
        string slug, string? sprintLabel, string githubInstallation, string repoId, string? appleAppId, Guid? workspaceId = null)
    {
        await using var conn = await db.OpenConnectionAsync();
        await using var tx = await conn.BeginTransactionAsync();
        async Task<Guid> Scalar(string sql, params (string, object?)[] ps)
        {
            await using var cmd = new NpgsqlCommand(sql, conn, tx);
            foreach (var (k, v) in ps) cmd.Parameters.AddWithValue(k, v ?? DBNull.Value);
            return (Guid)(await cmd.ExecuteScalarAsync())!;
        }
        Guid ws;
        if (workspaceId is { } existing)
        {
            // P3 ikinci proje aynı çalışma alanına; yalnız oranın sahibi ekleyebilir.
            ws = await Scalar("select workspace_id from memberships where workspace_id = @w and user_id = @u and role = 'owner'", ("w", existing), ("u", owner));
        }
        else
        {
            ws = await Scalar("insert into workspaces(name) values (@n) returning id", ("n", workspace));
            await Scalar("insert into memberships(workspace_id, user_id, role) values (@w, @u, 'owner') returning workspace_id", ("w", ws), ("u", owner));
        }
        var p = await Scalar("insert into projects(workspace_id, name, slug, sprint_label, apple_app_id) values (@w, @n, @s, @l, @a) returning id",
            ("w", ws), ("n", project), ("s", slug), ("l", sprintLabel), ("a", appleAppId));
        // Bir GitHub App kurulumu birçok repoyu kapsar: aynı alanda tek entegrasyon, her repo ayrı proje kaynağı.
        // (unique workspace+kind+external_id; ikinci proje önceden burada patlıyordu.)
        var gh = await Scalar("""
            insert into integrations(workspace_id, kind, external_id) values (@w, 'github', @x)
            on conflict (workspace_id, kind, external_id) do update set external_id = excluded.external_id returning id
            """, ("w", ws), ("x", githubInstallation));
        await Scalar("insert into project_sources(workspace_id, project_id, integration_id, source_ref) values (@w, @p, @i, @r) returning id",
            ("w", ws), ("p", p), ("i", gh), ("r", repoId));
        var bridge = Ingest.Bridge.NewToken();
        var ci = Ingest.Bridge.NewToken();
        var bi = await Scalar("insert into integrations(workspace_id, kind, external_id, token_hash) values (@w, 'claude_bridge', @x, @h) returning id",
            ("w", ws), ("x", $"{slug}-claude"), ("h", Ingest.Bridge.Hash(bridge)));
        await Scalar("insert into project_sources(workspace_id, project_id, integration_id, source_ref) values (@w, @p, @i, @r) returning id",
            ("w", ws), ("p", p), ("i", bi), ("r", $"{slug}-claude"));
        var ciI = await Scalar("insert into integrations(workspace_id, kind, external_id, token_hash) values (@w, 'ci_manifest', @x, @h) returning id",
            ("w", ws), ("x", $"{slug}-ci"), ("h", Ingest.Bridge.Hash(ci)));
        await Scalar("insert into project_sources(workspace_id, project_id, integration_id, source_ref) values (@w, @p, @i, @r) returning id",
            ("w", ws), ("p", p), ("i", ciI), ("r", appleAppId ?? $"{slug}-ci"));
        await tx.CommitAsync();
        return new CreatedProject(ws, p, bridge, ci, gh, bi, ciI);
    }

    public static async Task<string> AddSourceAsync(NpgsqlDataSource db, Guid project, string kind, string name)
    {
        if (kind is not ("claude_bridge" or "ci_manifest" or "codex_link")) throw new ArgumentException("kind");
        await using var conn = await db.OpenConnectionAsync();
        await using var tx = await conn.BeginTransactionAsync();
        var token = Ingest.Bridge.NewToken();
        await using var cmd = new NpgsqlCommand("""
            with p as (select workspace_id from projects where id = @p),
            i as (insert into integrations(workspace_id, kind, external_id, token_hash)
                  select workspace_id, @k, @n, @h from p returning id, workspace_id)
            insert into project_sources(workspace_id, project_id, integration_id, source_ref)
            select workspace_id, @p, id, @n from i returning id
            """, conn, tx);
        cmd.Parameters.AddWithValue("p", project);
        cmd.Parameters.AddWithValue("k", kind);
        cmd.Parameters.AddWithValue("n", name);
        cmd.Parameters.AddWithValue("h", Ingest.Bridge.Hash(token));
        if (await cmd.ExecuteScalarAsync() is null) throw new ArgumentException("proje yok");
        await tx.CommitAsync();
        return token;
    }

    /// <summary>Fixture'ı gerçek ingest yolundan geçirir (EventAppender + Projector); demo ile üretim aynı kodu koşar.</summary>
    public static async Task<Guid> SeedFixtureAsync(NpgsqlDataSource db, string json, Guid owner, DateOnly day)
    {
        var f = JsonNode.Parse(json)!.AsObject();
        var proj = f["project"]!;
        var created = await CreateProjectAsync(db, owner, f["workspace"]!["name"]!.ToString(), proj["name"]!.ToString(),
            proj["slug"]!.ToString() + "-" + Guid.NewGuid().ToString("N")[..6], proj["sprint_label"]?.ToString(),
            f["github"]!["installation_id"]!.ToString() + "-" + Guid.NewGuid().ToString("N")[..6], f["github"]!["repo_id"]!.ToString(), null);
        var tz = TimeZoneInfo.FindSystemTimeZoneById("Europe/Istanbul");

        await using var conn = await db.OpenConnectionAsync();
        await using var tx = await conn.BeginTransactionAsync();
        async Task Exec(string sql, params (string, object?)[] ps)
        {
            await using var cmd = new NpgsqlCommand(sql, conn, tx);
            foreach (var (k, v) in ps) cmd.Parameters.AddWithValue(k, v ?? DBNull.Value);
            await cmd.ExecuteNonQueryAsync();
        }
        var (w, p) = (created.WorkspaceId, created.ProjectId);
        foreach (var a in f["actors"]!.AsArray())
            await Exec("insert into actors(workspace_id, project_id, actor_key, display_name, role, desk, silhouette) values (@w,@p,@k,@n,@r,@d,@s)",
                ("w", w), ("p", p), ("k", a!["actor_key"]!.ToString()), ("n", a["display_name"]!.ToString()), ("r", a["role"]!.ToString()),
                ("d", a["desk"]?.ToString()), ("s", a["silhouette"]?.ToString()));

        var sp = f["sprint"]!;
        var start = day.AddDays(sp["starts_on_offset_days"]!.GetValue<int>());
        var sprintId = Guid.NewGuid();
        await Exec("insert into sprints(id, workspace_id, project_id, label, goal, starts_on, ends_on) values (@id,@w,@p,@l,@g,@s,@e)",
            ("id", sprintId), ("w", w), ("p", p), ("l", sp["label"]!.ToString()), ("g", sp["goal"]!.ToString()),
            ("s", start), ("e", start.AddDays(sp["length_days"]!.GetValue<int>())));
        var at = start.ToDateTime(new TimeOnly(9, 0));
        foreach (var sc in sp["scope"]!.AsArray())
        {
            await Exec("insert into sprint_scope_changes(sprint_id, changed_at, planned, reason) values (@s, @t, @n, @r)",
                ("s", sprintId), ("t", new DateTimeOffset(at, TimeSpan.FromHours(3)).ToUniversalTime()), ("n", sc!["planned"]!.GetValue<int>()), ("r", sc["reason"]!.ToString()));
            at = at.AddDays(1);
        }
        foreach (var wi in f["work_items"]!.AsArray())
            await Exec("""
                insert into work_items(workspace_id, project_id, id, title, sprint_id, priority, assignee, size, depends_on, status)
                values (@w,@p,@id,@t,@sp,@pr,@a,@sz,@dep,@st)
                """,
                ("w", w), ("p", p), ("id", wi!["id"]!.ToString()), ("t", wi["title"]!.ToString()),
                ("sp", wi["in_sprint"]?.GetValue<bool>() == true ? sprintId : null), ("pr", wi["priority"]!.GetValue<int>()),
                ("a", wi["assignee"]?.ToString()), ("sz", wi["size"]?.ToString()),
                ("dep", (wi["depends_on"] as JsonArray)?.Select(x => x!.ToString()).ToArray() ?? Array.Empty<string>()),
                ("st", wi["status"]!.ToString()));

        foreach (var ev in f["events"]!.AsArray())
        {
            var o = ev!.AsObject();
            var integration = o["via"]!.ToString() switch
            {
                "github" => created.GithubIntegration, "ci_manifest" => created.CiIntegration, _ => created.BridgeIntegration,
            };
            var hm = TimeOnly.Parse(o["occurred_at"]!.ToString()[1..]);
            var local = day.ToDateTime(hm);
            var occurred = new DateTimeOffset(local, tz.GetUtcOffset(local));
            var e = new EventInput(1, o["via"]!.ToString(), o["source_event_id"]!.ToString(), o["type"]!.ToString(), occurred,
                o["work_item_id"]?.ToString(), o["source_session_id"]?.ToString(), o["from_actor_id"]?.ToString(),
                o["to_actor_id"]?.ToString(), o["causation_id"]?.ToString(), o["correlation_id"]?.ToString(),
                o["evidence_ref"]?.ToString(), o["metadata"]?.DeepClone() as JsonObject);
            if (EventValidation.Validate(e) is { } err) throw new InvalidOperationException($"{e.SourceEventId}: {err}");
            await EventAppender.AppendAsync(conn, tx, new IngestScope(w, p, integration), e);
        }
        await Projector.ProjectAsync(conn, tx, p, CancellationToken.None);
        await Exec("update outbox set done_at = now() where project_id = @p and kind = 'project'", ("p", p));
        await tx.CommitAsync();
        return p;
    }
}
