import 'dart:convert';
import 'dart:io';

/// Only Android Dart symbols are uploaded: `crashlytics:symbols:upload` fails
/// on the BuildID-less iOS ELF ("Breakpad symbol generation failed"); iOS is
/// symbolicated from dSYMs.
const androidSymbolsGlob = 'app.android-*.symbols';

/// True when the app ships Crashlytics on Android (Flutter plugin in
/// pubspec.yaml or the Crashlytics Gradle plugin in android/app).
bool usesAndroidCrashlytics(Directory root) {
  final pubspec = File('${root.path}/pubspec.yaml');
  if (pubspec.existsSync() &&
      RegExp(
        r'^\s+firebase_crashlytics:',
        multiLine: true,
      ).hasMatch(pubspec.readAsStringSync())) {
    return true;
  }
  for (final name in ['build.gradle.kts', 'build.gradle']) {
    final gradle = File('${root.path}/android/app/$name');
    if (gradle.existsSync() &&
        gradle.readAsStringSync().contains('com.google.firebase.crashlytics')) {
      return true;
    }
  }
  return false;
}

/// `android.firebase_app_id` from torchinlane.yaml, else the
/// `mobilesdk_app_id` of [packageName] in android/app/google-services.json.
String? androidFirebaseAppId(
  Directory root, {
  required String packageName,
  String configured = '',
}) {
  if (configured.isNotEmpty) return configured;
  final file = File('${root.path}/android/app/google-services.json');
  if (!file.existsSync()) return null;
  try {
    final clients = (jsonDecode(file.readAsStringSync())
        as Map<String, dynamic>)['client'] as List<dynamic>?;
    for (final client in clients ?? const []) {
      final info = (client as Map<String, dynamic>)['client_info']
          as Map<String, dynamic>?;
      final android = info?['android_client_info'] as Map<String, dynamic>?;
      if (android?['package_name'] == packageName) {
        return info?['mobilesdk_app_id'] as String?;
      }
    }
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
  return null;
}

/// Android Dart symbol files in [debugInfoDir], sorted.
List<File> androidSymbolFiles(Directory debugInfoDir) {
  if (!debugInfoDir.existsSync()) return [];
  final files = debugInfoDir
      .listSync()
      .whereType<File>()
      .where(
        (file) => RegExp(r'^app\.android-.+\.symbols$')
            .hasMatch(file.uri.pathSegments.last),
      )
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  return files;
}

/// Shell command that uploads only the Android symbols, for manual retries.
String manualSymbolUploadCommand(String appId, String debugInfoDir) =>
    'd=\$(mktemp -d) && cp $debugInfoDir/$androidSymbolsGlob "\$d/" && '
    'firebase crashlytics:symbols:upload --app=$appId "\$d"';
