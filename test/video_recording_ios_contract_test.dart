import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String readContractFile(String path) {
  final file = File(path);
  expect(file.existsSync(), isTrue, reason: '$path 不存在');
  return file.readAsStringSync();
}

Match requireMatch(RegExp pattern, String source, String description) {
  final match = pattern.firstMatch(source);
  expect(match, isNotNull, reason: '缺少$description');
  return match!;
}

String objectBlock(String source, String id) {
  final start = requireMatch(
    RegExp('${RegExp.escape(id)} /\\*[^*]+\\*/ = \\{'),
    source,
    '工程对象 $id',
  );
  final tail = source.substring(start.start);
  final end = requireMatch(RegExp(r'\n\t\t\};'), tail, '$id 的对象结尾');
  return tail.substring(0, end.end);
}

String targetPhase(String targetBlock, String name) {
  final id = requireMatch(
    RegExp('([A-F0-9]{24}) /\\* $name \\*/'),
    requireMatch(RegExp(r'buildPhases = \(([\s\S]*?)\);'), targetBlock,
            '$name buildPhases')
        .group(1)!,
    '$name 构建阶段',
  ).group(1)!;
  return objectBlock(_projectSource, id);
}

String targetConfiguration(
    String targetBlock, String configurationName, String source) {
  final listId = requireMatch(
    RegExp(r'buildConfigurationList = ([A-F0-9]{24})'),
    targetBlock,
    'target 配置列表',
  ).group(1)!;
  final listBlock = objectBlock(source, listId);
  final configurationId = requireMatch(
    RegExp('([A-F0-9]{24}) /\\* $configurationName \\*/'),
    listBlock,
    '$configurationName 配置引用',
  ).group(1)!;
  return objectBlock(source, configurationId);
}

late final String _projectSource;

