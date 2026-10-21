import 'dart:io';

import 'package:test/test.dart';
import 'package:torchinlane/src/config/torchinlane_config.dart';

void main() {
  String render({List<String>? locales}) => TorchinlaneConfig.render(
        appName: 'TestApp',
        ios: IosConfig(
          bundleId: 'com.example.app',
          teamId: 'TEAM123',
          itcTeamId: 'TEAM123',
          appleId: 'dev@example.com',
          ascKeyId: 'KEY123',
          ascIssuerId: 'ISSUER123',
          ascKeyPath: 'ios/api_key.p8',
          firebaseCrashlytics: true,
        ),
        android: AndroidConfig(
            packageName: 'com.example.app',
            serviceAccountJson:
                'android/fastlane/fastlane-service-account.json',
            gcpProjectId: 'torchinlane-abc123',
            playDeveloperId: '1234567890123456789'),
        changelogsDir: 'changelogs',
        sourceLocale: 'en',
        locales: locales,
      );

  late File file;
  setUp(() => file = File(
      '${Directory.systemTemp.createTempSync('torchinlane-config-').path}/torchinlane.yaml'));
  tearDown(() => file.parent.deleteSync(recursive: true));

  test('render then load round-trips correctly', () {
    file.writeAsStringSync(render(locales: ['tr', 'de']));
    final config = TorchinlaneConfig.load(file);
    expect(config.appName, 'TestApp');
    expect(config.ios.bundleId, 'com.example.app');
    expect(config.ios.firebaseCrashlytics, true);
    expect(config.android.packageName, 'com.example.app');
    expect(config.android.gcpProjectId, 'torchinlane-abc123');
    expect(config.android.playDeveloperId, '1234567890123456789');
    expect(config.changelogs.sourceLocale, 'en');
    expect(config.changelogs.locales, ['en', 'tr', 'de']);
  });

  test('only the source language is configured unless more are chosen', () {
    file.writeAsStringSync(render());
    expect(TorchinlaneConfig.load(file).changelogs.locales, ['en']);
    file.writeAsStringSync(
        render().replaceFirst(RegExp(r'  locales:\n    - "en"\n'), ''));
    expect(TorchinlaneConfig.load(file).changelogs.locales, ['en']);
  });

  test('unknown language codes are rejected before reaching generated Ruby',
      () {
    file.writeAsStringSync(render().replaceFirst(
        'source_locale: "en"', 'source_locale: "en\'); system(\'id\'); (\'"'));
    expect(() => TorchinlaneConfig.load(file), throwsFormatException);
    file.writeAsStringSync(render(locales: ['xx-YY']));
    expect(() => TorchinlaneConfig.load(file), throwsFormatException);
  });
}
