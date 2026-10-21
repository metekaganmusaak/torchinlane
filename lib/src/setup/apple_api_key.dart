import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../shell/logger.dart';
import '../shell/toolchain.dart';
import 'credentials.dart';

/// App Store Connect page that lists team API keys and the Issuer ID.
const appStoreConnectApiKeysUrl =
    'https://appstoreconnect.apple.com/access/integrations/api';

/// A team key created or downloaded for App Store Connect API access.
class AppleApiKey {
  AppleApiKey(
      {required this.keyId, required this.issuerId, required this.privateKey});
  final String keyId;
  final String issuerId;
  final String privateKey;
}

final _issuerPattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false);

bool isIssuerId(String value) => _issuerPattern.hasMatch(value.trim());

/// `AuthKey_ABC123DEFG.p8` → `ABC123DEFG`, the Key ID Apple names downloads by.
String? keyIdFromFileName(String path) =>
    RegExp(r'^AuthKey_([A-Z0-9]{8,12})\.p8$')
        .firstMatch(p.basename(path))
        ?.group(1);

/// Newest `AuthKey_*.p8` in [directory] changed at or after [since], or null.
File? newestAppleKeyDownload(Directory directory, {DateTime? since}) {
  if (!directory.existsSync()) return null;
  final keys = directory
      .listSync()
      .whereType<File>()
      .where((f) => keyIdFromFileName(f.path) != null)
      .where((f) => since == null || !f.lastModifiedSync().isBefore(since))
      .toList()
    ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
  return keys.isEmpty ? null : keys.first;
}

/// Fastlane lane (run in a temporary folder) that logs in with an Apple ID —
/// fastlane asks for the password and the two-factor code — and creates a team
/// API key through the App Store Connect web API, the same requests the
/// "Generate API Key" button sends. The key can be downloaded only once.
const appleKeyLane = r'''
require 'json'
require 'base64'

lane :torchinlane_create_api_key do
  team = ENV['TORCHINLANE_ITC_TEAM_ID'].to_s
  Spaceship::ConnectAPI.login(ENV.fetch('TORCHINLANE_APPLE_ID'), nil,
                              use_portal: false, use_tunes: true,
                              tunes_team_id: team.empty? ? nil : team)
  client = Spaceship::ConnectAPI.client.tunes_request_client
  created = client.post('v1/apiKeys', { data: { type: 'apiKeys', attributes: {
    nickname: ENV.fetch('TORCHINLANE_KEY_NAME'), roles: [ENV.fetch('TORCHINLANE_KEY_ROLE')],
    allAppsVisible: true, keyType: 'PUBLIC_API'
  } } }).body.fetch('data')
  id = created.fetch('id')
  private_key = nil
  # A new key takes a moment to become downloadable.
  6.times do |attempt|
    begin
      private_key = client.get("v1/apiKeys/#{id}", { fields: { apiKeys: 'privateKey' } })
                          .body.dig('data', 'attributes', 'privateKey')
    rescue StandardError
      raise if attempt == 5
    end
    break if private_key
    sleep(2**attempt)
  end
  UI.user_error!("Key #{id} was created but could not be downloaded; revoke it in App Store Connect and retry.") unless private_key
  issuer = begin
    client.get("v1/apiKeys/#{id}", { include: 'provider' }).body.dig('data', 'relationships', 'provider', 'data', 'id')
  rescue StandardError
    nil
  end
  File.open(ENV.fetch('TORCHINLANE_OUTPUT'), File::WRONLY | File::CREAT | File::TRUNC, 0o600) do |file|
    file.write(JSON.generate(key_id: id, issuer_id: issuer.to_s, private_key: Base64.decode64(private_key)))
  end
end
''';

/// Parses the lane output; [askIssuer] supplies an Issuer ID Apple did not return.
AppleApiKey readAppleKeyOutput(String json, String Function() askIssuer) {
  final data = Map<String, dynamic>.from(jsonDecode(json) as Map);
  final key = AppleApiKey(
      keyId: '${data['key_id']}',
      issuerId: isIssuerId('${data['issuer_id']}')
          ? '${data['issuer_id']}'
          : askIssuer(),
      privateKey: '${data['private_key']}');
  Credentials.validateContents('ios', key.privateKey);
  if (!RegExp(r'^[A-Z0-9]{8,12}$').hasMatch(key.keyId)) {
    throw const FormatException(
        'App Store Connect returned an invalid Key ID.');
  }
  return key;
}

/// Runs [appleKeyLane] with the user's terminal attached for the password and
/// two-factor prompts. Returns null when fastlane fails.
Future<AppleApiKey?> createAppleApiKey(
    {required String appleId,
    required String role,
    required String keyName,
    required String Function() askIssuer,
    String itcTeamId = '',
    Logger logger = const Logger()}) async {
  final temp = Directory.systemTemp.createTempSync('torchinlane-apple-');
  try {
    File(p.join(temp.path, 'fastlane', 'Fastfile'))
      ..createSync(recursive: true)
      ..writeAsStringSync(appleKeyLane);
    final output = p.join(temp.path, 'key.json');
    final environment = const Toolchain().augmentedEnvironment({
      'FASTLANE_SKIP_UPDATE_CHECK': '1',
      'FASTLANE_HIDE_CHANGELOG': '1',
      'FASTLANE_HIDE_TIMESTAMP': '1',
      'FASTLANE_DONT_STORE_PASSWORD':
          Platform.environment['FASTLANE_DONT_STORE_PASSWORD'] ?? '1',
      'TORCHINLANE_APPLE_ID': appleId,
      'TORCHINLANE_KEY_ROLE': role,
      'TORCHINLANE_KEY_NAME': keyName,
      'TORCHINLANE_ITC_TEAM_ID': itcTeamId,
      'TORCHINLANE_OUTPUT': output,
    })
      // Fastlane cannot ask for the password or 2FA code in CI mode.
      ..remove('CI');
    final process = await Process.start(
        'fastlane', ['torchinlane_create_api_key'],
        workingDirectory: temp.path,
        environment: environment,
        includeParentEnvironment: false,
        mode: ProcessStartMode.inheritStdio);
    if (await process.exitCode != 0 || !File(output).existsSync()) {
      return null;
    }
    return readAppleKeyOutput(File(output).readAsStringSync(), askIssuer);
  } on ProcessException catch (e) {
    logger.error(
        'Cannot run fastlane: ${e.message}. Run `torchinlane doctor --fix`.');
    return null;
  } finally {
    temp.deleteSync(recursive: true);
  }
}
