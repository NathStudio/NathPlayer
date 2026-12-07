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

import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_js/flutter_js.dart';

/// Entry point of the isolate that hosts one plugin's JavaScript engine.
///
/// The worker contains NO policy: it only runs JavaScript and forwards the
/// plugin's `host.*` requests to the main isolate, which decides. Keeping the
/// engine in its own isolate means a plugin stuck in a loop cannot freeze the
/// app's UI; the main isolate simply kills the worker.
void pluginWorkerMain(SendPort toMain) {
  final inbox = ReceivePort();
  toMain.send(inbox.sendPort);

  JavascriptRuntime? runtime;

  void evaluate(String code) {
    final result = runtime!.evaluate(code);
    if (result.isError) {
      throw StateError(result.stringResult);
    }
    runtime!.executePendingJob();
  }

  inbox.listen((dynamic message) {
    final m = message as Map;
    try {
      switch (m['t']) {
        case 'init':
          runtime = getJavascriptRuntime(xhr: false);
          runtime!.onMessage('host', (dynamic args) {
            toMain.send({
              't': 'js',
              'data': args is String ? args : jsonEncode(args),
            });
          });
          evaluate(m['bootstrap'] as String);
          evaluate(m['script'] as String);
          toMain.send({'t': 'ready'});
        case 'call':
          evaluate(
            '__nathCall(${m['callId']}, ${jsonEncode(m['fn'])}, '
            '${jsonEncode(m['args'])})',
          );
        case 'resolve':
          evaluate('__nathResolve(${jsonEncode(m['json'])})');
      }
    } catch (e) {
      toMain.send({
        't': m['t'] == 'init' ? 'initError' : 'workerError',
        'callId': m['callId'],
        'error': e.toString(),
      });
    }
  });
}
