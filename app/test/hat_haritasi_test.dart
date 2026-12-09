import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay/data/lines.dart';
import 'package:relay/data/models.dart';
import 'package:relay/screens/board_screen.dart';
import 'package:relay/widgets/line_map.dart';

/// Hat haritası (2026-12-04): durak yalnız kanıtla ilerler; sıra seni bekleyen, takılan, çalışan, biten.
void main() {
  Snapshot snap({
    Map<String, dynamic> prs = const {},
    List<ReleaseChain> releases = const [],
    List<Actor> actors = const [],
    List<Decision> decisions = const [],
    Map<String, Evidence> evidence = const {},
  }) =>
      Snapshot(
        projectId: 'p', projectName: 'Relay', sprintLabel: null, lastVerifiedAt: null, highWaterSeq: 0, cursor: '',
        role: 'owner', actors: actors, agentStates: const {}, workItems: const [], sprint: null, decisions: decisions,
        demos: const [], evidence: evidence, releases: releases, lastMeaningfulSeq: null,
        raw: {'state': {'prs': prs}},
      );

  test('PR ve CI kanıtı durağı belirler, sıra sabit', () {
    final s = snap(
      prs: {
        'pr:1': {'state': 'open', 'head_sha': 'a'},
        'pr:2': {'state': 'open', 'head_sha': 'b'},
        'pr:3': {'state': 'merged', 'head_sha': 'c', 'merge_sha': 'd'},
        'pr:4': {'state': 'open', 'head_sha': 'e'},
      },
      releases: [
        ReleaseChain('a', {'ci': 'running'}),
        ReleaseChain('b', {'ci': 'failure'}),
        ReleaseChain('d', {'ci': 'success', 'apple': 'valid', 'ready_for_test': true, 'last_seq': 9}),
        ReleaseChain('e', {'ci': 'success', 'ci_at': '2026-12-04T09:00:00Z'}),
      ],
      evidence: {'pr:1': Evidence('pr:1', 'pr', 'PR #1 · Ofis düzeni', null)},
      actors: [
        Actor('claude-x', 'Claude x', 'agent', 'aktif', null, activity: const {'note': 'Hatları çiziyorum', 'target': 'app/lib/a.dart'}, activityAt: DateTime(2026, 12, 4)),
        // Sinyalsiz masa hatta girmez.
        Actor('mert', 'Mert', 'release', 'release', null),
      ],
    );
    final l = workLinesOf(s);
    expect([for (final x in l) x.state], [LineState.waiting, LineState.stuck, LineState.active, LineState.active, LineState.done]);
    final byId = {for (final x in l) x.id: x};
    expect(byId['pr:1']!.title, 'Ofis düzeni');
    expect(byId['pr:1']!.stop, 2);
    expect(byId['pr:2']!.word, 'CI kırmızı');
    expect(byId['pr:3']!.stop, 4);
    expect(byId['pr:4']!.word, 'birleştirme bekliyor');
    expect(byId['actor:claude-x']!.title, 'Hatları çiziyorum');
    expect(byId['actor:claude-x']!.stop, 0);
    expect(linesSummary(l), '1 iş seni bekliyor, 1 iş takıldı, 2 iş ilerliyor.');
    expect([for (final (x, _) in mergeWaiting(s)) x.id], ['pr:4']); // Pano şeridi: yalnız yeşil açık PR
    expect(mergeWaiting(s).single.$2, DateTime.utc(2026, 12, 4, 9).toLocal()); // ne zamandır bekliyor (tur 17)
  });

  test('izin bekleyen thread en üstte, araç adıyla; tur bitince cevabını bekliyor', () {
    final l = workLinesOf(snap(actors: [
      Actor('claude-a', 'Claude a', 'agent', 'aktif', null, activity: const {'waiting': 'permission', 'waiting_tool': 'Bash'}),
      Actor('claude-b', 'Claude b', 'agent', 'aktif', null, activity: const {'waiting': 'input'}),
      Actor('claude-c', 'Claude c', 'agent', 'aktif', null, activity: const {'waiting': 'none', 'tool': 'Edit'}, activityAt: DateTime(2026, 12, 5)),
    ]));
    expect([for (final x in l) x.word], ['iznini bekliyor: Bash', 'cevabını bekliyor', 'yazıyor']);
    expect(l.first.state, LineState.waiting);
    expect(linesSummary(l), '2 iş seni bekliyor, 1 iş ilerliyor.');
  });

  test('bekleme süresi: bir dakikadan kısa yazılmaz, sonra dk ve sa', () {
    final at = DateTime(2026, 12, 6, 6);
    final a = Actor('claude-a', 'Claude a', 'agent', 'aktif', null, activity: const {'waiting': 'input'}, activityAt: at);
    expect(a.waitedFor(at.add(const Duration(seconds: 40))), isNull);
    expect(a.waitedFor(at.add(const Duration(minutes: 12))), '12 dk');
    expect(a.waitedFor(at.add(const Duration(minutes: 130))), '2 sa');
    expect(Actor('b', 'b', 'agent', 'aktif', null, activityAt: at).waitedFor(at.add(const Duration(hours: 1))), isNull);
  });

  test('Pano: üzerinde çalışılan uygulama yalnız kanıtla, sinyalsiz masa sakin', () {
    final now = DateTime(2026, 12, 6, 17);
    Actor a(String k, {Map<String, dynamic> act = const {}, DateTime? at}) => Actor(k, k, 'agent', 'aktif', null, activity: act, activityAt: at);
    expect(isWorkedOn(snap(actors: [a('x'), Actor('o', 'o', 'owner', 'onay', null, activityAt: now)]), now), isFalse);
    expect(isWorkedOn(snap(actors: [a('x', at: now.subtract(const Duration(hours: 2)))]), now), isFalse);
    expect(isWorkedOn(snap(actors: [a('x', at: now.subtract(const Duration(minutes: 5)))]), now), isTrue);
    expect(isWorkedOn(snap(actors: [a('x', act: const {'waiting': 'input'}, at: now.subtract(const Duration(hours: 3)))]), now), isTrue);
    expect(isWorkedOn(null, now), isFalse);
  });

  test('bugün biten: yalnız bugün birleşen ve anı olan PR, en yeni önce', () {
    final now = DateTime(2026, 12, 6, 17);
    final l = mergedToday(snap(prs: {
      'pr:1': {'state': 'merged', 'merged_at': DateTime(2026, 12, 6, 9).toUtc().toIso8601String()},
      'pr:2': {'state': 'merged', 'merged_at': DateTime(2026, 12, 6, 15).toUtc().toIso8601String()},
      'pr:3': {'state': 'merged', 'merged_at': DateTime(2026, 12, 5, 23).toUtc().toIso8601String()},
      'pr:4': {'state': 'merged'},
      'pr:5': {'state': 'open'},
    }, evidence: {'pr:2': Evidence('pr:2', 'pr', 'PR #2 · Ofis', null)}), now);
    expect(l, ['PR #2 · Ofis', 'pr:1']);
  });

  test('Apple bir saati geçince süresi yazılır', () {
    Snapshot at(String appleAt) => snap(
          prs: {'pr:7': {'state': 'merged', 'head_sha': 'h', 'merge_sha': 'm'}},
          releases: [ReleaseChain('m', {'ci': 'success', 'apple': 'processing', 'apple_at': appleAt})],
        );
    final now = DateTime.utc(2026, 12, 9, 12);
    expect(workLinesOf(at('2026-12-09T11:30:00Z'), now: now).single.word, 'Apple işliyor');
    expect(workLinesOf(at('2026-12-09T09:00:00Z'), now: now).single.word, 'Apple işliyor · 3 sa');
  });

  test('bağsız açık karar Onay durağında kendi hattı olur', () {
    final d = Decision(id: 'd1', question: 'Yayınlayalım mı?', recommendation: 'Evet', options: const [], status: 'open', version: 1);
    final l = workLinesOf(snap(decisions: [d]));
    expect(l.single.stop, 3);
    expect(l.single.state, LineState.waiting);
  });

  testWidgets('hat ekran okuyucuya tek cümle, büyük metinde taşmaz', (t) async {
    const line = WorkLine(id: 'x', title: 'Çok uzun bir iş başlığı ki iki satıra sarsın ve yine de taşmasın', subtitle: 'PR #9', stop: 4, state: LineState.stuck, word: 'Apple reddetti');
    await t.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(2), disableAnimations: true),
        child: Scaffold(body: ListView(children: [const LineStopsHeader(), LineTile(line: line, pulse: kAlwaysDismissedAnimation, onTap: () {})])),
      ),
    ));
    expect(t.takeException(), isNull);
    expect(find.bySemanticsLabel(RegExp('^Takıldı\\. .*Test aşamasında, Apple reddetti')), findsOneWidget);
    expect(t.getSize(find.byType(LineTile)).height, greaterThanOrEqualTo(44));
  });
}
