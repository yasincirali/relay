import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay/data/models.dart';
import 'package:relay/widgets/cards.dart';

/// Canlı iş ve araya girme (2026-12-04): karakter kartı thread'in notunu, son adımını gösterir;
/// not alanı yalnız sahibe ve yalnız thread karakterine açılır.
void main() {
  Snapshot snap(String role, Actor a) => Snapshot(
        projectId: 'p', projectName: 'Relay', sprintLabel: null, lastVerifiedAt: null, highWaterSeq: 0, cursor: '',
        role: role, actors: [a], agentStates: const {}, workItems: const [], sprint: null, decisions: const [],
        demos: const [], evidence: const {}, releases: const [], lastMeaningfulSeq: null,
      );
  final claude = Actor('claude-bc9c7f', 'Claude bc9c7f', 'agent', 'aktif', 'bun',
      activity: const {'tool': 'Edit', 'target': 'app/lib/x.dart', 'commit': 'Ofis masaları', 'note': 'Ofis masalarını düzeltiyorum'},
      pendingNotes: 1);

  Future<void> open(WidgetTester t, Snapshot s) async {
    await t.pumpWidget(ProviderScope(
      child: MaterialApp(home: Builder(builder: (c) => TextButton(onPressed: () => showAgentSheet(c, s, s.actors.first, const []), child: const Text('aç')))),
    ));
    await t.tap(find.text('aç'));
    await t.pumpAndSettle();
  }

  testWidgets('sahip: not, son adım ve not alanı görünür', (t) async {
    await open(t, snap('owner', claude));
    expect(find.text('Ofis masalarını düzeltiyorum'), findsOneWidget);
    expect(find.textContaining('Edit · app/lib/x.dart'), findsOneWidget);
    expect(find.text('Ofis masaları'), findsOneWidget);
    expect(find.text("Thread'e not yaz"), findsOneWidget);
    expect(find.text('1 not iletilmeyi bekliyor'), findsOneWidget);
    expect(t.getSize(find.widgetWithText(FilledButton, 'Gönder')).height, greaterThanOrEqualTo(44));
  });

  testWidgets('izleyici not yazamaz', (t) async {
    await open(t, snap('viewer', claude));
    expect(find.text('Ofis masalarını düzeltiyorum'), findsOneWidget);
    expect(find.text("Thread'e not yaz"), findsNothing);
  });
}
