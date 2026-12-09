// Sunucu sözleşmesinin (docs/sartname-0.1.md §07, Ek A) istemci karşılığı.
// Karar kaydı (2026-12-02): istemcide ikinci bir reducer yok. Durum sunucunun projection'ından
// (snapshot.state) okunur; istemci yalnız olay listesini tutar ve görsel tekrar oynatmayı yönetir.

typedef Json = Map<String, dynamic>;

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;

class Actor {
  Actor(this.key, this.name, this.role, this.desk, this.silhouette, {this.activity = const {}, this.activityAt, this.pendingNotes = 0});
  final String key, name, role;
  final String? desk, silhouette;

  /// Köprünün son bildirdiği canlı iş (2026-12-04, seçenek B): tool, target, commit, note. Konuşma metni yok.
  final Json activity;
  final DateTime? activityAt;
  final int pendingNotes;
  String? get note => activity['note'] as String?;
  /// Thread kullanıcıdan bir şey bekliyor mu (2026-12-05): 'permission' (izin) ya da 'input' (cevap, tur bitti). Yoksa null.
  String? get waiting => switch (activity['waiting']) { 'permission' => 'permission', 'input' => 'input', _ => null };
  String? get waitingTool => activity['waiting_tool'] as String?;
  /// Ekranda tek ifade: "izin bekliyor: Bash", "cevabını bekliyor".
  String? get waitingLabel => switch (waiting) {
        'permission' => waitingTool == null ? 'iznini bekliyor' : 'iznini bekliyor: $waitingTool',
        'input' => 'cevabını bekliyor',
        _ => null,
      };

  /// Bekleme ne kadar sürdü (tur 3, 2026-12-06): "12 dk", "2 sa". Bir dakikadan kısa ya da zaman yoksa null;
  /// bekleme sinyali activity_at'i yazar, sonraki araç sinyali beklemeyi kaldırır, yani süre beklemenin kendisidir.
  String? waitedFor([DateTime? now]) {
    if (waiting == null || activityAt == null) return null;
    final m = (now ?? DateTime.now()).difference(activityAt!).inMinutes;
    return m < 1 ? null : m < 60 ? '$m dk' : '${m ~/ 60} sa';
  }

  /// Etiket + süre: "iznini bekliyor: Bash · 12 dk".
  String? get waitingLong => waitingLabel == null ? null : [waitingLabel!, ?waitedFor()].join(' · ');
  factory Actor.fromJson(Json j) => Actor(j['actor_key'], j['display_name'], j['role'], j['desk'], j['silhouette'],
      activity: (j['activity'] as Map?)?.cast<String, dynamic>() ?? const {},
      activityAt: _date(j['activity_at']),
      pendingNotes: (j['pending_notes'] as num?)?.toInt() ?? 0);
}

/// Ajan ekseni: unknown | active | completed | interrupted. Sinyal yoksa "Bilinmiyor".
class AgentState {
  AgentState(this.state, this.workItemId, this.lastSignalAt);
  final String state;
  final String? workItemId;
  final DateTime? lastSignalAt;
  factory AgentState.fromJson(Json j) =>
      AgentState(j['state'] ?? 'unknown', j['work_item_id'], _date(j['last_signal_at']));
  static final unknown = AgentState('unknown', null, null);
}

class WorkItem {
  WorkItem({
    required this.id,
    required this.title,
    required this.priority,
    required this.status,
    this.assignee,
    this.holder,
    this.size,
    this.dependsOn = const [],
    this.inSprint = false,
  });
  final String id, title, status;
  final int priority;
  final String? assignee, holder, size;
  final List<String> dependsOn;
  final bool inSprint;
  factory WorkItem.fromJson(Json j) => WorkItem(
        id: j['id'],
        title: j['title'],
        priority: j['priority'] ?? 3,
        status: j['status'] ?? 'backlog',
        assignee: j['assignee'],
        holder: j['holder_actor_id'],
        size: j['size'],
        dependsOn: ((j['depends_on'] as List?) ?? const []).cast<String>(),
        inSprint: j['sprint_id'] != null,
      );
}

class ScopeChange {
  ScopeChange(this.at, this.planned, this.reason);
  final DateTime? at;
  final int planned;
  final String reason;
}

