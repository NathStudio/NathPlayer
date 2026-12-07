// Checks a .mplugin file with the same code the app uses to read it.
//
//   dart run tool/validate_plugin.dart path/to/plugin.mplugin
import 'dart:io';

import 'package:nathplayer/plugins/plugin_manifest.dart';
import 'package:nathplayer/plugins/plugin_package.dart';

void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('Usage: dart run tool/validate_plugin.dart <file.mplugin>');
    exit(2);
  }
  try {
    final package = PluginPackage.parse(File(args.single).readAsBytesSync());
    final m = package.manifest;
    stdout
      ..writeln('OK  ${m.name} ${m.version} (${m.id})')
      ..writeln('    author:       ${m.author}')
      ..writeln('    capabilities: ${m.capabilities.join(', ')}')
      ..writeln(
        '    network:      '
        '${m.network.isEmpty ? 'none' : m.network.join(', ')}',
      )
      ..writeln('    storage:      ${m.storage}')
      ..writeln('    sha256:       ${package.sha256Hex}');
  } on PluginException catch (e) {
    stderr.writeln('INVALID: ${e.message}');
    exit(1);
  }
}
