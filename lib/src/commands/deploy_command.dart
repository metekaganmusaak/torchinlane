import 'dart:io';

import 'package:args/command_runner.dart';

import '../changelog/locale_maps.dart';
import '../store/service.dart';
import '../store/content.dart';
import '../store/release_notes.dart';

import '../config/torchinlane_config.dart';
import '../scaffold/templates.dart';
import '../project/flutter_project.dart';
import '../project/crashlytics_symbols.dart';
import '../project/purpose_strings.dart';
import '../shell/logger.dart';
import '../shell/process_runner.dart';
import '../shell/toolchain.dart';

class DeployCommand extends Command<int> {
  DeployCommand({Logger logger = const Logger()}) : _logger = logger {
    argParser
      ..addOption('platform',
          help: 'ios, android, or ios,android', defaultsTo: 'ios,android')
      ..addOption('target',
          allowed: ['internal', 'production'], defaultsTo: 'internal')
      ..addFlag('upload-only',
          help: 'Skip build, upload existing AAB/IPA.', negatable: false)
      ..addFlag('skip-clean',
          help: 'Skip flutter clean + pub get.', negatable: false)
      ..addFlag('deep-clean',
          help: 'Also clear Pods/.gradle caches.', negatable: false)
      ..addFlag('skip-release-notes',
          help: 'Do not attach changelog to upload.', negatable: false)
      ..addFlag('skip-credential-check',
          negatable: false,
          help:
              'Skip live app-access check before building (for an already verified CI job).')
      ..addFlag('with-store',
          help: 'Also upload localized store/ metadata and images.',
          negatable: false)
      ..addOption('release-status',
          allowed: ['draft', 'completed', 'inProgress'],
          defaultsTo: 'draft',
          help: 'Google release status; completed serves builds to users.')
      ..addOption('rollout',
          help: 'Fraction 0–1 for inProgress Google releases.')
      ..addFlag('dry-run',
          help: 'Print commands without executing them.', negatable: false);
  }

  final Logger _logger;

  @override
  String get name => 'deploy';

  @override
  String get description =>
      'Build and upload to TestFlight/App Store or Play Store.';