class Sprint {
  Sprint(this.label, this.goal, this.startsOn, this.endsOn, this.planned, this.history);
  final String label, goal;
  final DateTime startsOn, endsOn;
  final int? planned;
  final List<ScopeChange> history;
  factory Sprint.fromJson(Json j) => Sprint(
        j['label'],
        j['goal'],
        DateTime.parse(j['starts_on']),
        DateTime.parse(j['ends_on']),
        j['planned'],
        [
          for (final h in (j['scope_history'] as List? ?? const []))
            ScopeChange(_date(h['changed_at']), h['planned'], h['reason']),
        ],
      );
}

class DecisionOption {
  DecisionOption(this.id, this.label);
  final String id, label;
}

/// Karar ekseni: open | recorded | forwarded | applied | expired. Kayıt, iletim ve uygulama ayrı.
class Decision {
  Decision({
    required this.id,
    required this.question,
    required this.recommendation,
    required this.options,
    required this.status,
    required this.version,
    this.impact,
    this.pendingStep,
    this.basis,
    this.chosen,
    this.workItemId,
  });
  final String id, question, recommendation, status;
  final String? impact, pendingStep, basis, chosen, workItemId;
  final List<DecisionOption> options;
  final int version;
  bool get isOpen => status == 'open';
  factory Decision.fromJson(Json j) => Decision(
        id: j['id'],
        question: j['question'],
        recommendation: j['recommendation'],
        impact: j['impact'],
        pendingStep: j['pending_step'],
        basis: j['basis'],
        status: j['status'],
        version: j['version'],
        chosen: j['chosen_option'],
        workItemId: j['work_item_id'],
        options: [for (final o in (j['options'] as List)) DecisionOption(o['id'], o['label'])],
      );
  Decision copyWith({String? status, int? version, String? chosen}) => Decision(
        id: id,
        question: question,
        recommendation: recommendation,
        options: options,
        status: status ?? this.status,
        version: version ?? this.version,
        impact: impact,
        pendingStep: pendingStep,
        basis: basis,
        chosen: chosen ?? this.chosen,
        workItemId: workItemId,
      );
}

class Demo {
  Demo(this.id, this.whatChanged, this.testSteps, this.buildRef, this.prRef, this.status, this.version);
  final String id, whatChanged, testSteps, status;
  final String? buildRef, prRef;
  final int version;
  factory Demo.fromJson(Json j) => Demo(j['id'], j['what_changed'], j['test_steps'], j['build_ref'],
      j['pr_ref'], j['status'], j['version']);
}

class Evidence {
  Evidence(this.ref, this.kind, this.label, this.url);
  final String ref, kind, label;
  final String? url;
}

/// Yayın zinciri (§03 Yayınlar). "Teste hazır" yalnız sunucunun ready_for_test'i.
class ReleaseChain {
  ReleaseChain(this.sha, this.json);
  final String sha;
  final Json json;
  String? get pr => json['pr'];
  String get ci => json['ci'] ?? 'none';
  String get apple => json['apple'] ?? 'none';
  String get group => json['group'] ?? 'unknown';
  String? get groupName => json['group_name'];
  bool get groupExternal => json['group_external'] == true;
  String? get betaReview => json['beta_review'];
  String? get build => json['build_number'];
  String? get version => json['marketing_version'];
  String? get ciRunId => json['ci_run_id'];
  DateTime? get ciAt => DateTime.tryParse(json['ci_at'] as String? ?? '')?.toLocal();
  DateTime? get appleAt => DateTime.tryParse(json['apple_at'] as String? ?? '')?.toLocal();
  bool get readyForTest => json['ready_for_test'] == true;
  /// Apple durumu Relay'in kendi App Store Connect okumasından mı (true), CI beyanından mı (false).
  bool get appleVerified => json['apple_verified'] == true;
  int get lastSeq => json['last_seq'] ?? 0;
}

class RelayEvent {
  RelayEvent({
    required this.seq,
    required this.id,
    required this.source,
    required this.type,
    required this.occurredAt,
    required this.receivedAt,
    required this.late,
    required this.metadata,
    this.workItemId,
    this.from,
    this.to,
    this.evidenceRef,
    this.causationId,
  });
  final int seq;
  final String id, source, type;
  final DateTime occurredAt, receivedAt;
  final bool late;
  final Json metadata;
  final String? workItemId, from, to, evidenceRef, causationId;

