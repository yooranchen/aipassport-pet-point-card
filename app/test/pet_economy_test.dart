import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/protocol.dart';

void main() {
  group('PetStage 喂养新口径（固定 5 分 / +5，每段 20 次）', () {
    test('蛋、幼体、成长体每次消耗 5 分，进阶体不可喂养（0）', () {
      expect(PetStage.feedCost(PetStage.egg), 5);
      expect(PetStage.feedCost(PetStage.baby), 5);
      expect(PetStage.feedCost(PetStage.growing), 5);
      expect(PetStage.feedCost(PetStage.advanced), 0);
    });

    test('蛋、幼体、成长体每次 +5 经验，进阶体为 0', () {
      expect(PetStage.feedXp(PetStage.egg), 5);
      expect(PetStage.feedXp(PetStage.baby), 5);
      expect(PetStage.feedXp(PetStage.growing), 5);
      expect(PetStage.feedXp(PetStage.advanced), 0);
    });

    test('每段目标都是 100，即 20 次喂养养满', () {
      for (final stage in <int>[
        PetStage.egg,
        PetStage.baby,
        PetStage.growing,
      ]) {
        expect(PetStage.stageGoal(stage), 100, reason: 'stage=$stage');
        final feeds = PetStage.stageGoal(stage) ~/ PetStage.feedXp(stage);
        expect(feeds, 20, reason: 'stage=$stage');
      }
      // 三段共 60 次、300 分养到进阶体。
      const totalFeeds = 20 * 3;
      expect(totalFeeds * PetStage.feedCost(PetStage.growing), 300);
    });

    test('蛋阶段温暖推算为 min(100, feedCount * 5)，20 次封顶', () {
      int warmthOf(int feedCount) {
        const goal = 100;
        return feedCount * PetStage.feedXp(PetStage.egg) > goal
            ? goal
            : feedCount * PetStage.feedXp(PetStage.egg);
      }

      expect(warmthOf(0), 0);
      expect(warmthOf(1), 5);
      expect(warmthOf(19), 95);
      expect(warmthOf(20), 100);
      expect(warmthOf(60), 100);
    });
  });
}
