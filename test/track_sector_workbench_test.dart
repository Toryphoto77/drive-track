import 'dart:math' as math;

import 'package:drive_track/track_library.dart';
import 'package:drive_track/track_sector_workbench_page.dart';
import 'package:drive_track/track_timing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPackage _packageWithCenterline() {
  const baseLat = 31.0;
  const baseLon = 121.0;
  final cosLat = math.cos(baseLat * math.pi / 180);
  GeoPoint xy(double x, double y) => GeoPoint(
    baseLat + y / 110540,
    baseLon + x / (111320 * cosLat),
  );
  final centerline = <GeoPoint>[];
  for (var i = 0; i < 50; i++) {
    centerline.add(xy(-150 + 300 * i / 50, -80));
  }
  for (var i = 0; i < 40; i++) {
    final a = -math.pi / 2 + math.pi * i / 40;
    centerline.add(xy(150 + 80 * math.cos(a), 80 * math.sin(a)));
  }
  for (var i = 0; i < 50; i++) {
    centerline.add(xy(150 - 300 * i / 50, 80));
  }
  for (var i = 0; i < 40; i++) {
    final a = math.pi / 2 + math.pi * i / 40;
    centerline.add(xy(-150 + 80 * math.cos(a), 80 * math.sin(a)));
  }
  return TrackPackage(
    id: 'workbench-stadium',
    nameCn: '测试赛道',
    nameEn: 'Test Stadium',
    region: '',
    version: 1,
    source: TrackPackageSource.measured,
    verification: TrackPackageVerification.pending,
    centerline: centerline,
  );
}

void main() {
  testWidgets('中心线估算按钮生成候选卡片并允许确认', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: TrackSectorWorkbenchPage(package: _packageWithCenterline())),
    );

    expect(find.byKey(const ValueKey('sectorCandidateFromCenterline')), findsOneWidget);
    expect(find.byKey(const ValueKey('sectorCandidateFromTrips')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('sectorCandidateFromCenterline')));
    await tester.pumpAndSettle();

    expect(find.textContaining('估算分段（几何直道末端）'), findsOneWidget);
    expect(find.textContaining('置信度'), findsOneWidget);
    expect(find.byKey(const ValueKey('sectorCandidateApprove')), findsOneWidget);
  });
}