  @override
  Future<int> run() async {
    final project = FlutterProject.findRoot();
    if (project == null) {
      _logger.error('Not inside a Flutter project.');
      return 1;
    }
    if (!project.torchinlaneConfigFile.existsSync()) {
      _logger.error('No torchinlane.yaml found. Run `torchinlane init` first.');
      return 1;
    }

    final config = TorchinlaneConfig.load(project.torchinlaneConfigFile);
    final platforms = parsePlatforms(argResults!['platform'] as String);
    final target = argResults!['target'] as String;
    final uploadOnly = argResults!['upload-only'] as bool;
    final skipClean = argResults!['skip-clean'] as bool;
    final deepClean = argResults!['deep-clean'] as bool;
    final skipReleaseNotes = argResults!['skip-release-notes'] as bool;
    final dryRun = argResults!['dry-run'] as bool;

    final buildIos = platforms.contains('ios');
    final buildAndroid = platforms.contains('android');
    if (!buildIos && !buildAndroid) {
      _logger.error('--platform must include ios and/or android.');
      return 1;
    }

    if (argResults!['with-store'] as bool) {
      final errors = StoreContent(project)
          .validate(platforms, scope: 'all', skipNotes: skipReleaseNotes);
      if (errors.isNotEmpty) throw StateError(errors.join('\n'));
    }
    if (!skipReleaseNotes) {
      final errors = releaseNoteErrors(
          Directory('${project.root.path}/${config.changelogs.dir}'),
          project.readVersionString(),
          platforms);
      if (errors.isNotEmpty) throw StateError(errors.join('\n'));
    }

    if (!dryRun && !await _preflightTools(buildIos: buildIos)) return 1;

    final root = project.root.path;
    final status = argResults!['release-status'] as String;
    final rollout = argResults!['rollout'] as String?;
    if (status == 'inProgress' &&
        (double.tryParse(rollout ?? '') == null ||
            double.parse(rollout!) <= 0 ||
            double.parse(rollout) >= 1)) {
      throw ArgumentError('inProgress needs --rollout between 0 and 1.');
    }
    if (status != 'inProgress' && rollout != null) {
      throw ArgumentError('--rollout requires --release-status inProgress.');
    }
    final env = {
      'FASTLANE_SKIP_RELEASE_NOTES': skipReleaseNotes ? '1' : '0',
      'TORCHINLANE_RELEASE_STATUS': status,
      'TORCHINLANE_USE_STORE_NOTES':
          argResults!['with-store'] == true ? '1' : '0',
      if (rollout != null) 'TORCHINLANE_ROLLOUT': rollout
    };

    final credentialFailures = <String>[];
    if (!dryRun && argResults!['skip-credential-check'] != true) {
      for (final platform in platforms) {
        if (await StoreService(project, log: _logger.info).verify([platform]) !=
            0) {
          credentialFailures.add(platform);
        }
      }
      if (credentialFailures.length == platforms.length) return 1;
    }

    final sharedSteps = <_Step>[];
    if (!uploadOnly && !skipClean) {
      sharedSteps.add(_Step('flutter', ['clean'], cwd: root));
      sharedSteps.add(_Step('flutter', ['pub', 'get'], cwd: root));
    }

    final androidSteps = <_Step>[];
    if (buildAndroid) {
      if (!uploadOnly) {
        if (deepClean) {
          androidSteps.add(_Step('rm',
              ['-rf', '$root/android/.gradle', '$root/android/app/build']));
        }
        final args = ['build', 'appbundle'];
        if (config.obfuscate) {
          args.addAll(
              ['--obfuscate', '--split-debug-info=${config.splitDebugInfo}']);
        }
        androidSteps.add(_Step('flutter', args, cwd: root));
      }
    }
    final androidUpload = _Step('fastlane',
        [target == 'production' ? 'deploy_production' : 'deploy_internal'],
        cwd: '$root/android', env: env);

    final iosSteps = <_Step>[];
    if (buildIos) {
      if (!uploadOnly) {
        if (deepClean) {
          iosSteps.add(
              _Step('rm', ['-rf', '$root/ios/Pods', '$root/ios/Podfile.lock']));
        }
        iosSteps.add(_Step('pod', ['install'], cwd: '$root/ios'));
        final args = [
          'build',
          'ipa',
          '--export-options-plist=ios/ExportOptions.plist'
        ];
        if (config.obfuscate) {
          args.addAll(
              ['--obfuscate', '--split-debug-info=${config.splitDebugInfo}']);
        }
        iosSteps.add(_Step('flutter', args, cwd: root));
        iosSteps.add(_Step('bash', ['-ec', fillMissingDsymsScript], cwd: root));
      }
    }
    final iosUpload = _Step(
        'fastlane', [target == 'production' ? 'release' : 'beta'],
        cwd: '$root/ios', env: env);

    if (sharedSteps.isNotEmpty) {
      final sharedOk = await _runSteps(sharedSteps, dryRun: dryRun);
      if (!sharedOk) {
        _logger
            .error('\nShared setup failed — aborting before platform builds.');
        return 1;
      }
    }

    final failedPlatforms = [...credentialFailures];
    if (buildAndroid && !credentialFailures.contains('android')) {
      _logger.info('\n--- Android ---');
      final built = await _runSteps(androidSteps, dryRun: dryRun);
      if (built && !uploadOnly) {
        await _uploadAndroidSymbols(project, config, dryRun: dryRun);
      }
      if (!built || !await _runSteps([androidUpload], dryRun: dryRun)) {
        failedPlatforms.add('android');
      }
    }
    if (buildIos && !credentialFailures.contains('ios')) {
      _logger.info('\n--- iOS ---');
      if (!await _runSteps(iosSteps, dryRun: dryRun) ||
          !_purposeStringsPresent(root, dryRun: dryRun) ||
          !await _runSteps([iosUpload], dryRun: dryRun)) {
        failedPlatforms.add('ios');
      }
    }

    if (argResults!['with-store'] as bool) {
      final version = project.readVersion();
      final result = await StoreService(project, log: _logger.info).push(
          platforms
              .where((platform) => !failedPlatforms.contains(platform))
              .toList(),
          scope: 'all',
          track: target == 'production' ? 'production' : 'internal',
          versionCode: version.build.toString(),
          appVersion: '${version.major}.${version.minor}.${version.patch}',
          dryRun: dryRun,
          skipNotes: skipReleaseNotes);
      if (result != 0) failedPlatforms.add('store content');
    }
    if (failedPlatforms.isNotEmpty) {
      _logger.error('\nDeploy failed for: ${failedPlatforms.join(', ')}.');
      return 1;
    }

    if (!dryRun) _logger.success('\nDeploy complete.');
    return 0;
  }

  /// Verifies the Ruby gems this deploy will shell out to, offering to install
  /// or repair them before a long build burns time and then fails at the
  /// `pod install` / `fastlane` step.
  Future<bool> _preflightTools({required bool buildIos}) async {
    final toolchain = Toolchain(logger: _logger);
    final needed = [
      RubyGem.fastlane,
      if (buildIos) RubyGem.cocoapods,
    ];

    for (final gem in needed) {
      var report = toolchain.inspect(gem);
      if (report.usable) continue;

      _logger.error('${report.summary}.');
      report = await toolchain.ensure(gem);
      if (!report.usable) {
        _logger.error(
            'Cannot continue without ${gem.gemName}. Run `torchinlane doctor --fix`.');
        return false;
      }
    }
    return true;
  }

