import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../shell/toolchain.dart';
import '../shell/logger.dart';

/// App permissions the service account gets on the configured app: read app
/// data, release to testing and production, and upload store texts/images.
const playAppPermissions = [
  'CAN_VIEW_NON_FINANCIAL_DATA',
  'CAN_MANAGE_TRACK_APKS',
  'CAN_MANAGE_PUBLIC_APKS',
  'CAN_MANAGE_PUBLIC_LISTING',
  'CAN_MANAGE_DRAFT_APPS',
];

/// Scopes of the one browser login: Cloud setup plus the Play Console invite.
const googleSetupScopes = [
  'openid',
  'https://www.googleapis.com/auth/userinfo.email',
  'https://www.googleapis.com/auth/cloud-platform',
  'https://www.googleapis.com/auth/androidpublisher',
];

/// The Play Console developer account ID from a pasted ID or any Play Console
/// URL (`play.google.com/console/u/0/developers/<id>/...`). The Play API has
/// no endpoint that lists a user's developer accounts.
String? parseDeveloperId(String input) {
  final text = input.trim().replaceAll(RegExp('^["\']+|["\']+\$'), '');
  if (RegExp(r'^\d{10,25}$').hasMatch(text)) return text;
  return RegExp(r'/developers/(\d{10,25})(?:\D|$)').firstMatch(text)?.group(1);
}

String playUsersUrl(String developerId) =>
    'https://play.google.com/console/u/0/developers/$developerId/users-and-permissions';

class GoogleApiException implements Exception {
  GoogleApiException(this.status, this.reason, this.message);
  final int status;
  final String reason;
  final String message;

  bool get keyCreationBlocked =>
      message.contains('disableServiceAccountKeyCreation');

  @override
  String toString() =>
      'Google API error $status${reason.isEmpty ? '' : ' $reason'}: $message';
}

/// Google Cloud and Play Developer API calls made with the user's own token.
class GoogleCloudClient {
  GoogleCloudClient(this.token,
      {http.Client? client, this.retryDelay = const Duration(seconds: 2)})
      : _client = client ?? http.Client();

  final String token;
  final Duration retryDelay;
  final http.Client _client;

  void close() => _client.close();

  /// [quotaProject] bills the call to that project, where the API is enabled,
  /// instead of to the OAuth client's project.
  Future<Map<String, dynamic>> call(String method, Uri uri,
      {Object? body, String? quotaProject}) async {
    final request = http.Request(method, uri)
      ..headers['Authorization'] = 'Bearer $token'
      ..headers['Accept'] = 'application/json';
    if (quotaProject != null) {
      request.headers['x-goog-user-project'] = quotaProject;
    }
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final response = await http.Response.fromStream(
        await _client.send(request).timeout(const Duration(seconds: 60)));
    Map<String, dynamic> data = {};
    try {
      if (response.body.trim().isNotEmpty) {
        data = Map<String, dynamic>.from(jsonDecode(response.body) as Map);
      }
    } catch (_) {}
    if (response.statusCode >= 300) {
      final error = data['error'] is Map ? data['error'] as Map : const {};
      throw GoogleApiException(response.statusCode, '${error['status'] ?? ''}',
          '${error['message'] ?? response.reasonPhrase ?? 'request failed'}');
    }
    return data;
  }

  /// Retries what Google reports while a just-created project, API or
  /// account propagates (disabled API, missing account).
  Future<T> _settled<T>(Future<T> Function() action,
      {bool notFound = false}) async {
    for (var attempt = 0;; attempt++) {
      try {
        return await action();
      } on GoogleApiException catch (e) {
        final propagating = (e.status == 403 &&
                (e.message.contains('has not been used') ||
                    e.message.contains('is disabled') ||
                    e.reason == 'SERVICE_DISABLED')) ||
            (notFound && e.status == 404);
        if (!propagating || attempt == 5) rethrow;
        await Future<void>.delayed(retryDelay * (1 << attempt));
      }
    }
  }

  Future<Map<String, dynamic>> _wait(
      Map<String, dynamic> operation, String base) async {
    var op = operation;
    for (var i = 0; op['done'] != true; i++) {
      if (i == 90) throw StateError('Google operation ${op['name']} timed out');
      await Future<void>.delayed(retryDelay);
      op = await call('GET', Uri.parse('$base/${op['name']}'));
    }
    if (op['error'] is Map) {
      throw StateError(
          'Google operation failed: ${(op['error'] as Map)['message']}');
    }
    return op;
  }

  /// Creates `torchinlane-xxxxxx`; returns its ID.
  Future<String> createProject(String displayName, {Random? random}) async {
    random ??= Random.secure();
    const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
    for (var attempt = 0;; attempt++) {
      final id =
          'torchinlane-${List.generate(6, (_) => alphabet[random!.nextInt(alphabet.length)]).join()}';
      try {
        final op = await call(
            'POST',
            Uri.parse(
                'https://cloudresourcemanager.googleapis.com/v3/projects'),
            body: {'projectId': id, 'displayName': displayName});
        await _wait(op, 'https://cloudresourcemanager.googleapis.com/v3');
        return id;
      } on GoogleApiException catch (e) {
        if (e.status != 409 || attempt == 4) rethrow;
      }
    }
  }

  Future<void> enableServices(String project, List<String> services) async {
    final op = await call(
        'POST',
        Uri.parse(
            'https://serviceusage.googleapis.com/v1/projects/$project/services:batchEnable'),
        body: {'serviceIds': services});
    await _wait(op, 'https://serviceusage.googleapis.com/v1');
  }

