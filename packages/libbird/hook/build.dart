import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

// The platform name tool/libbird_native.sh knows a build by, or null for one it
// has no prebuilt copy for.
String? _nativePlatform(BuildInput input) {
  try {
    if (!input.config.buildCodeAssets) return null;
    final code = input.config.code;
    final os = code.targetOS.name;
    final architecture = code.targetArchitecture.name;
    if (os == 'macos' && architecture == 'arm64') return 'macos-arm64';
    if (os == 'android' && architecture == 'arm64') return 'android-arm64-v8a';
    if (os == 'linux' && architecture == 'x64') return 'linux-x64';
    if (os == 'linux' && architecture == 'arm64') return 'linux-arm64';
    if (os == 'windows' && architecture == 'x64') return 'windows-x64';
  } catch (_) {
    // The build does not say what it is for; compiling is the safe reading.
  }
  return null;
}

bool _buildsForIOS(BuildInput input) {
  try {
    return input.config.buildCodeAssets &&
        input.config.code.targetOS.name == 'ios';
  } catch (_) {
    return false;
  }
}

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    // The iOS app's Xcode build prepares the engine, through
    // tool/xcode_ios_engine.sh.
    if (_buildsForIOS(input)) return;

    // On Windows the plugin's own CMake file does all of this, with the bash of
    // Git for Windows, which is not the one `bash` finds by itself there.
    if (Platform.isWindows) {
      stdout.writeln(
        'libbird: the Windows build prepares its native code in CMake.',
      );
      return;
    }

    final packageRoot = Directory.fromUri(input.packageRoot);
    final bootstrapScript = File(
      '${packageRoot.path}/tool/ensure_ladybird_source.sh',
    );
    final nativeScript = File('${packageRoot.path}/tool/libbird_native.sh');
    final versionFile = File(
      '${packageRoot.path}/third_party/ladybird.version',
    );

    output.dependencies.addAll([
      bootstrapScript.uri,
      nativeScript.uri,
      versionFile.uri,
    ]);

    // With a prebuilt copy there is nothing to compile, so there is no need for
    // the Ladybird checkout either: skip cloning it. The platform builds fetch
    // the copy themselves (see tool/libbird_native.sh).
    final platform = _nativePlatform(input);
    final modeResult = await Process.run('bash', [
      nativeScript.path,
      'mode',
      ?platform,
    ], workingDirectory: packageRoot.path);
    stderr.write(modeResult.stderr);
    if (modeResult.exitCode != 0) {
      throw ProcessException(
        'bash',
        [nativeScript.path, 'mode'],
        'Could not decide between a prebuilt and a local native build.',
        modeResult.exitCode,
      );
    }
    if (modeResult.stdout.toString().trim() == 'prebuilt') {
      stdout.writeln(
        'libbird: using the prebuilt native copy; not preparing the Ladybird '
        'checkout.',
      );
      return;
    }

    final result = await Process.run('bash', [
      bootstrapScript.path,
    ], workingDirectory: packageRoot.path);

    stdout.write(result.stdout);
    stderr.write(result.stderr);

    if (result.exitCode != 0) {
      throw ProcessException(
        'bash',
        [bootstrapScript.path],
        'Failed to prepare the Ladybird checkout.',
        result.exitCode,
      );
    }
  });
}