  /// Uploads the obfuscated build's Android Dart symbols to Crashlytics.
  /// Never fails the deploy: on any problem it warns with the manual command.
  Future<void> _uploadAndroidSymbols(
      FlutterProject project, TorchinlaneConfig config,
      {required bool dryRun}) async {
    final root = project.root;
    if (!config.obfuscate) {
      _logger.info('Crashlytics symbols: obfuscate is off; skipping.');
      return;
    }
    if (!usesAndroidCrashlytics(root)) {
      _logger
          .info('Crashlytics symbols: no Crashlytics in this app; skipping.');
      return;
    }
    final packageName = config.android.packageName;
    final appId = androidFirebaseAppId(root,
        packageName: packageName, configured: config.android.firebaseAppId);
    final debugInfo = config.splitDebugInfo;
    if (appId == null || appId.isEmpty) {
      _logger.info('WARNING: Crashlytics symbols not uploaded: no Firebase app '
          'id for $packageName (android/app/google-services.json or '
          'android.firebase_app_id in torchinlane.yaml).');
      return;
    }
    _logger.info('\$ firebase crashlytics:symbols:upload --app=$appId '
        '<temp dir with $debugInfo/$androidSymbolsGlob>');
    if (dryRun) return;

    final debugDir = Directory(
        debugInfo.startsWith('/') ? debugInfo : '${root.path}/$debugInfo');
    final symbols = androidSymbolFiles(debugDir);
    if (symbols.isEmpty) {
      _logger.info('WARNING: Crashlytics symbols not uploaded: no '
          '$androidSymbolsGlob in $debugInfo.');
      return;
    }
    final uploadDir =
        Directory.systemTemp.createTempSync('torchinlane_symbols');
    try {
      for (final file in symbols) {
        file.copySync('${uploadDir.path}/${file.uri.pathSegments.last}');
      }
      final result = await runStreamed('firebase',
          ['crashlytics:symbols:upload', '--app=$appId', uploadDir.path],
          workingDirectory: root.path,
          environment: Toolchain(logger: _logger).augmentedEnvironment());
      if (result.success) {
        _logger.success('Android Dart symbols uploaded to Crashlytics.');
        return;
      }
      _logger.info('WARNING: Crashlytics symbol upload failed '
          '(exit ${result.exitCode}).');
    } catch (e) {
      _logger.info('WARNING: Crashlytics symbol upload failed: $e');
    } finally {
      uploadDir.deleteSync(recursive: true);
    }
    _logger.info('The deploy continues. Upload them later (firebase login '
        'first if needed), in ${root.path}:\n'
        '  ${manualSymbolUploadCommand(appId, debugInfo)}');
  }

  /// Apple rejects a build lacking a purpose string only after the upload,
  /// when its build number is already used, so check the archive first.
  bool _purposeStringsPresent(String root, {required bool dryRun}) {
    _logger.info('\$ check Info.plist purpose strings');
    final app = Directory(
        '$root/build/ios/archive/Runner.xcarchive/Products/Applications/Runner.app');
    if (dryRun || !app.existsSync()) return true;
    final missing = missingPurposeStrings(app);
    for (final problem in missing) {
      _logger.error(problem);
    }
    if (missing.isNotEmpty) {
      _logger.error(
          'App Store Connect would reject this build (ITMS-90683); nothing was uploaded.');
    }
    return missing.isEmpty;
  }

  Future<bool> _runSteps(List<_Step> steps, {required bool dryRun}) async {
    for (final step in steps) {
      _logger.info(
          '\$ ${step.executable} ${step.arguments.join(' ')}${step.cwd != null ? '  (in ${step.cwd})' : ''}');
      if (dryRun) continue;

      // Augmented PATH so a gem installed moments ago in preflight resolves
      // without the user first reloading their shell.
      late ProcessResult2 result;
      try {
        result = await runStreamed(
          step.executable,
          step.arguments,
          workingDirectory: step.cwd,
          environment:
              Toolchain(logger: _logger).augmentedEnvironment(step.env),
        );
      } catch (e) {
        _logger.error('Cannot run ${step.executable}: $e');
        return false;
      }
      if (!result.success) {
        _logger.error(
            'Step failed: ${step.executable} ${step.arguments.join(' ')} (exit ${result.exitCode})');
        return false;
      }
    }
    return true;
  }
}

class _Step {
  _Step(this.executable, this.arguments, {this.cwd, this.env = const {}});
  final String executable;
  final List<String> arguments;
  final String? cwd;
  final Map<String, String> env;
}
