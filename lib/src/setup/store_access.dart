import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml_edit/yaml_edit.dart';

import '../config/torchinlane_config.dart';
import '../project/flutter_project.dart';
import '../shell/browser.dart';
import '../shell/cli_prompt.dart';
import '../shell/logger.dart';
import '../store/service.dart';
import 'apple_api_key.dart';
import 'credentials.dart';
import 'google_play_setup.dart';

class StoreAccessOptions {
  const StoreAccessOptions(
      {this.appleId,
      this.appleRole = 'APP_MANAGER',
      this.keyFile,
      this.projectId,
      this.developerId,
      this.openBrowser = true,
      this.verify = true});

  /// Apple ID that creates the API key; prompted (or the guided download) when null.
  final String? appleId;

  /// App Store Connect role of a created key: `APP_MANAGER` or `ADMIN`.
  final String appleRole;

  /// An already downloaded `AuthKey_<KEYID>.p8`.
  final String? keyFile;

  /// Google Cloud project to use; a new one is created when none is known.
  final String? projectId;

  /// Play Console developer account ID or URL.
  final String? developerId;
  final bool openBrowser;
  final bool verify;
}

/// Gets App Store Connect and Google Play upload access with as few manual
/// steps as the stores allow, then records the IDs in torchinlane.yaml.
class StoreAccessSetup {
  StoreAccessSetup(this.project, {this.logger = const Logger()});
  final FlutterProject project;
  final Logger logger;

  TorchinlaneConfig get _config =>
      TorchinlaneConfig.load(project.torchinlaneConfigFile);

  void _save(Map<List<String>, String> values) {
    final file = project.torchinlaneConfigFile;
    final editor = YamlEditor(file.readAsStringSync());
    values.forEach(editor.update);
    file.writeAsStringSync(editor.toString());
  }

  Future<void> _open(String url, StoreAccessOptions options) async {
    if (!options.openBrowser || !await openInBrowser(url)) {
      logger.info('Open: $url');
    }
  }

  Future<int> run(List<String> platforms, StoreAccessOptions options) async {
    if (!project.torchinlaneConfigFile.existsSync()) {
      throw StateError('Run `torchinlane init` first.');
    }
    final ready = <String>[];
    for (final platform in platforms) {
      logger.info(
          '\n--- ${platform == 'ios' ? 'App Store Connect' : 'Google Play'} ---');
      try {
        final ok =
            platform == 'ios' ? await _ios(options) : await _android(options);
        if (ok) ready.add(platform);
      } catch (e) {
        logger.error('$platform: $e');
      }
    }
    if (options.verify && ready.isNotEmpty) {
      if (!File('${project.root.path}/fastlane/StoreHelper.rb').existsSync()) {
        logger.info(
            'Run `torchinlane update -y`, then `torchinlane credentials verify`.');
      } else {
        for (final platform in [...ready]) {
          logger.info('\nChecking $platform app access...');
          if (await StoreService(project, log: logger.info)
                  .verify([platform]) !=
              0) {
            ready.remove(platform);
            logger.error(platform == 'android'
                ? 'Google Play did not accept the key yet. New Play Console permissions can take a few minutes; run `torchinlane credentials verify --platform android` later.'
                : 'App Store Connect access check failed. Make sure the app exists in App Store Connect with bundle ID ${_config.ios.bundleId}.');
          }
        }
      }
    }
    final failed = platforms.where((p) => !ready.contains(p)).toList();
    if (failed.isEmpty) {
      logger.success('\nStore access is ready for ${platforms.join(', ')}.');
      return 0;
    }
    logger.error('\nStore access is not complete for ${failed.join(', ')}.');
    return 1;
  }

  // ---------------------------------------------------------------- Apple

