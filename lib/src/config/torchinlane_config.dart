import 'dart:io';
import 'dart:convert';

import 'package:yaml/yaml.dart';

import '../changelog/locale_maps.dart';

class IosConfig {
  IosConfig({
    required this.bundleId,
    required this.teamId,
    required this.itcTeamId,
    required this.appleId,
    required this.ascKeyId,
    required this.ascIssuerId,
    required this.ascKeyPath,
    required this.firebaseCrashlytics,
    this.firebaseAppId = '',
  });

  final String bundleId;
  final String teamId;
  final String itcTeamId;
  final String appleId;
  final String ascKeyId;
  final String ascIssuerId;
  final String ascKeyPath;
  final bool firebaseCrashlytics;

  /// Firebase App ID (e.g. 1:123:ios:abc). When set, the build script uploads
  /// Flutter `--split-debug-info` symbols to Crashlytics automatically. Empty
  /// means symbols are only archived locally for manual `flutter symbolize`.
  final String firebaseAppId;
}

class AndroidConfig {
  AndroidConfig({
    required this.packageName,
    required this.serviceAccountJson,
    this.firebaseAppId = '',
    this.gcpProjectId = '',
    this.playDeveloperId = '',
  });

  final String packageName;
  final String serviceAccountJson;

  /// Firebase App ID (e.g. 1:123:android:abc). See [IosConfig.firebaseAppId].
  final String firebaseAppId;

  /// Google Cloud project holding the service account; set by `credentials setup`.
  final String gcpProjectId;

  /// Play Console developer account ID (the number in a Play Console URL).
  final String playDeveloperId;
}

class ChangelogsConfig {
  ChangelogsConfig(
      {required this.dir, required this.sourceLocale, required this.locales});

  final String dir;
  final String sourceLocale;
  final List<String> locales;
}

class TorchinlaneConfig {
  TorchinlaneConfig({
    required this.appName,
    required this.ios,
    required this.android,
    required this.changelogs,
    this.obfuscate = true,
    this.splitDebugInfo = 'build/debug-info',
  });

  final String appName;
  final IosConfig ios;
  final AndroidConfig android;
  final ChangelogsConfig changelogs;
  final bool obfuscate;
  final String splitDebugInfo;

  static TorchinlaneConfig load(File file) {
    final doc = loadYaml(file.readAsStringSync()) as YamlMap;
    final iosMap = doc['ios'] as YamlMap;
    final androidMap = doc['android'] as YamlMap;
    final changelogsMap = doc['changelogs'] as YamlMap?;
    final buildMap = doc['build'] as YamlMap?;
    final sourceLocale = (changelogsMap?['source_locale'] as String?) ?? 'en';
    final locales = changelogsMap?['locales'] != null
        ? List<String>.from(changelogsMap!['locales'] as YamlList)
        : [sourceLocale];
    // Generated Ruby and shell read these, so only known codes are accepted.
    final unsupported =
        unsupportedChangelogLanguages([sourceLocale, ...locales]);
    if (unsupported.isNotEmpty) {
      throw FormatException(
          'torchinlane.yaml changelogs: unsupported language ${unsupported.join(', ')} '
          '(see `torchinlane store languages`).');
    }

    return TorchinlaneConfig(
      appName: doc['app_name'] as String,
      ios: IosConfig(
        bundleId: iosMap['bundle_id'] as String,
        teamId: iosMap['team_id'] as String,
        itcTeamId:
            (iosMap['itc_team_id'] as String?) ?? iosMap['team_id'] as String,
        appleId: iosMap['apple_id'] as String,
        ascKeyId: iosMap['asc_key_id'] as String,
        ascIssuerId: iosMap['asc_issuer_id'] as String,
        ascKeyPath:
            (iosMap['asc_key_path'] as String?) ?? 'ios/fastlane/api_key.p8',
        firebaseCrashlytics: (iosMap['firebase_crashlytics'] as bool?) ?? false,
        firebaseAppId: (iosMap['firebase_app_id'] as String?) ?? '',
      ),
      android: AndroidConfig(
        packageName: androidMap['package_name'] as String,
        serviceAccountJson: (androidMap['service_account_json'] as String?) ??
            'android/fastlane/fastlane-service-account.json',
        firebaseAppId: (androidMap['firebase_app_id'] as String?) ?? '',
        gcpProjectId: '${androidMap['gcp_project_id'] ?? ''}',
        playDeveloperId: '${androidMap['play_developer_id'] ?? ''}',
      ),
      changelogs: ChangelogsConfig(
        dir: (changelogsMap?['dir'] as String?) ?? 'changelogs',
        sourceLocale: sourceLocale,
        locales: locales,
      ),
      obfuscate: (buildMap?['obfuscate'] as bool?) ?? true,
      splitDebugInfo:
          (buildMap?['split_debug_info'] as String?) ?? 'build/debug-info',
    );
  }

  static String render({
    required String appName,
    required IosConfig ios,
    required AndroidConfig android,
    required String changelogsDir,
    required String sourceLocale,
    List<String>? locales,
  }) {
    final localesYaml = {sourceLocale, ...?locales}
        .map((l) => '    - ${jsonEncode(l)}')
        .join('\n');
    return '''
app_name: ${jsonEncode(appName)}
ios:
  bundle_id: ${jsonEncode(ios.bundleId)}
  team_id: ${jsonEncode(ios.teamId)}
  itc_team_id: ${jsonEncode(ios.itcTeamId)}
  apple_id: ${jsonEncode(ios.appleId)}
  asc_key_id: ${jsonEncode(ios.ascKeyId)}
  asc_issuer_id: ${jsonEncode(ios.ascIssuerId)}
  asc_key_path: ${jsonEncode(ios.ascKeyPath)}
  firebase_crashlytics: ${ios.firebaseCrashlytics}
  firebase_app_id: ${jsonEncode(ios.firebaseAppId)}
android:
  package_name: ${jsonEncode(android.packageName)}
  service_account_json: ${jsonEncode(android.serviceAccountJson)}
  firebase_app_id: ${jsonEncode(android.firebaseAppId)}
  gcp_project_id: ${jsonEncode(android.gcpProjectId)}
  play_developer_id: ${jsonEncode(android.playDeveloperId)}
changelogs:
  dir: ${jsonEncode(changelogsDir)}
  source_locale: ${jsonEncode(sourceLocale)}
  locales:
$localesYaml
build:
  obfuscate: true
  split_debug_info: build/debug-info
screenshots:
  output_dir: screenshots
  ios_devices: []
  android_devices: []
  locales: [${jsonEncode(sourceLocale)}]
''';
  }
}
