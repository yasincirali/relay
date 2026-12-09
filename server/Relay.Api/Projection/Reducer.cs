using System.Text.Json.Nodes;

namespace Relay.Api.Projection;

/// <summary>Projection'a giren olayın okunan alanları. Saf reducer test edilebilsin diye DB'den bağımsız.</summary>
public sealed record StoredEvent(
    long Seq, string Type, DateTimeOffset OccurredAt, DateTimeOffset ReceivedAt,
    string? WorkItemId, string? SourceSessionId, string? FromActorId, string? ToActorId,
    string? CausationId, string? CorrelationId, string? EvidenceRef, bool Late, JsonObject Metadata);

// Read model eksenleri (Ek A). Tek bir global "yeşil" statü yok; her eksen kendi değerini taşır.
public sealed class ProjectState
{
    public Dictionary<string, ActorState> Actors { get; set; } = new();
    public Dictionary<string, WorkItemState> WorkItems { get; set; } = new();
    public Dictionary<string, PrState> Prs { get; set; } = new();
    /// <summary>Anahtar commit SHA. PR ile build farklı SHA'daysa iki ayrı zincir olur.</summary>
    public Dictionary<string, ReleaseChain> Releases { get; set; } = new();
    public Dictionary<string, string> EvidenceWorkItem { get; set; } = new();
    public LastEvent? LastMeaningful { get; set; }
}

public sealed class ActorState
{
    /// <summary>unknown | active | completed | interrupted. Sinyal yoksa unknown; sahte "boşta" yok.</summary>
    public string State { get; set; } = "unknown";
    public string? WorkItemId { get; set; }
    public string? SessionId { get; set; }
    public DateTimeOffset? LastSignalAt { get; set; }
    public long LastSeq { get; set; }
}

public sealed class WorkItemState
{
    /// <summary>backlog | planned | in_progress | review | blocked | accepted</summary>
    public string Status { get; set; } = "planned";
    public string? Holder { get; set; }
    public string? Reviewer { get; set; }
    public string? ReviewOutcome { get; set; }
    public long LastSeq { get; set; }
}

public sealed class PrState
{
    public string? HeadSha { get; set; }
    public string? MergeSha { get; set; }
    public string State { get; set; } = "open";
    public string? WorkItemId { get; set; }
    /// <summary>"Bugün ne bitti" (tur 6, 2026-12-06): GitHub'ın birleştirme anı; eski projection'da yok, bilinmiyor kalır.</summary>
    public DateTimeOffset? MergedAt { get; set; }
}

public sealed class ReleaseChain
{
    public string Sha { get; set; } = "";
    public string? Pr { get; set; }
    public string? CiRunId { get; set; }
    /// <summary>none | queued | running | success | failure</summary>
    public string Ci { get; set; } = "none";
    /// <summary>CI'nın son bittiği an (tur 17, 2026-12-08): yeşil PR ne zamandır birleştirme bekliyor. Eski projection'da yok.</summary>
    public DateTimeOffset? CiAt { get; set; }
    public string? BuildNumber { get; set; }
    public string? MarketingVersion { get; set; }
    /// <summary>none | uploaded | processing | valid | failed</summary>
    public string Apple { get; set; } = "none";
    /// <summary>Build Apple'a ilk ulaştığı an (tur 21, 2026-12-09): "Apple ne zamandır işliyor". Eski projection'da yok.</summary>
    public DateTimeOffset? AppleAt { get; set; }
    /// <summary>unknown | waiting | ready</summary>
    public string Group { get; set; } = "unknown";
    public string? GroupName { get; set; }
    public bool GroupExternal { get; set; }
    public string? BetaReview { get; set; }
    public string? AppleAppId { get; set; }
    /// <summary>Apple durumu Relay'in kendi App Store Connect okumasından mı geldi (true), yoksa CI
    /// manifestinin beyanı mı (false). Beyan da zinciri ilerletir ama ekranda ayrı etiketlenir (§06).</summary>
    public bool AppleVerified { get; set; }
    public long LastSeq { get; set; }

    /// <summary>"Teste hazır" yalnız CI başarılı + Apple geçerli + grup ilişkisi doğrulanmışsa.
    /// CI başarısı tek başına TestFlight hazırlığı değildir (§06, P2 kabul).</summary>
    public bool ReadyForTest => Ci == "success" && Apple == "valid" && Group == "ready"
                                && (!GroupExternal || BetaReview == "approved");
}

public sealed record LastEvent(long Seq, string Type, string? From, string? To, string? WorkItemId,
    string? EvidenceRef, DateTimeOffset OccurredAt);