  Future<bool> _ios(StoreAccessOptions options) async {
    final config = _config;
    final keyPath = p.absolute(project.root.path, config.ios.ascKeyPath);
    if (options.keyFile == null &&
        _validFile('ios', keyPath) &&
        config.ios.ascKeyId.isNotEmpty &&
        config.ios.ascIssuerId.isNotEmpty) {
      logger.success('API key ${config.ios.ascKeyId} is already set up.');
      return true;
    }
    AppleApiKey? key;
    var appleId = options.appleId ?? config.ios.appleId;
    if (options.keyFile != null) {
      key = _keyFromFile(File(options.keyFile!));
    } else {
      if (appleId.isEmpty) {
        appleId = ask(
            'Apple ID email to create the API key for you (blank: create and download it yourself)',
            defaultValue: '');
      }
      if (appleId.isNotEmpty) {
        logger.info(
            'Signing in to App Store Connect as $appleId. Fastlane asks for the password and the two-factor code; the password is not stored.');
        key = await createAppleApiKey(
            appleId: appleId,
            role: options.appleRole,
            keyName: 'Torchinlane',
            askIssuer: _askIssuer,
            itcTeamId: RegExp(r'^\d+$').hasMatch(config.ios.itcTeamId)
                ? config.ios.itcTeamId
                : '',
            logger: logger);
        if (key == null) {
          logger.info(
              'The key could not be created automatically. The account needs the Account Holder or Admin role, '
              'and the Account Holder must have enabled API access once. Continuing with the download steps.');
        }
      }
      key ??= await _guidedDownload(options);
    }
    if (key == null) return false;
    final target = File(keyPath);
    if (target.existsSync() && target.readAsStringSync() != key.privateKey) {
      target.renameSync('${target.path}.bak');
      logger.info(
          'Previous key kept as ${p.relative('${target.path}.bak', from: project.root.path)}.');
    }
    Credentials(project).import('ios', key.privateKey);
    _save({
      ['ios', 'asc_key_id']: key.keyId,
      ['ios', 'asc_issuer_id']: key.issuerId,
      if (appleId.isNotEmpty) ['ios', 'apple_id']: appleId,
    });
    logger.success(
        'App Store Connect API key ${key.keyId} saved to ${config.ios.ascKeyPath}.');
    return true;
  }

  bool _validFile(String platform, String path) {
    try {
      Credentials.validateContents(platform, File(path).readAsStringSync());
      return true;
    } catch (_) {
      return false;
    }
  }

  AppleApiKey _keyFromFile(File file) {
    final contents = file.readAsStringSync();
    Credentials.validateContents('ios', contents);
    final keyId = keyIdFromFileName(file.path) ??
        ask('Key ID of ${p.basename(file.path)}').trim();
    if (!RegExp(r'^[A-Z0-9]{8,12}$').hasMatch(keyId)) {
      throw const FormatException('Invalid App Store Connect Key ID.');
    }
    return AppleApiKey(
        keyId: keyId, issuerId: _askIssuer(), privateKey: contents);
  }

  String _askIssuer() {
    while (true) {
      final value =
          ask('Issuer ID (App Store Connect → Users and Access → Integrations, above the keys list)')
              .trim();
      if (isIssuerId(value)) return value;
      logger.error(
          'An Issuer ID looks like 57246542-96fe-1a63-e053-0824d011072a.');
    }
  }

