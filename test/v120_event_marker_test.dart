import 'package:drive_track/photo_points.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('旧手动标记数据兼容', () {
    test('有照片的旧数据默认为 photo 类型', () {
      final point = PhotoPoint.fromJson({
        'lat': 30.123456,
        'lon': 120.654321,
        't': 1700000000000,
        'photo': '/x/photo_points/photo_1.jpg',
        'note': '旧备注',
      });
      expect(point.effectiveType, PhotoPointType.photo);
      expect(point.type, isNull);
      expect(point.title, isNull);
      expect(point.hasPhoto, isTrue);
    });

    test('无照片的旧数据默认为 marker 类型', () {
      final point = PhotoPoint.fromJson({
        'lat': 30.0,
        'lon': 120.0,
        't': 1700000000000,
      });
      expect(point.effectiveType, PhotoPointType.marker);
      expect(point.hasPhoto, isFalse);
    });

    test('kind 键可作 type 的别名', () {
      final point = PhotoPoint.fromJson({
        'lat': 30.0,
        'lon': 120.0,
        't': 1700000000000,
        'kind': 'fuel',
      });
      expect(point.effectiveType, PhotoPointType.fuel);
    });

    test('未知 type 名字回落到默认规则，不抛错', () {
      final point = PhotoPoint.fromJson({
        'lat': 30.0,
        'lon': 120.0,
        't': 1700000000000,
        'type': 'not_a_type',
      });
      expect(point.effectiveType, PhotoPointType.marker);
    });
  });

  group('旧数据 id 稳定性', () {
    test('无 id 时由坐标时间生成稳定 id', () {
      final json = {'lat': 30.123456, 'lon': 120.654321, 't': 1700000000000};
      final a = PhotoPoint.fromJson(json);
      final b = PhotoPoint.fromJson(json);
      expect(a.resolvedId, b.resolvedId);
      expect(
        a.resolvedId,
        PhotoPoint.stableId(30.123456, 120.654321, 1700000000000),
      );
      expect(a.resolvedId, isNotEmpty);
    });

    test('显式 id 在 JSON 往返中保持', () {
      final point = PhotoPoint.fromJson({
        'lat': 30.0,
        'lon': 120.0,
        't': 1700000000000,
        'type': 'rest',
        'title': '服务区',
        'id': 'custom-1',
      });
      final restored = PhotoPoint.fromJson(point.toJson());
      expect(restored.resolvedId, 'custom-1');
      expect(restored.effectiveType, PhotoPointType.rest);
      expect(restored.title, '服务区');
    });
  });

  test('旧标题与备注仍按原限制读取', () {
    final point = PhotoPoint.fromJson({
      'lat': 30.0,
      'lon': 120.0,
      't': 1,
      'title': '标' * 60,
      'note': '备' * 250,
    });
    expect(point.title!.length, 50);
    expect(point.note!.length, 200);
    final copy = point.copyWith(title: 'x' * 60, note: 'y' * 250);
    expect(copy.title!.length, 50);
    expect(copy.note!.length, 200);
  });
}
