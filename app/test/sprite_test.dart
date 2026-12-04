import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:relay/data/models.dart';
import 'package:relay/widgets/office_stage.dart';
import 'package:relay/widgets/sprite_anim.dart';

void main() {
  final set = SpriteSet.parse('assets/ofis/ada', File('assets/ofis/ada/animasyon.json').readAsStringSync());

  test('animasyon.json: her kare ve sabit kare pakette var', () {
    for (final f in set.allFiles) {
      expect(File(set.path(f)).existsSync(), isTrue, reason: f);
    }
    expect(set.desk.dy, closeTo(984 / 1024, 1e-9));
  });

  test('döngü başa sarar, karar bir kez oynayıp son karede kalır', () {
    final typing = set.states['typing']!;
    expect(typing.frameAt(0), 'ada_yaziyor_1.png');
    expect(typing.frameAt(130), 'ada_yazi_ara.png');
    expect(typing.frameAt(typing.total + 135), 'ada_yazi_ara.png');
    final decision = set.states['decision']!;
    expect(decision.frameAt(decision.total * 5), decision.files.last);
    expect(set.states['stopped']!.frameAt(99999), 'ada_durdu.png');
  });

  test('ekip paketi: Efe, Deniz, Mert ve Sen kareleri eksiksiz, bekleme sabit', () {
    final src = File('assets/ofis/ekip.json').readAsStringSync();
    for (final c in ['efe', 'deniz', 'mert', 'sen']) {
      final s = SpriteSet.parse('assets/ofis/$c', src, character: c);
      for (final f in s.allFiles) {
        expect(File(s.path(f)).existsSync(), isTrue, reason: f);
      }
      expect(s.states['idle']!.playback, 'hold');
      expect(s.walking.dy, closeTo(964 / 1024, 1e-9));
    }
  });

  test('masa yerleri ve oda görselleri ekip.json ile aynı', () {
    final room = (jsonDecode(File('assets/ofis/ekip.json').readAsStringSync()) as Map)['room'] as Map;
    const who = {'lead': 'ada', 'dev': 'efe', 'review': 'deniz', 'release': 'mert', 'owner': 'sen'};
    final anchors = room['suggestedDeskAnchorsPx'] as Map;
    for (final e in who.entries) {
      final a = anchors[e.value] as List;
      expect(deskPositions[e.key]!.dx, closeTo((a[0] as num) / 2000, 1e-6), reason: e.key);
      expect(deskPositions[e.key]!.dy, closeTo((a[1] as num) / 1600, 1e-6), reason: e.key);
    }
    for (final f in ['oda.jpg', 'oda_sunum_acik.jpg', 'masa_bos.png']) {
      expect(File('assets/ofis/oda/$f').existsSync(), isTrue, reason: f);
    }
  });

  test('poz → durum eşlemesi', () {
    expect(spriteState(Pose.typing), 'typing');
    expect(spriteState(Pose.raisingHand), 'decision');
    expect(spriteState(Pose.unknown), 'idle');
    expect(spriteState(Pose.stopped), 'stopped');
  });

  test('masayı aktif thread belirler; masa yetmezse sahne uzaklaşır', () {
    Snapshot snap(int n, {bool owner = false}) => Snapshot(
          projectId: 'p', projectName: 'p', sprintLabel: null, lastVerifiedAt: null, highWaterSeq: 0, cursor: '',
          role: 'owner', agentStates: const {}, workItems: const [], sprint: null, decisions: const [], demos: const [],
          evidence: const {}, releases: const [], lastMeaningfulSeq: null,
          actors: [
            if (owner) Actor('sen', 'Sen', 'owner', 'owner', null),
            Actor('claude-bitti', 'Claude bitti', 'agent', null, 'bun'),
            for (var i = 0; i < n; i++) Actor('claude-$i', 'Claude $i', 'agent', 'aktif', 'bun'),
          ],
        );
    final five = seatingOf(snap(5));
    expect(five.scale, 1);
    expect(five.at.length, 5, reason: 'biten thread oturmaz');
    expect(five.at.values.toSet(), deskPositions.values.toSet());
    final withOwner = seatingOf(snap(4, owner: true));
    expect(withOwner.at['sen'], deskPositions['owner']);
    final six = seatingOf(snap(6));
    expect(six.zoomed, isTrue);
    expect(six.at.length, 6);
    expect(six.at.values.toSet().length, 6, reason: 'iki thread aynı yere oturmaz');
    final many = seatingOf(snap(14, owner: true));
    expect(many.at.length, 15);
    expect(many.scale, lessThan(six.scale));
  });
}
