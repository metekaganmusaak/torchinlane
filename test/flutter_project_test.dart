import 'dart:io';

import 'package:test/test.dart';
import 'package:torchinlane/src/project/flutter_project.dart';

void main() {
  group('ProjectVersion.parse', () {
    test('parses valid version string', () {
      final v = ProjectVersion.parse('1.0.16+57');
      expect(v.major, 1);
      expect(v.minor, 0);
      expect(v.patch, 16);
      expect(v.build, 57);
      expect(v.toString(), '1.0.16+57');
    });

    test('throws on malformed version', () {
      expect(() => ProjectVersion.parse('1.0.16'), throwsFormatException);
      expect(
          () => ProjectVersion.parse('not-a-version'), throwsFormatException);
    });
  });

  test('reads bundle ID, team and package from Xcode and Gradle', () {
    final root = Directory.systemTemp.createTempSync('torchinlane-detect-');
    addTearDown(() => root.deleteSync(recursive: true));
    File('${root.path}/pubspec.yaml')
        .writeAsStringSync('name: x\nversion: 1.0.0\n');
    File('${root.path}/ios/Runner.xcodeproj/project.pbxproj')
      ..createSync(recursive: true)
      ..writeAsStringSync(r'''
DEVELOPMENT_TEAM = AB12CD34EF;
PRODUCT_BUNDLE_IDENTIFIER = com.acme.app.RunnerTests;
PRODUCT_BUNDLE_IDENTIFIER = com.acme.app;
PRODUCT_BUNDLE_IDENTIFIER = "$(BASE_ID).dev";
''');
    File('${root.path}/android/app/build.gradle.kts')
      ..createSync(recursive: true)
      ..writeAsStringSync(
          'android {\n    namespace = "com.acme.ns"\n    defaultConfig {\n        applicationId = "com.acme.app"\n    }\n}\n');
    final project = FlutterProject(root);
    expect(project.detectIosBundleId(), 'com.acme.app');
    expect(project.detectIosTeamId(), 'AB12CD34EF');
    expect(project.detectAndroidPackage(), 'com.acme.app');
    expect(project.readVersionString(), '1.0.0');
  });
}
