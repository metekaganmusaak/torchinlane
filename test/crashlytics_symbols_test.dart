import 'dart:io';

import 'package:test/test.dart';
import 'package:torchinlane/src/project/crashlytics_symbols.dart';

void main() {
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('torchinlane-symbols-');
    Directory('${root.path}/android/app').createSync(recursive: true);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('detects Crashlytics from pubspec or the Gradle plugin', () {
    expect(usesAndroidCrashlytics(root), isFalse);
    File('${root.path}/pubspec.yaml').writeAsStringSync(
        'name: app\ndependencies:\n  firebase_crashlytics: ^6.1.0\n');
    expect(usesAndroidCrashlytics(root), isTrue);
    File('${root.path}/pubspec.yaml').writeAsStringSync('name: app\n');
    File('${root.path}/android/app/build.gradle.kts').writeAsStringSync(
        'plugins {\n    id("com.google.firebase.crashlytics")\n}\n');
    expect(usesAndroidCrashlytics(root), isTrue);
  });

  test('reads the app id for the package from google-services.json', () {
    expect(androidFirebaseAppId(root, packageName: 'com.example.app'), isNull);
    File('${root.path}/android/app/google-services.json').writeAsStringSync('''
{"client": [
  {"client_info": {"mobilesdk_app_id": "1:1:android:other",
    "android_client_info": {"package_name": "com.example.other"}}},
  {"client_info": {"mobilesdk_app_id": "1:1:android:app",
    "android_client_info": {"package_name": "com.example.app"}}}
]}''');
    expect(androidFirebaseAppId(root, packageName: 'com.example.app'),
        '1:1:android:app');
    expect(
        androidFirebaseAppId(root, packageName: 'com.example.missing'), isNull);
    expect(
        androidFirebaseAppId(root,
            packageName: 'com.example.app', configured: '1:1:android:config'),
        '1:1:android:config');
  });

  test('picks only Android Dart symbols', () {
    final debugInfo = Directory('${root.path}/build/debug-info')
      ..createSync(recursive: true);
    for (final name in [
      'app.android-arm64.symbols',
      'app.android-arm.symbols',
      'app.ios-arm64.symbols',
      'notes.txt',
    ]) {
      File('${debugInfo.path}/$name').writeAsStringSync('');
    }
    expect(androidSymbolFiles(debugInfo).map((f) => f.uri.pathSegments.last),
        ['app.android-arm.symbols', 'app.android-arm64.symbols']);
    expect(androidSymbolFiles(Directory('${root.path}/missing')), isEmpty);
  });
}
