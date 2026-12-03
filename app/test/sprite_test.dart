import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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

  test('poz → durum eşlemesi', () {
    expect(spriteState(Pose.typing), 'typing');
    expect(spriteState(Pose.raisingHand), 'decision');
    expect(spriteState(Pose.unknown), 'idle');
    expect(spriteState(Pose.stopped), 'stopped');
  });
}