void main() {
  setUpAll(() {
    _projectSource = readContractFile('ios/Runner.xcodeproj/project.pbxproj');
  });

  group('同步视频记录 iOS Live Activity 静态契约', () {
    test('App 与 Widget Extension 均声明实况活动能力', () {
      final runnerInfo = readContractFile('ios/Runner/Info.plist');
      expect(
        RegExp(r'<key>NSSupportsLiveActivities</key>\s*<true\s*/>')
            .hasMatch(runnerInfo),
        isTrue,
      );

      final extensionInfo =
          readContractFile('ios/DriveTrackLiveActivity/Info.plist');
      expect(extensionInfo, contains('<key>NSExtension</key>'));
      expect(extensionInfo, contains('<key>NSExtensionPointIdentifier</key>'));
      expect(extensionInfo,
          contains('<string>com.apple.widgetkit-extension</string>'));
    });

    test('共享 Attributes 与 SwiftUI 界面覆盖锁屏和灵动岛', () {
      final attributes = readContractFile(
          'ios/Shared/VideoRecordingActivityAttributes.swift');
      expect(attributes, contains('import ActivityKit'));
      expect(attributes,
          contains('struct VideoRecordingActivityAttributes: ActivityAttributes'));
      expect(attributes, contains('struct ContentState: Codable, Hashable'));
      expect(attributes, contains('var startedAt: Date'));

      final widget = readContractFile(
          'ios/DriveTrackLiveActivity/VideoRecordingLiveActivity.swift');
      expect(widget, contains('import ActivityKit'));
      expect(widget, contains('import WidgetKit'));
      expect(widget, contains('import SwiftUI'));
      expect(widget, contains('@main'));
      expect(
        widget,
        contains(
            'ActivityConfiguration(for: VideoRecordingActivityAttributes.self)'),
      );
      for (final region in [
        'compactLeading',
        'compactTrailing',
        'DynamicIslandExpandedRegion',
        'minimal',
      ]) {
        expect(widget, contains(region), reason: '灵动岛缺少 $region');
      }
      expect(widget, contains('Text("REC")'));
      expect(widget, contains('Text("正在录制视频")'));
      expect(widget, contains('style: .timer'));
      expect(widget, contains('Color.red'));
    });

    test('Xcode 工程真正构建、依赖并嵌入 Widget Extension', () {
      final project = _projectSource;
      final targetId = requireMatch(
        RegExp(
            r'([A-F0-9]{24}) /\* DriveTrackLiveActivity \*/ = \{\s*isa = PBXNativeTarget;'),
        project,
        'DriveTrackLiveActivity PBXNativeTarget',
      ).group(1)!;
      final target = objectBlock(project, targetId);
      expect(target,
          contains('productType = "com.apple.product-type.app-extension";'));

      final productId = requireMatch(
        RegExp(r'productReference = ([A-F0-9]{24})'),
        target,
        '扩展 productReference',
      ).group(1)!;
      final product = objectBlock(project, productId);
      expect(product, contains('explicitFileType = wrapper.app-extension;'));
      expect(product, contains('path = DriveTrackLiveActivity.appex;'));

      final projectId = requireMatch(
        RegExp(r'([A-F0-9]{24}) /\* Project object \*/ = \{'),
        project,
        'PBXProject',
      ).group(1)!;
      final projectObject = objectBlock(project, projectId);
      expect(projectObject,
          contains('$targetId /* DriveTrackLiveActivity */'));

      final extensionSources = targetPhase(target, 'Sources');
      expect(extensionSources,
          contains('VideoRecordingLiveActivity.swift in Sources'));
      expect(extensionSources,
          contains('VideoRecordingActivityAttributes.swift in Sources'));
      expect(targetPhase(target, 'Frameworks'),
          contains('isa = PBXFrameworksBuildPhase;'));
      expect(targetPhase(target, 'Resources'),
          contains('isa = PBXResourcesBuildPhase;'));

      for (final name in ['Debug', 'Release', 'Profile']) {
        final configuration = targetConfiguration(target, name, project);
        expect(configuration, contains('IPHONEOS_DEPLOYMENT_TARGET = 16.1;'),
            reason: '扩展 $name 部署版本');
        expect(configuration,
            contains('INFOPLIST_FILE = DriveTrackLiveActivity/Info.plist;'));
      }

      final runnerId = requireMatch(
        RegExp(
            r'([A-F0-9]{24}) /\* Runner \*/ = \{\s*isa = PBXNativeTarget;'),
        project,
        'Runner PBXNativeTarget',
      ).group(1)!;
      final runner = objectBlock(project, runnerId);
      final runnerSources = targetPhase(runner, 'Sources');
      expect(runnerSources,
          contains('VideoRecordingActivityAttributes.swift in Sources'));
      expect(runnerSources,
          contains('VideoRecordingLiveActivityController.swift in Sources'));

      final dependencyId = requireMatch(
        RegExp(
            '([A-F0-9]{24}) /\\* PBXTargetDependency \\*/ = \\{\\s*isa = PBXTargetDependency;[\\s\\S]*?target = $targetId /\\* DriveTrackLiveActivity \\*/;'),
        project,
        'Runner 对扩展的 target dependency',
      ).group(1)!;
      expect(runner, contains('$dependencyId /* PBXTargetDependency */'));

      final embedId = requireMatch(
        RegExp(
            r'([A-F0-9]{24}) /\* Embed App Extensions \*/ = \{\s*isa = PBXCopyFilesBuildPhase;'),
        project,
        'Embed App Extensions phase',
      ).group(1)!;
      final embed = objectBlock(project, embedId);
      expect(embed, contains('dstSubfolderSpec = 13;'));
      expect(embed,
          contains('DriveTrackLiveActivity.appex in Embed App Extensions'));
      expect(runner, contains('$embedId /* Embed App Extensions */'));

      for (final name in ['Debug', 'Release', 'Profile']) {
        final runnerConfiguration =
            targetConfiguration(runner, name, project);
        expect(runnerConfiguration,
            isNot(contains('IPHONEOS_DEPLOYMENT_TARGET = 16.1;')));
        final projectConfiguration =
            targetConfiguration(projectObject, name, project);
        expect(projectConfiguration,
            contains('IPHONEOS_DEPLOYMENT_TARGET = 13.0;'));
      }
    });

    test('Dart REC 同样等待真实写入，编码中断会回传停止状态', () {
      final media = readContractFile('ios/Runner/MediaService.swift');
      final begin = requireMatch(
        RegExp(r'private func beginRecording[\s\S]*?\n  \}'),
        media,
        'beginRecording',
      ).group(0)!;
      expect(begin, contains('pendingStart = result'));
      expect(begin, isNot(contains('result(["ok": true')));
      final didStart = requireMatch(
        RegExp(
          r'func fileOutput\(\s*_ output: AVCaptureFileOutput,\s*didStartRecordingTo[\s\S]*?\n  \}',
        ),
        media,
        'didStartRecordingTo',
      ).group(0)!;
      expect(didStart, contains('pendingStart'));
      expect(didStart, contains('onRecordingStateChanged?(true)'));
      expect(media, contains('onRecordingStateChanged?(false)'));
      final bridge = readContractFile('ios/Runner/BridgeCore.swift');
      expect(bridge, contains('media.onRecordingStateChanged'));
      expect(bridge, contains('invokeMethod("videoRecordingState"'));
    });

    test('录像实际开始后才请求 Activity，结束与失败均清理且不影响相机结果', () {
      final media = readContractFile('ios/Runner/MediaService.swift');
      final didStart = media.indexOf('didStartRecordingTo');
      final activityStart = media.indexOf(
          'VideoRecordingLiveActivityController.shared.start');
      expect(didStart, greaterThanOrEqualTo(0));
      expect(activityStart, greaterThan(didStart),
          reason: 'Activity 必须只在 didStartRecordingTo 回调后开始');
      expect(media, contains('if #available(iOS 16.1, *)'));
      expect(media, contains('didFinishRecordingTo'));
      expect(media, contains('error != nil'));
      expect(media, contains('endLiveActivity()'));
      expect(media, contains('deinit'));

      final controller = readContractFile(
          'ios/Runner/VideoRecordingLiveActivityController.swift');
      expect(controller, contains('import ActivityKit'));
      expect(controller, contains('ActivityAuthorizationInfo'));
      expect(controller, contains('areActivitiesEnabled'));
      expect(controller, contains('guard activity == nil'));
      expect(controller, contains('Activity.request'));
      expect(controller, contains('catch'));
      expect(controller, contains('activity = nil'));
      expect(controller, contains('await activity.end'));
    });
  });
}