  Future<AppleApiKey?> _guidedDownload(StoreAccessOptions options) async {
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    final downloads = Directory(p.join(home ?? '.', 'Downloads'));
    final earlier = newestAppleKeyDownload(downloads);
    if (earlier != null &&
        askYesNo('Use the downloaded key ${earlier.path}?',
            defaultValue: true)) {
      return _importDownload(earlier);
    }
    final start = DateTime.now().subtract(const Duration(seconds: 2));
    logger.info('''
Create the key in App Store Connect (Account Holder or Admin):
  1. First time only: click "Request Access" and accept the terms.
  2. Team Keys → "+" → name: Torchinlane, access: App Manager → Generate.
  3. Click "Download" next to the new key (Apple allows one download).''');
    await _open(appStoreConnectApiKeysUrl, options);
    logger.info(
        'Waiting for AuthKey_<KEYID>.p8 in ${downloads.path} (Ctrl+C to stop; or rerun with --key-file).');
    for (var i = 0; i < 15 * 60; i++) {
      final file = newestAppleKeyDownload(downloads, since: start);
      if (file != null) {
        // Let the browser finish writing the file.
        await Future<void>.delayed(const Duration(seconds: 1));
        return _importDownload(file);
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    logger.error('No key was downloaded.');
    return null;
  }

  AppleApiKey _importDownload(File file) {
    logger.info('Found ${p.basename(file.path)}.');
    final key = _keyFromFile(file);
    if (askYesNo(
        'Delete ${file.path} after importing it? The project keeps a protected copy.',
        defaultValue: true)) {
      file.deleteSync();
    }
    return key;
  }

  // --------------------------------------------------------------- Google

  Future<bool> _android(StoreAccessOptions options) async {
    final config = _config;
    final packageName = config.android.packageName.isNotEmpty
        ? config.android.packageName
        : project.detectAndroidPackage();
    if (packageName == null || packageName.isEmpty) {
      throw StateError('Set android.package_name in torchinlane.yaml first.');
    }
    if (config.android.packageName.isEmpty) {
      _save({
        ['android', 'package_name']: packageName
      });
    }
    final keyFile =
        File(p.absolute(project.root.path, config.android.serviceAccountJson));
    final existing = _serviceAccount(keyFile);
    if (existing != null &&
        config.android.playDeveloperId.isNotEmpty &&
        options.developerId == null) {
      logger.success('Service account ${existing.$1} is already set up.');
      return true;
    }

    final login = GcloudLogin(logger: logger);
    GoogleCloudClient? client;
    try {
      client = GoogleCloudClient(await login.accessToken());
      final String cloudProject, email;
      if (existing != null) {
        (email, cloudProject) = existing;
        logger.info('Reusing service account $email.');
        try {
          await client.enableServices(
              cloudProject, ['androidpublisher.googleapis.com']);
        } catch (e) {
          logger.info('Could not check the Play API on $cloudProject: $e');
        }
      } else {
        final known = options.projectId ??
            (config.android.gcpProjectId.isEmpty
                ? null
                : config.android.gcpProjectId);
        if (known == null) {
          logger.info(
              'Creating a Google Cloud project for the service account...');
        }
        cloudProject = known ?? await client.createProject('Torchinlane');
        _save({
          ['android', 'gcp_project_id']: cloudProject
        });
        logger.info(
            'Google Cloud project: $cloudProject. Enabling the Play API...');
        await client.enableServices(cloudProject,
            ['androidpublisher.googleapis.com', 'iam.googleapis.com']);
        email = await client.ensureServiceAccount(cloudProject, 'torchinlane');
        logger.info('Creating a key for $email...');
        if (keyFile.existsSync()) {
          keyFile.renameSync('${keyFile.path}.bak');
        }
        Credentials(project)
            .import('android', await client.createKey(cloudProject, email));
        logger.success('Key saved to ${config.android.serviceAccountJson}.');
      }

      final developerId = options.developerId != null
          ? parseDeveloperId(options.developerId!)
          : config.android.playDeveloperId.isNotEmpty
              ? config.android.playDeveloperId
              : await _askDeveloperId(options);
      if (developerId == null) {
        throw ArgumentError('Invalid Play Console developer ID.');
      }
      _save({
        ['android', 'play_developer_id']: developerId
      });
      try {
        await client.grantPlayAccess(
            developerId: developerId,
            email: email,
            packageName: packageName,
            quotaProject: cloudProject);
        logger.success('Play Console: $email can release $packageName.');
        return true;
      } on GoogleApiException catch (e) {
        logger.error('Play Console could not be updated automatically: $e');
        if (e.status == 404 || e.message.contains('not found')) {
          logger.info(
              'Create the app $packageName in Play Console first (Google requires that step once).');
        }
        logger.info('''
Do this once instead:
  1. Open ${playUsersUrl(developerId)} → Invite new users.
  2. Email: $email
  3. App permissions → Add app → $packageName → select "Release to production…",
     "Release apps to testing tracks" and "Manage store presence" → Invite user.''');
        return false;
      }
    } finally {
      client?.close();
      await login.close();
    }
  }

  /// `(client_email, project_id)` of a valid service account key file.
  (String, String)? _serviceAccount(File file) {
    if (!file.existsSync()) return null;
    try {
      final contents = file.readAsStringSync();
      Credentials.validateContents('android', contents);
      final data = jsonDecode(contents) as Map<String, dynamic>;
      if (data['type'] != 'service_account' || data['project_id'] is! String) {
        return null;
      }
      return (data['client_email'] as String, data['project_id'] as String);
    } catch (_) {
      return null;
    }
  }

  Future<String> _askDeveloperId(StoreAccessOptions options) async {
    logger.info(
        'Play Console shows your developer account ID in its address: play.google.com/console/u/0/developers/<ID>/...');
    await _open('https://play.google.com/console', options);
    while (true) {
      final id = parseDeveloperId(
          ask('Paste the Play Console address (or the developer ID)'));
      if (id != null) return id;
      logger.error(
          'No developer ID found; it is the long number after /developers/.');
    }
  }
}
