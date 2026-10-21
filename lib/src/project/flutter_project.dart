import 'dart:io';

class ProjectVersion {
  const ProjectVersion(this.major, this.minor, this.patch, this.build);

  final int major;
  final int minor;
  final int patch;
  final int build;

  static ProjectVersion parse(String versionLine) {
    final match =
        RegExp(r'^(\d+)\.(\d+)\.(\d+)\+(\d+)$').firstMatch(versionLine.trim());
    if (match == null) {
      throw FormatException(
          'Cannot parse version string: "$versionLine". Expected X.Y.Z+B');
    }
    return ProjectVersion(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      int.parse(match.group(4)!),
    );
  }

  @override
  String toString() => '$major.$minor.$patch+$build';
}

class FlutterProject {
  FlutterProject(this.root);

  final Directory root;

  File get pubspecFile => File('${root.path}/pubspec.yaml');
  Directory get iosDir => Directory('${root.path}/ios');
  Directory get androidDir => Directory('${root.path}/android');
  Directory get changelogsDir => Directory('${root.path}/changelogs');
  File get torchinlaneConfigFile => File('${root.path}/torchinlane.yaml');

  bool get isFlutterProject =>
      pubspecFile.existsSync() &&
      iosDir.existsSync() &&
      androidDir.existsSync();

  /// Walks up from [start] (default: current directory) looking for a
  /// pubspec.yaml + ios/ + android/ combo.
  static FlutterProject? findRoot([Directory? start]) {
    var dir = start ?? Directory.current;
    while (true) {
      final candidate = FlutterProject(dir);
      if (candidate.isFlutterProject) return candidate;
      final parent = dir.parent;
      if (parent.path == dir.path) return null;
      dir = parent;
    }
  }

  ProjectVersion readVersion() {
    final content = pubspecFile.readAsStringSync();
    final match =
        RegExp(r'^version:\s*(.+)$', multiLine: true).firstMatch(content);
    if (match == null) {
      throw StateError('No "version:" field found in ${pubspecFile.path}');
    }
    return ProjectVersion.parse(match.group(1)!.trim());
  }

  /// The raw pubspec version (`1.2.0+42`), as `ChangelogHelper.pubspec_version` reads it.
  String readVersionString() {
    final match = RegExp(r'^version:\s*(\S+)', multiLine: true)
        .firstMatch(pubspecFile.readAsStringSync());
    if (match == null) {
      throw StateError('No "version:" field found in ${pubspecFile.path}');
    }
    return match.group(1)!;
  }

  /// Runner's `PRODUCT_BUNDLE_IDENTIFIER` (test targets and build-setting
  /// variables skipped), or null.
  String? detectIosBundleId() {
    final ids = _pbxSettings('PRODUCT_BUNDLE_IDENTIFIER')
        .where((id) => !id.contains(r'$') && !id.endsWith('Tests'))
        .toList()
      ..sort((a, b) => a.length.compareTo(b.length));
    return ids.isEmpty ? null : ids.first;
  }

  /// The Apple Developer Team ID Xcode signs Runner with (`DEVELOPMENT_TEAM`), or null.
  String? detectIosTeamId() {
    final ids = _pbxSettings('DEVELOPMENT_TEAM')
        .where((id) => RegExp(r'^[A-Z0-9]{10}$').hasMatch(id));
    return ids.isEmpty ? null : ids.first;
  }

  /// `applicationId` from android/app/build.gradle(.kts), else its `namespace`, or null.
  String? detectAndroidPackage() {
    for (final name in ['build.gradle.kts', 'build.gradle']) {
      final file = File('${androidDir.path}/app/$name');
      if (!file.existsSync()) continue;
      final text = file.readAsStringSync();
      for (final key in ['applicationId', 'namespace']) {
        final match = RegExp('^\\s*$key\\s*=?\\s*["\']([A-Za-z0-9_.]+)["\']',
                multiLine: true)
            .firstMatch(text);
        if (match != null) return match.group(1);
      }
    }
    return null;
  }

  List<String> _pbxSettings(String key) {
    final file = File('${iosDir.path}/Runner.xcodeproj/project.pbxproj');
    if (!file.existsSync()) return [];
    return RegExp('$key = "?([^";]+)"?;')
        .allMatches(file.readAsStringSync())
        .map((m) => m.group(1)!.trim())
        .toSet()
        .toList();
  }

  String readAppName() {
    final content = pubspecFile.readAsStringSync();
    final match =
        RegExp(r'^name:\s*(.+)$', multiLine: true).firstMatch(content);
    return match?.group(1)?.trim() ?? 'app';
  }
}
