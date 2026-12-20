import 'dart:convert';
import 'dart:io';

import 'package:vpsing/data/models/profile_models.dart';
import 'package:vpsing/data/storage/memory_key_value_store.dart';
import 'package:vpsing/data/storage/profile_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late MemoryKeyValueStore values;
  late ProfileStore store;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('vpsing_profile_store_');
    values = MemoryKeyValueStore();
    store = ProfileStore(storage: values, documentsDirectory: () async => temp);
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('id、路径与保存/读取', () async {
    expect(store.generateProfileId, 1);
    expect(store.generateProfileId, 2);
    expect(values.getInt(ProfileStorageKeys.maxId), 2);

    final path = await store.profilePath(1, extension: 'yaml');
    expect(path, endsWith('profiles/profile_1.yaml'));

    final profile = Profile(
      id: 1,
      order: 0,
      name: '机场',
      outboundsCount: 3,
      typed: TypedProfile(
        type: ProfileType.remote,
        path: path,
        lastUpdated: 123,
        subscribeUrl: 'https://example.com/sub',
        webPageUrl: 'https://example.com',
        format: ProfileFormat.clash,
      ),
      userInfo: UserInfo(upload: 1, download: 2, total: 3, expire: 4),
    );
    store.saveProfile(profile);

    expect(store.selectedProfileId, 1);
    final loaded = store.getProfile(1)!;
    expect(loaded.name, '机场');
    expect(loaded.outboundsCount, 3);
    expect(loaded.typed.format, ProfileFormat.clash);
    expect(loaded.typed.type, ProfileType.remote);
    expect(loaded.userInfo?.total, 3);
    expect(store.getProfiles(), hasLength(1));
  });

  test('旧数据没有 format 字段也能读取', () {
    values.setString(
      'profile_7',
      jsonEncode({
        'id': 7,
        'order': 0,
        'name': 'legacy',
        'outboundsCount': 1,
        'typed': {
          'type': 'local',
          'path': '/tmp/profile_7.json',
          'lastUpdated': 99,
        },
      }),
    );

    final profile = store.getProfile(7)!;
    expect(profile.typed.format, isNull);
    expect(profile.typed.path, '/tmp/profile_7.json');
    expect(profile.userInfo, isNull);
    expect(values.getInt(ProfileStorageKeys.maxId), 0);
  });

  test('删除当前订阅后自动选中剩余第一个', () {
    for (var id = 1; id <= 2; id++) {
      store.saveProfile(
        Profile(
          id: id,
          order: id,
          name: 'p$id',
          typed: TypedProfile(
            type: ProfileType.local,
            path: '${temp.path}/p$id.json',
            lastUpdated: 0,
          ),
        ),
      );
    }
    store.setSelectedProfile(1);
    store.deleteProfile(1);

    expect(store.getProfiles().map((item) => item.id), [2]);
    expect(store.selectedProfileId, 2);
    expect(values.getString('profile_1'), isNull);
  });

  test('vp_core 运行时配置写入独立目录', () async {
    final runtime = await store.runtimeConfig();
    expect(runtime.path, '${temp.path}/vp/using_config.json');
    expect(await runtime.parent.exists(), isTrue);
  });

  test('clear 只清理元数据键', () {
    values.setString('profile_1', '{}');
    store.clear();
    expect(values.allKeys, isEmpty);
  });

}