  Uri _accounts(String project, [List<String> rest = const []]) => Uri(
      scheme: 'https',
      host: 'iam.googleapis.com',
      pathSegments: ['v1', 'projects', project, 'serviceAccounts', ...rest]);

  /// Reuses or creates `<accountId>@<project>.iam.gserviceaccount.com`.
  Future<String> ensureServiceAccount(String project, String accountId) async {
    final email = '$accountId@$project.iam.gserviceaccount.com';
    try {
      await _settled(() =>
          call('GET', _accounts(project, [email]), quotaProject: project));
      return email;
    } on GoogleApiException catch (e) {
      if (e.status != 404) rethrow;
    }
    await _settled(
        () => call('POST', _accounts(project), quotaProject: project, body: {
              'accountId': accountId,
              'serviceAccount': {'displayName': 'Torchinlane release uploads'}
            }));
    return email;
  }

  /// A new JSON key; Google returns the private key only in this response.
  Future<String> createKey(String project, String email) async {
    try {
      final key = await _settled(
          () => call('POST', _accounts(project, [email, 'keys']),
              quotaProject: project, body: {}),
          notFound: true);
      return utf8.decode(base64Decode(key['privateKeyData'] as String));
    } on GoogleApiException catch (e) {
      if (!e.keyCreationBlocked) rethrow;
      throw StateError(
          'Your Google Cloud organization blocks service account keys '
          '(iam.disableServiceAccountKeyCreation). Ask an organization admin to '
          'allow keys for project $project, or use keyless CI: '
          'torchinlane credentials bootstrap-google --project-id $project --repository OWNER/REPO');
    }
  }

  Uri _play(String developerId, List<String> rest,
          [Map<String, String>? query]) =>
      Uri(
          scheme: 'https',
          host: 'androidpublisher.googleapis.com',
          pathSegments: [
            'androidpublisher',
            'v3',
            'developers',
            developerId,
            ...rest
          ],
          queryParameters: query);

  /// Invites [email] to the Play Console developer account and grants it
  /// [playAppPermissions] on [packageName]. Safe to repeat.
  Future<void> grantPlayAccess(
      {required String developerId,
      required String email,
      required String packageName,
      required String quotaProject}) async {
    final grant = {
      'packageName': packageName,
      'appLevelPermissions': playAppPermissions
    };
    Future<void> invite(Map<String, Object> body) async {
      try {
        await call('POST', _play(developerId, ['users']),
            body: body, quotaProject: quotaProject);
      } on GoogleApiException catch (e) {
        if (e.status != 409) rethrow;
      }
    }

    try {
      await invite({
        'email': email,
        'grants': [grant]
      });
    } on GoogleApiException catch (e) {
      if (e.status != 400) rethrow;
      await invite({'email': email});
    }
    try {
      await call('POST', _play(developerId, ['users', email, 'grants']),
          body: grant, quotaProject: quotaProject);
    } on GoogleApiException catch (e) {
      if (e.status != 409) rethrow;
      await call(
          'PATCH',
          _play(developerId, ['users', email, 'grants', packageName],
              {'updateMask': 'appLevelPermissions'}),
          body: {'appLevelPermissions': playAppPermissions},
          quotaProject: quotaProject);
    }
  }
}

/// One browser login through the Google Cloud CLI, kept in a temporary gcloud
/// configuration so the user's own gcloud and ADC credentials are untouched.
class GcloudLogin {
  GcloudLogin({Logger logger = const Logger()}) : _logger = logger;
  final Logger _logger;
  Directory? _config;

  Map<String, String> get _environment =>
      const Toolchain(logger: Logger()).augmentedEnvironment({
        'CLOUDSDK_CONFIG': _config!.path,
        'CLOUDSDK_CORE_DISABLE_USAGE_REPORTING': 'true',
      });

  /// `TORCHINLANE_GOOGLE_ACCESS_TOKEN` skips the login (an already scoped token).
  Future<String> accessToken() async {
    final supplied = Platform.environment['TORCHINLANE_GOOGLE_ACCESS_TOKEN'];
    if (supplied != null && supplied.isNotEmpty) return supplied;
    try {
      await Process.run('gcloud', ['--version'],
          environment:
              const Toolchain(logger: Logger()).augmentedEnvironment());
    } on ProcessException {
      throw StateError('The Google Cloud CLI is required for Google setup. '
          'Install it (macOS: brew install --cask gcloud-cli, others: '
          'https://cloud.google.com/sdk/docs/install) and run this again.');
    }
    _config = Directory.systemTemp.createTempSync('torchinlane-gcloud-');
    _logger.info(
        'Sign in with the Google account that owns your Play Console developer account.');
    final login = await Process.start(
        'gcloud',
        [
          'auth',
          'application-default',
          'login',
          '--scopes=${googleSetupScopes.join(',')}'
        ],
        environment: _environment,
        mode: ProcessStartMode.inheritStdio);
    if (await login.exitCode != 0) throw StateError('Google sign-in failed.');
    final token = await Process.run(
        'gcloud', ['auth', 'application-default', 'print-access-token'],
        environment: _environment);
    final value = '${token.stdout}'.trim();
    if (token.exitCode != 0 || value.isEmpty) {
      throw StateError(
          'Could not read the Google access token: ${token.stderr}');
    }
    return value;
  }

  /// Revokes the login's refresh token and removes the temporary configuration.
  Future<void> close() async {
    final config = _config;
    if (config == null) return;
    try {
      await Process.run(
          'gcloud', ['auth', 'application-default', 'revoke', '--quiet'],
          environment: _environment);
    } catch (_) {}
    if (config.existsSync()) config.deleteSync(recursive: true);
    _config = null;
  }
}