  factory RelayEvent.fromJson(Json j) => RelayEvent(
        seq: j['seq'],
        id: j['id'],
        source: j['source'],
        type: j['type'],
        occurredAt: _date(j['occurred_at'])!,
        receivedAt: _date(j['received_at'])!,
        late: j['late'] == true,
        metadata: (j['metadata'] as Map?)?.cast<String, dynamic>() ?? const {},
        workItemId: j['work_item_id'],
        from: j['from_actor_id'],
        to: j['to_actor_id'],
        evidenceRef: j['evidence_ref'],
        causationId: j['causation_id'],
      );

  Json toJson() => {
        'seq': seq,
        'id': id,
        'source': source,
        'type': type,
        'occurred_at': occurredAt.toUtc().toIso8601String(),
        'received_at': receivedAt.toUtc().toIso8601String(),
        'late': late,
        'metadata': metadata,
        'work_item_id': workItemId,
        'from_actor_id': from,
        'to_actor_id': to,
        'evidence_ref': evidenceRef,
        'causation_id': causationId,
      };

  /// Ofiste hareket üreten olaylar (§04). Diğerleri listede kalır.
  bool get meaningful => const {
        'work.consult_requested',
        'work.handoff_confirmed',
        'owner.decision_requested',
        'demo.ready',
      }.contains(type);

  bool get lifecycle => type.startsWith('session.') || type.startsWith('agent.') ||
      type == 'ci.queued' || type == 'ci.running';

  /// Kaynağı imzalı/kimlikli bir sağlayıcı (GitHub webhook, CI manifesti) ise "Doğrulandı".
  bool get verified => source == 'github' || source == 'ci_manifest';
  bool get manuallyMatched => metadata['manual_match'] == true;
}

class Snapshot {
  Snapshot({
    required this.projectId,
    required this.projectName,
    required this.sprintLabel,
    required this.lastVerifiedAt,
    required this.highWaterSeq,
    required this.cursor,
    required this.role,
    required this.actors,
    required this.agentStates,
    required this.workItems,
    required this.sprint,
    required this.decisions,
    required this.demos,
    required this.evidence,
    required this.releases,
    required this.lastMeaningfulSeq,
    this.raw = const {},
  });

  /// Sunucunun gönderdiği ham gövde; çevrimdışı önbellek bunu saklar.
  final Json raw;

  final String projectId, projectName, cursor, role;
  final String? sprintLabel;
  final DateTime? lastVerifiedAt;
  final int highWaterSeq;
  final int? lastMeaningfulSeq;
  final List<Actor> actors;
  final Map<String, AgentState> agentStates;
  final List<WorkItem> workItems;
  final Sprint? sprint;
  final List<Decision> decisions;
  final List<Demo> demos;
  final Map<String, Evidence> evidence;
  final List<ReleaseChain> releases;

  Actor? actor(String? key) {
    if (key == null) return null;
    for (final a in actors) {
      if (a.key == key) return a;
    }
    return null;
  }

  String actorName(String? key) {
    if (key == null) return '';
    final a = actor(key);
    if (a != null) return a.name;
    // GitHub kullanıcısı ya da tanımsız aktör: anahtarı okunur göster, uydurma ad verme.
    return key.startsWith('gh:') ? key.substring(3) : key.split('/').last;
  }

  Decision? get openDecision {
    for (final d in decisions) {
      if (d.isOpen) return d;
    }
    return null;
  }

  Demo? get readyDemo {
    for (final d in demos) {
      if (d.status == 'ready') return d;
    }
    return null;
  }

  factory Snapshot.fromJson(Json j) {
    final state = (j['state'] as Map?)?.cast<String, dynamic>() ?? const {};
    final p = j['project'] as Map<String, dynamic>;
    final rel = (state['releases'] as Map?)?.cast<String, dynamic>() ?? const {};
    final releases = [for (final e in rel.entries) ReleaseChain(e.key, (e.value as Map).cast<String, dynamic>())]
      ..sort((a, b) => b.lastSeq.compareTo(a.lastSeq));
    return Snapshot(
      projectId: p['id'],
      projectName: p['name'],
      sprintLabel: p['sprint_label'],
      lastVerifiedAt: _date(p['last_verified_at']),
      highWaterSeq: j['high_water_seq'] ?? 0,
      cursor: j['cursor'] ?? '',
      role: j['role'] ?? 'viewer',
      actors: [for (final a in (j['actors'] as List? ?? const [])) Actor.fromJson(a)],
      agentStates: {
        for (final e in ((state['actors'] as Map?) ?? const {}).entries)
          e.key as String: AgentState.fromJson((e.value as Map).cast<String, dynamic>()),
      },
      workItems: [for (final w in (j['work_items'] as List? ?? const [])) WorkItem.fromJson(w)],
      sprint: j['sprint'] == null ? null : Sprint.fromJson(j['sprint']),
      decisions: [for (final d in (j['decisions'] as List? ?? const [])) Decision.fromJson(d)],
      demos: [for (final d in (j['demos'] as List? ?? const [])) Demo.fromJson(d)],
      evidence: {
        for (final e in (j['evidence'] as List? ?? const []))
          e['ref'] as String: Evidence(e['ref'], e['kind'], e['label'], e['url']),
      },
      releases: releases,
      lastMeaningfulSeq: (state['last_meaningful'] as Map?)?['seq'],
      raw: j,
    );
  }
}

