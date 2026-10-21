import 'dart:io';

/// Opens [url] in the default browser; false when that is not possible.
Future<bool> openInBrowser(String url) async {
  try {
    final ProcessResult result;
    if (Platform.isMacOS) {
      result = await Process.run('open', [url]);
    } else if (Platform.isLinux) {
      result = await Process.run('xdg-open', [url]);
    } else if (Platform.isWindows) {
      result =
          await Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);
    } else {
      return false;
    }
    return result.exitCode == 0;
  } catch (_) {
    return false;
  }
}
