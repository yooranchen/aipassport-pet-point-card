import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/pet_slot.dart';

void main() {
  group('PetStage 喂养口径（固定 5 分 / +5，三段目标 50 / 100 / 150）', () {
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

    test('三段目标依次为 50 / 100 / 150，共 10 / 20 / 30 次、300 分', () {
      expect(PetStage.stageGoal(PetStage.egg), 50);
      expect(PetStage.stageGoal(PetStage.baby), 100);
      expect(PetStage.stageGoal(PetStage.growing), 150);
      expect(PetStage.stageGoal(PetStage.advanced), 0);

      final feeds = <int>[
        PetStage.stageGoal(PetStage.egg) ~/ PetStage.feedXp(PetStage.egg),
        PetStage.stageGoal(PetStage.baby) ~/ PetStage.feedXp(PetStage.baby),
        PetStage.stageGoal(PetStage.growing) ~/
            PetStage.feedXp(PetStage.growing),
      ];
      expect(feeds, <int>[10, 20, 30]);
      final totalFeeds = feeds.fold<int>(0, (sum, value) => sum + value);
      expect(totalFeeds, 60);
      expect(totalFeeds * PetStage.feedCost(PetStage.growing), 300);
    });

    test('蛋阶段温暖推算为 min(50, feedCount * 5)，10 次封顶', () {
      int warmthOf(int feedCount) {
        final goal = PetStage.stageGoal(PetStage.egg);
        return feedCount * PetStage.feedXp(PetStage.egg) > goal
            ? goal
            : feedCount * PetStage.feedXp(PetStage.egg);
      }

      expect(warmthOf(0), 0);
      expect(warmthOf(1), 5);
      expect(warmthOf(4), 20);
      expect(warmthOf(9), 45);
      expect(warmthOf(10), 50);
      expect(warmthOf(60), 50);
    });

    test('PetBookSlot 按各阶段目标显示进度与比例', () {
      PetBookSlot slotOf({
        required int stage,
        required int warmth,
        required int growthXp,
      }) {
        return PetBookSlot(
          slot: 0,
          used: true,
          active: false,
          petId: 101,
          stage: stage,
          warmth: warmth,
          growthXp: growthXp,
        );
      }

      final egg = slotOf(stage: PetStage.egg, warmth: 20, growthXp: 0);
      expect(egg.progressLabel, '温暖 20/50');
      expect(egg.progress, 0.4);

      final baby = slotOf(stage: PetStage.baby, warmth: 50, growthXp: 30);
      expect(baby.progressLabel, '成长 30/100');
      expect(baby.progress, 0.3);

      final growing = slotOf(stage: PetStage.growing, warmth: 50, growthXp: 45);
      expect(growing.progressLabel, '成长 45/150');
      expect(growing.progress, 0.3);
    });
  });
}