/// /v1/me/projects satırı.
class ProjectSummary {
  ProjectSummary(this.json);
  final Json json;
  String get id => json['id'].toString();
  String get name => json['name'] ?? '';
  String? get sprintLabel => json['sprint_label'];
  String get role => json['role'] ?? 'viewer';
  int get openDecisions => (json['open_decisions'] as num?)?.toInt() ?? 0;
  DateTime? get lastVerifiedAt => DateTime.tryParse(json['last_verified_at']?.toString() ?? '')?.toLocal();

  /// Sahip Pano'dan gizlediyse (olaylar yine yazılır).
  bool get hidden => json['hidden'] == true;
}

/// Anahtarsız bağlanan yapay zekâ istemcisi (akış A): bekleyen ya da onaylı.
class BridgeClient {
  BridgeClient(this.json);
  final Json json;
  String get id => json['id'].toString();
  String get label => json['label'] ?? 'Yapay zekâ istemcisi';
  String? get repo => json['repo'];
  bool get pending => json['status'] == 'pending';
  DateTime? get lastSeen => DateTime.tryParse(json['last_seen']?.toString() ?? '')?.toLocal();
}

/// Projeye bağlı veri kaynağı (GitHub, Claude köprüsü, CI manifesti, Codex, Apple, Relay).
class SourceInfo {
  SourceInfo(this.json);
  final Json json;
  String get id => json['id'];
  String get kind => json['kind'];
  String get name => json['name'] ?? '';
  bool get active => json['status'] == 'active';
  bool get revocable => json['revocable'] == true && active;
  DateTime? get lastEventAt => DateTime.tryParse(json['last_event_at'] ?? '')?.toLocal();
}

class NotificationPrefs {
  const NotificationPrefs({
    this.enabled = false,
    this.decisions = true,
    this.demos = true,
    this.failures = false,
    this.quietStart,
    this.quietEnd,
    this.hideDetails = true,
    this.subscribed = false,
    this.lastError,
  });
  factory NotificationPrefs.fromJson(Json j) => NotificationPrefs(
        enabled: j['enabled'] == true,
        decisions: j['decisions'] != false,
        demos: j['demos'] != false,
        failures: j['failures'] == true,
        quietStart: j['quiet_start'],
        quietEnd: j['quiet_end'],
        hideDetails: j['hide_details'] != false,
        subscribed: j['subscribed'] == true,
        lastError: j['last_error'],
      );
  final bool enabled, decisions, demos, failures, hideDetails, subscribed;
  final String? quietStart, quietEnd, lastError;

  NotificationPrefs copyWith({bool? enabled, bool? decisions, bool? demos, bool? failures, bool? hideDetails,
          Object? quietStart = _same, Object? quietEnd = _same, bool? subscribed}) =>
      NotificationPrefs(
        enabled: enabled ?? this.enabled,
        decisions: decisions ?? this.decisions,
        demos: demos ?? this.demos,
        failures: failures ?? this.failures,
        hideDetails: hideDetails ?? this.hideDetails,
        quietStart: identical(quietStart, _same) ? this.quietStart : quietStart as String?,
        quietEnd: identical(quietEnd, _same) ? this.quietEnd : quietEnd as String?,
        subscribed: subscribed ?? this.subscribed,
        lastError: lastError,
      );
}

const _same = Object();

class DeadLetters {
  DeadLetters(this.json);
  final Json json;
  int get dead => (json['dead'] as num?)?.toInt() ?? 0;
  String? get lastError => json['last_error'];
  int? get oldestPendingSeconds => (json['oldest_pending_seconds'] as num?)?.toInt();
}