public static class Reducer
{
    public static ProjectState Apply(ProjectState s, StoredEvent e)
    {
        string? M(string k) => e.Metadata[k] is JsonValue v ? v.ToString() : null;

        if (e.WorkItemId is { } wiLink && e.EvidenceRef is { } evLink) s.EvidenceWorkItem[evLink] = wiLink;
        var workItemId = e.WorkItemId ?? (e.EvidenceRef is { } er && s.EvidenceWorkItem.TryGetValue(er, out var w) ? w : null);

        ActorState Actor(string key)
        {
            if (!s.Actors.TryGetValue(key, out var a)) s.Actors[key] = a = new ActorState();
            a.LastSignalAt = e.OccurredAt;
            a.LastSeq = e.Seq;
            return a;
        }
        WorkItemState Item(string id)
        {
            if (!s.WorkItems.TryGetValue(id, out var it)) s.WorkItems[id] = it = new WorkItemState();
            it.LastSeq = e.Seq;
            return it;
        }
        ReleaseChain Chain(string sha)
        {
            if (!s.Releases.TryGetValue(sha, out var c)) s.Releases[sha] = c = new ReleaseChain { Sha = sha };
            c.LastSeq = e.Seq;
            return c;
        }

        switch (e.Type)
        {
            case "session.started":
            case "agent.started":
                if (e.FromActorId is { } st)
                {
                    var a = Actor(st);
                    a.State = "active";
                    a.SessionId = e.SourceSessionId ?? a.SessionId;
                    a.WorkItemId = workItemId ?? a.WorkItemId;
                }
                break;

            case "session.ended":
            case "agent.stopped":
                // Durma tek başına devir değildir (§04): sorumluluk el değiştirmez, rota çizilmez.
                if (e.FromActorId is { } sp)
                {
                    var a = Actor(sp);
                    a.State = M("outcome") == "interrupted" ? "interrupted" : "completed";
                }
                break;

            case "work.consult_requested":
                if (e.FromActorId is { } c1) Actor(c1).State = "active";
                if (e.ToActorId is { } c2) Actor(c2);
                break;

            case "work.handoff_confirmed":
                if (workItemId is { } hw)
                {
                    var it = Item(hw);
                    it.Holder = e.ToActorId;
                    if (it.Status is "planned" or "backlog") it.Status = "in_progress";
                }
                if (e.ToActorId is { } ht) { var a = Actor(ht); a.WorkItemId = workItemId ?? a.WorkItemId; }
                break;

            case "review.requested":
                // İnceleme isteği sorumluluk devri değildir: sahip aynı kalır, yalnız durum ve inceleyen.
                if (workItemId is { } rw)
                {
                    var it = Item(rw);
                    it.Status = "review";
                    it.Reviewer = e.ToActorId ?? it.Reviewer;
                }
                break;

            case "review.completed":
                if (workItemId is { } rc) Item(rc).ReviewOutcome = M("state");
                break;

            case "demo.accepted":
                if (workItemId is { } da) Item(da).Status = "accepted";
                break;

            case "demo.revision_requested":
                if (workItemId is { } dr) Item(dr).Status = "in_progress";
                break;

            case "pr.opened":
                if (e.EvidenceRef is { } po)
                {
                    if (!s.Prs.TryGetValue(po, out var pr)) s.Prs[po] = pr = new PrState();
                    pr.HeadSha = M("head_sha");
                    pr.WorkItemId = workItemId;
                }
                break;

            case "pr.merged":
                if (e.EvidenceRef is { } pm)
                {
                    if (!s.Prs.TryGetValue(pm, out var pr)) s.Prs[pm] = pr = new PrState();
                    pr.State = "merged";
                    pr.MergeSha = M("merge_commit_sha");
                    pr.MergedAt = e.OccurredAt;
                    if (pr.MergeSha is { } ms) Chain(ms).Pr = pm;
                }
                break;

            case "ci.queued":
            case "ci.running":
            case "ci.completed":
                if (M("head_sha") is { } cs)
                {
                    var ch = Chain(cs);
                    ch.CiRunId = M("run_id") ?? ch.CiRunId;
                    ch.Ci = e.Type switch
                    {
                        "ci.queued" => "queued",
                        "ci.running" => "running",
                        _ => M("conclusion") == "success" ? "success" : "failure",
                    };
                    if (e.Type == "ci.completed") ch.CiAt = e.OccurredAt;
                }
                break;

            case "build.uploaded":
                if (M("head_sha") is { } bu)
                {
                    var ch = Chain(bu);
                    ch.BuildNumber = M("build_number");
                    ch.MarketingVersion = M("marketing_version");
                    ch.AppleAppId ??= M("apple_app_id");
                    if (ch.Apple == "none") { ch.Apple = "uploaded"; ch.AppleAt ??= e.OccurredAt; }
                }
                break;

            case "build.processing":
                if (M("head_sha") is { } bp)
                {
                    var ch = Chain(bp);
                    ch.BuildNumber ??= M("build_number");
                    ch.MarketingVersion ??= M("marketing_version");
                    ch.AppleAppId ??= M("apple_app_id");
                    ch.AppleVerified = M("verified_by") == "apple_api";
                    ch.AppleAt ??= e.OccurredAt;
                    ch.Apple = M("processing_state") switch
                    {
                        "VALID" => "valid",
                        "FAILED" or "INVALID" => "failed",
                        _ => "processing",
                    };
                }
                break;

            case "beta.group_ready":
                if (M("head_sha") is { } bg)
                {
                    var ch = Chain(bg);
                    ch.GroupName = M("group_name");
                    ch.GroupExternal = M("group_type") == "external";
                    ch.BetaReview = M("beta_review_state");
                    // Grup ilişkisi geçerli olmayan build'e "hazır" denmez; Apple doğrulayınca yeniden gelir.
                    ch.Group = ch.Apple == "valid" ? "ready" : "waiting";
                }
                break;
        }

        if (Events.EventTypes.Meaningful.Contains(e.Type))
            s.LastMeaningful = new LastEvent(e.Seq, e.Type, e.FromActorId, e.ToActorId, workItemId, e.EvidenceRef, e.OccurredAt);

        return s;
    }
}
