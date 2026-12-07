/*
 *     Copyright (C) 2026 NathStudio
 *
 *     NathPlayer is free software: you can redistribute it and/or modify
 *     it under the terms of the GNU General Public License as published by
 *     the Free Software Foundation, either version 3 of the License, or
 *     (at your option) any later version.
 *
 *     This program is distributed in the hope that it will be useful,
 *     but WITHOUT ANY WARRANTY; without even the implied warranty of
 *     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *     GNU General Public License for more details.
 */

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:nathplayer/plugins/plugin_manager.dart';
import 'package:nathplayer/plugins/plugin_manifest.dart';
import 'package:nathplayer/plugins/plugin_package.dart';
import 'package:nathplayer/utilities/flutter_toast.dart';
import 'package:nathplayer/widgets/mini_player_bottom_space.dart';

/// Lists installed plugins and lets the user import, disable or remove them.
class PluginsPage extends StatelessWidget {
  const PluginsPage({super.key});

  Future<void> _import(BuildContext context) async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['mplugin'],
    );
    if (result.isEmpty || !context.mounted) return;

    final path = result.single.path;
    if (path == null) return;

    try {
      final file = File(path);
      // Refuse before reading anything large into memory.
      if (await file.length() > PluginPackageLimits.maxPackageBytes) {
        throw const PluginException('Plugin file is larger than 2 MiB.');
      }
      final preview = PluginManager.instance.preview(await file.readAsBytes());
      if (!context.mounted) return;

      final accepted = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PluginConsentDialog(preview: preview),
      );
      if (accepted != true) return;

      await PluginManager.instance.install(preview);
      if (context.mounted) {
        showToast(context, '${preview.manifest.name} installed.');
      }
    } on PluginException catch (e) {
      if (context.mounted) showToast(context, e.message);
    } catch (_) {
      if (context.mounted) showToast(context, 'Could not import this plugin.');
    }
  }

  Future<void> _remove(BuildContext context, PluginRecord plugin) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${plugin.name}?'),
        content: const Text(
          'The plugin and the data it stored will be deleted. '
          'Songs you saved from it stay in your library but cannot be '
          'played until you install it again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await PluginManager.instance.uninstall(plugin.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Plugins')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _import(context),
        icon: const Icon(FluentIcons.add_24_filled),
        label: const Text('Import plugin'),
      ),
      body: ValueListenableBuilder<List<PluginRecord>>(
        valueListenable: PluginManager.instance.plugins,
        builder: (context, plugins, _) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
            children: [
              Card(
                elevation: 0,
                color: colorScheme.surfaceContainerLow,
                child: const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'NathPlayer does not include any music source. '
                    'Plugins are small programs made by other people that '
                    'tell the app where to find music. They run in a sandbox '
                    'and can only do what you allow when you install them. '
                    'NathPlayer does not provide, review or endorse plugins: '
                    'make sure that what you play or download is legal where '
                    'you live and respects the rights of its owners.',
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (plugins.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: Center(child: Text('No plugin installed yet.')),
                ),
              for (final plugin in plugins)
                _PluginTile(
                  plugin: plugin,
                  onRemove: () => _remove(context, plugin),
                ),
              const MiniPlayerBottomSpace(),
            ],
          );
        },
      ),
    );
  }
}

class _PluginTile extends StatelessWidget {
  const _PluginTile({required this.plugin, required this.onRemove});

  final PluginRecord plugin;
  final VoidCallback onRemove;

  String? get _problem => switch (plugin.status) {
    PluginStatus.ready => null,
    PluginStatus.tampered =>
      'The file changed since you approved it. Remove it and import it again.',
    PluginStatus.broken => 'The plugin file is missing or invalid.',
  };

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final problem = _problem;
    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        title: Text(plugin.name),
        subtitle: Text(
          problem ?? 'v${plugin.version} · ${plugin.author}',
          style: problem == null ? null : TextStyle(color: colorScheme.error),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Switch(
              value: plugin.enabled && plugin.status == PluginStatus.ready,
              onChanged: plugin.status == PluginStatus.ready
                  ? (value) => PluginManager.instance.setEnabled(
                      plugin.id,
                      enabled: value,
                    )
                  : null,
            ),
            IconButton(
              tooltip: 'Remove',
              icon: const Icon(FluentIcons.delete_24_regular),
              onPressed: onRemove,
            ),
          ],
        ),
      ),
    );
  }
}

/// Shows exactly what a plugin is allowed to do and asks for consent.
///
/// The text shown here is generated from the validated manifest, so a plugin
/// cannot show one thing and be granted another.
class PluginConsentDialog extends StatefulWidget {
  const PluginConsentDialog({required this.preview, super.key});

  final PluginInstallPreview preview;

  @override
  State<PluginConsentDialog> createState() => _PluginConsentDialogState();
}

class _PluginConsentDialogState extends State<PluginConsentDialog> {
  bool _understood = false;

  static const Map<String, String> _capabilityLabels = {
    'search': 'Search for songs',
    'suggest': 'Suggest search terms',
    'stream': 'Provide audio to play and download',
    'lyrics': 'Provide lyrics',
  };

  @override
  Widget build(BuildContext context) {
    final manifest = widget.preview.manifest;
    final existing = widget.preview.existing;
    final hosts = manifest.network.map((rule) => rule.pattern).toList()..sort();

    return AlertDialog(
      title: Text(
        existing == null ? 'Install ${manifest.name}?' : 'Update ${manifest.name}?',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Version ${manifest.version} · by ${manifest.author}'),
            Text('License: ${manifest.license}'),
            if (existing != null)
              Text('Replaces version ${existing.version}.'),
            const SizedBox(height: 8),
            Text(manifest.description),
            const SizedBox(height: 16),
            const Text(
              'This plugin will be able to:',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            for (final capability in manifest.capabilities.toList()..sort())
              Text('• ${_capabilityLabels[capability] ?? capability}'),
            const SizedBox(height: 12),
            const Text(
              'It can contact only these websites:',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            if (hosts.isEmpty)
              const Text('• none')
            else
              for (final host in hosts) Text('• $host'),
            if (manifest.storage) ...[
              const SizedBox(height: 12),
              const Text('• It can keep a small amount of private data.'),
            ],
            const SizedBox(height: 16),
            Text(
              'This plugin was not made or reviewed by NathStudio. '
              'You are responsible for what you play or download with it, '
              'including copyright and the terms of the websites it uses.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _understood,
              onChanged: (value) => setState(() => _understood = value ?? false),
              title: const Text('I understand and I trust this plugin.'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _understood ? () => Navigator.pop(context, true) : null,
          child: Text(existing == null ? 'Install' : 'Update'),
        ),
      ],
    );
  }
}
