import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import '../core/protocol.dart';

/// 内置 `.pet` 资源包清单（6 系 + 星系，均可写入卡片仓库）。
class BuiltInPet {
  const BuiltInPet({
    required this.petId,
    required this.element,
    required this.name,
    required this.asset,
  });

  final int petId;
  final int element;
  final String name;
  final String asset;

  String get elementLabel => PetElement.labelOf(element);

  static const List<BuiltInPet> all = <BuiltInPet>[
    BuiltInPet(
      petId: 101,
      element: PetElement.fire,
      name: '火羽团雀',
      asset: 'assets/pets/fire.pet',
    ),
    BuiltInPet(
      petId: 102,
      element: PetElement.water,
      name: '浪花小鲸',
      asset: 'assets/pets/water.pet',
    ),
    BuiltInPet(
      petId: 103,
      element: PetElement.volt,
      name: '紫电小貂',
      asset: 'assets/pets/volt.pet',
    ),
    BuiltInPet(
      petId: 104,
      element: PetElement.leaf,
      name: '苔藓球宝',
      asset: 'assets/pets/leaf.pet',
    ),
    BuiltInPet(
      petId: 105,
      element: PetElement.frost,
      name: '霜尾冰狐',
      asset: 'assets/pets/frost.pet',
    ),
    BuiltInPet(
      petId: 106,
      element: PetElement.stone,
      name: '晶背小熊',
      asset: 'assets/pets/stone.pet',
    ),
    BuiltInPet(
      petId: 107,
      element: PetElement.star,
      name: '星屑小灵',
      asset: 'assets/pets/star.pet',
    ),
  ];

  static BuiltInPet? byElement(int element) {
    for (final pet in all) {
      if (pet.element == element) return pet;
    }
    return null;
  }

  static BuiltInPet? byPetId(int petId) {
    for (final pet in all) {
      if (pet.petId == petId) return pet;
    }
    return null;
  }

  static Future<Uint8List> loadBytes(String asset) async {
    final data = await rootBundle.load(asset);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  Future<Uint8List> load() => loadBytes(asset);
}
