using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Api.Events;

/// <summary>Kaynaktan gelen, normalize edilmiş olay (şartname §07). Workspace/proje burada yok:
/// onlar kimlikten (integration + project_source) eşlenir, istemci beyanı yetki vermez.</summary>
public sealed record EventInput(
    int SchemaVersion,
    string Source,
    string SourceEventId,
    string Type,
    DateTimeOffset OccurredAt,
    string? WorkItemId = null,
    string? SourceSessionId = null,
    string? FromActorId = null,
    string? ToActorId = null,
    string? CausationId = null,
    string? CorrelationId = null,
    string? EvidenceRef = null,
    JsonObject? Metadata = null);

public sealed record IngestScope(Guid WorkspaceId, Guid ProjectId, Guid IntegrationId);

public static class EventTypes
{
    public static readonly HashSet<string> All = new(StringComparer.Ordinal)
    {
        "session.started", "session.ended",
        "agent.started", "agent.stopped",
        "work.consult_requested", "work.consult_answered",
        "work.handoff_confirmed",
        "review.requested", "review.completed",
        "owner.decision_requested", "owner.decision_recorded", "owner.decision_applied",
        "demo.ready", "demo.accepted", "demo.revision_requested",
        "pr.opened", "pr.merged",
        "ci.queued", "ci.running", "ci.completed",
        "build.uploaded", "build.processing",
        "beta.group_ready",
    };

    // Köprü türüne göre izinli olaylar. Claude köprüsü yayın durumu bildiremez; CI manifesti
    // ajan/devir bildiremez. Karar kaydı ve demo kabulü yalnız Relay'in kendisinden gelir.
    public static readonly HashSet<string> ClaudeBridge = new(StringComparer.Ordinal)
    {
        "session.started", "session.ended", "agent.started", "agent.stopped",
        "work.consult_requested", "work.consult_answered", "work.handoff_confirmed",
        "review.requested", "review.completed",
        "owner.decision_requested", "owner.decision_applied", "demo.ready",
    };

    public static readonly HashSet<string> CiManifest = new(StringComparer.Ordinal)
    {
        "build.uploaded", "build.processing", "beta.group_ready",
    };

    // Codex MVP: oturum linki + PR eşlemesi (§06). CLI listesinden danışma/devir çıkarılmaz, o yüzden yalnız oturum.
    public static readonly HashSet<string> CodexLink = new(StringComparer.Ordinal)
    {
        "session.started", "session.ended",
    };

    // Ofiste hareket üreten anlamlı olaylar (§04). Yaşam döngüsü olayları listede kalır,
    // tek başına yürüyüş/devir çizmez.
    public static readonly HashSet<string> Meaningful = new(StringComparer.Ordinal)
    {
        "work.consult_requested", "work.handoff_confirmed", "owner.decision_requested", "demo.ready",
    };
}

public static class EventValidation
{
    public const int MaxIdLength = 200;
    public const int MaxMetadataBytes = 8 * 1024;

    // Ajan transkripti, prompt ve araç girdisi alınmaz (§06, §09). Gelse de yazılmaz.
    static readonly string[] ForbiddenMetadataKeys =
        { "transcript", "transcript_path", "prompt", "tool_input", "tool_response", "messages", "content", "diff" };

    public static string? Validate(EventInput e)
    {
        if (e.SchemaVersion != 1) return "schema_version desteklenmiyor";
        if (!EventTypes.All.Contains(e.Type)) return "type bilinmiyor";
        if (string.IsNullOrWhiteSpace(e.SourceEventId)) return "source_event_id gerekli";
        foreach (var v in new[] { e.Source, e.SourceEventId, e.WorkItemId, e.SourceSessionId, e.FromActorId,
                     e.ToActorId, e.CausationId, e.CorrelationId, e.EvidenceRef })
            if (v is { Length: > MaxIdLength }) return "alan çok uzun";
        if (e.OccurredAt > DateTimeOffset.UtcNow.AddMinutes(10)) return "occurred_at gelecekte";
        if (e.Metadata is not null && System.Text.Encoding.UTF8.GetByteCount(e.Metadata.ToJsonString()) > MaxMetadataBytes)
            return "metadata çok büyük";
        return null;
    }

    public static JsonObject CleanMetadata(JsonObject? m)
    {
        var clean = m is null ? new JsonObject() : (JsonObject)m.DeepClone();
        foreach (var k in ForbiddenMetadataKeys) clean.Remove(k);
        return clean;
    }

}

public static class Json
{
    public static readonly JsonSerializerOptions Options = new(JsonSerializerDefaults.Web)
    {
        PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower,
        DictionaryKeyPolicy = null,
        DefaultIgnoreCondition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull,
    };
}
