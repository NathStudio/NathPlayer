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

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:nathplayer/plugins/plugin_manifest.dart';

/// Limits on what a plugin may do over the network. They are enforced by the
/// app (never by the plugin) and cannot be changed from plugin code.
class PluginNetworkLimits {
  const PluginNetworkLimits._();

  static const Duration requestTimeout = Duration(seconds: 20);
  static const int maxRequestBodyBytes = 256 * 1024;
  static const int maxResponseBytes = 5 * 1024 * 1024;
  static const int maxRedirects = 3;
  static const int maxRequestsPerMinute = 60;
  static const int maxConcurrentRequests = 8;
}

/// Request headers a plugin may never set itself.
const Set<String> _forbiddenRequestHeaders = {
  'host',
  'content-length',
  'connection',
  'transfer-encoding',
  'upgrade',
  'expect',
  'te',
  'trailer',
  'keep-alive',
  'proxy-authorization',
  'proxy-connection',
  'cookie2',
};

final RegExp _headerName = RegExp(r"^[A-Za-z0-9!#$%&'*+.^_`|~-]{1,64}$");
final RegExp _ipv4Literal = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

/// Whether [address] is a public, globally routable internet address.
///
/// Loopback, private, link-local, carrier-grade NAT, multicast, documentation,
/// translation and cloud-metadata ranges are all refused so that a plugin can
/// never reach the user's local network or the device itself.
bool isPublicAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    return _isPublicIPv4(bytes);
  }
  if (bytes.length != 16) return false;

  // IPv4-mapped (::ffff:a.b.c.d) must be judged by the embedded IPv4 address.
  final mapped =
      bytes.sublist(0, 10).every((b) => b == 0) &&
      bytes[10] == 0xff &&
      bytes[11] == 0xff;
  if (mapped) return _isPublicIPv4(bytes.sublist(12));

  if (bytes.every((b) => b == 0)) return false; // ::
  if (bytes.sublist(0, 15).every((b) => b == 0) && bytes[15] == 1) {
    return false; // ::1
  }
  final first = bytes[0];
  if (first == 0xff) return false; // multicast
  if ((first & 0xfe) == 0xfc) return false; // fc00::/7 unique local
  if (first == 0xfe && (bytes[1] & 0xc0) == 0x80) return false; // link-local
  if (first == 0x20 && bytes[1] == 0x02) return false; // 6to4
  if (first == 0x20 && bytes[1] == 0x01 && bytes[2] == 0 && bytes[3] == 0) {
    return false; // Teredo
  }
  if (first == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8) {
    return false; // documentation
  }
  if (first == 0 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b) {
    return false; // NAT64
  }
  // Only global unicast 2000::/3 is accepted.
  return (first & 0xe0) == 0x20;
}

bool _isPublicIPv4(List<int> b) {
  if (b.length != 4) return false;
  final a = b[0];
  final c = b[1];
  if (a == 0) return false; // "this" network
  if (a == 10) return false; // private
  if (a == 127) return false; // loopback
  if (a == 100 && c >= 64 && c <= 127) return false; // CGNAT
  if (a == 169 && c == 254) return false; // link-local, cloud metadata
  if (a == 172 && c >= 16 && c <= 31) return false; // private
  if (a == 192 && c == 0 && b[2] == 0) return false; // IETF protocol
  if (a == 192 && c == 0 && b[2] == 2) return false; // documentation
  if (a == 192 && c == 168) return false; // private
  if (a == 198 && (c == 18 || c == 19)) return false; // benchmarking
  if (a == 198 && c == 51 && b[2] == 100) return false; // documentation
  if (a == 203 && c == 0 && b[2] == 113) return false; // documentation
  if (a >= 224) return false; // multicast, reserved, broadcast
  return true;
}

/// Parses [raw] and checks it against the manifest. Does not touch the
/// network. Throws [PluginException] when the URL is not allowed.
Uri validatePluginUrl(String raw, PluginManifest manifest) {
  if (raw.length > 2000) {
    throw const PluginException('URL is too long.');
  }
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
    throw const PluginException('Only https:// URLs are allowed.');
  }
  if (uri.userInfo.isNotEmpty) {
    throw const PluginException('URLs with credentials are not allowed.');
  }
  if (uri.hasPort && uri.port != 443) {
    throw const PluginException('Only the default https port is allowed.');
  }
  final host = uri.host.toLowerCase();
  if (_ipv4Literal.hasMatch(host) || host.contains(':') || host.endsWith('.')) {
    throw const PluginException('IP addresses are not allowed as hosts.');
  }
  if (!manifest.allowsHost(host)) {
    throw PluginException('Host "$host" is not in the plugin permissions.');
  }
  return uri;
}

/// Throws unless [host] resolves only to public addresses.
Future<void> assertPublicHostName(
  String host, {
  Future<List<InternetAddress>> Function(String host)? resolver,
}) async {
  final List<InternetAddress> addresses;
  try {
    addresses = await (resolver ?? InternetAddress.lookup)(host);
  } on SocketException {
    throw PluginException('Could not resolve "$host".');
  }
  if (addresses.isEmpty || !addresses.every(isPublicAddress)) {
    throw PluginException('"$host" is not a public address.');
  }
}

/// Result of a request made on behalf of a plugin.
class PluginHttpResponse {
  const PluginHttpResponse({
    required this.status,
    required this.contentType,
    required this.body,
  });

  final int status;
  final String? contentType;
  final String body;
}

/// Performs HTTP requests for one plugin under the rules of its manifest.
///
/// Every request (and every redirect hop) is re-validated, the destination is
/// resolved locally and *pinned*: the socket connects to the address that was
/// checked, so DNS rebinding cannot swap in a private address afterwards.
class PluginHttp {
  PluginHttp(
    this.manifest, {
    Future<List<InternetAddress>> Function(String host)? resolver,
  }) : _resolver = resolver ?? ((host) => InternetAddress.lookup(host));

  final PluginManifest manifest;
  final Future<List<InternetAddress>> Function(String host) _resolver;

  final List<DateTime> _recent = [];
  int _inFlight = 0;

  Future<PluginHttpResponse> request({
    required String method,
    required String url,
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final upper = method.toUpperCase();
    if (upper != 'GET' && upper != 'POST') {
      throw const PluginException('Only GET and POST are allowed.');
    }

    final bodyBytes = body == null ? null : utf8.encode(body);
    if (bodyBytes != null &&
        bodyBytes.length > PluginNetworkLimits.maxRequestBodyBytes) {
      throw const PluginException('Request body is too large.');
    }
    if (upper == 'GET' && bodyBytes != null) {
      throw const PluginException('GET requests cannot have a body.');
    }

    _checkRate();
    _inFlight++;
    try {
      return await _run(upper, url, headers, bodyBytes).timeout(
        PluginNetworkLimits.requestTimeout,
        onTimeout: () => throw const PluginException('Request timed out.'),
      );
    } finally {
      _inFlight--;
    }
  }

  void _checkRate() {
    final now = DateTime.now();
    _recent.removeWhere((t) => now.difference(t) > const Duration(minutes: 1));
    if (_recent.length >= PluginNetworkLimits.maxRequestsPerMinute) {
      throw const PluginException('Too many requests (rate limit).');
    }
    if (_inFlight >= PluginNetworkLimits.maxConcurrentRequests) {
      throw const PluginException('Too many simultaneous requests.');
    }
    _recent.add(now);
  }

  Future<PluginHttpResponse> _run(
    String method,
    String url,
    Map<String, String> headers,
    List<int>? bodyBytes,
  ) async {
    var currentMethod = method;
    var currentBody = bodyBytes;
    var uri = validatePluginUrl(url, manifest);

    for (var hop = 0; hop <= PluginNetworkLimits.maxRedirects; hop++) {
      final addresses = await _resolvePublic(uri.host);
      final client = HttpClient()
        ..autoUncompress = true
        ..userAgent = 'NathPlayer-Plugin/${manifest.id}'
        ..connectionTimeout = const Duration(seconds: 10)
        ..findProxy = ((_) => 'DIRECT')
        ..connectionFactory = (target, proxyHost, proxyPort) {
          // Connect to the address we validated, never to a fresh lookup.
          return Socket.startConnect(addresses.first, target.port);
        };

      try {
        final request = await client.openUrl(currentMethod, uri);
        request.followRedirects = false;
        request.maxRedirects = 0;
        _applyHeaders(request, headers);
        if (currentBody != null) {
          request.contentLength = currentBody.length;
          request.add(currentBody);
        }
        final response = await request.close();

        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>();
          if (location == null) {
            throw const PluginException('Redirect without a location.');
          }
          uri = validatePluginUrl(uri.resolve(location).toString(), manifest);
          if (response.statusCode != 307 && response.statusCode != 308) {
            currentMethod = 'GET';
            currentBody = null;
          }
          continue;
        }

        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          bytes.add(chunk);
          if (bytes.length > PluginNetworkLimits.maxResponseBytes) {
            throw const PluginException('Response is too large.');
          }
        }
        return PluginHttpResponse(
          status: response.statusCode,
          contentType: response.headers.contentType?.mimeType,
          body: utf8.decode(bytes.takeBytes(), allowMalformed: true),
        );
      } finally {
        client.close(force: true);
      }
    }
    throw const PluginException('Too many redirects.');
  }

  /// Downloads [url] into [sink] (for offline songs) with the same checks as
  /// [request]: declared host only, public address only, pinned connection,
  /// at most [maxBytes] bytes. Returns the number of bytes written.
  Future<int> download({
    required String url,
    required StreamConsumer<List<int>> sink,
    Map<String, String> headers = const {},
    int maxBytes = 300 * 1024 * 1024,
  }) async {
    var uri = validatePluginUrl(url, manifest);
    for (var hop = 0; hop <= PluginNetworkLimits.maxRedirects; hop++) {
      final addresses = await _resolvePublic(uri.host);
      final client = HttpClient()
        ..findProxy = ((_) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 10)
        ..idleTimeout = const Duration(seconds: 15)
        ..connectionFactory = (target, proxyHost, proxyPort) =>
            Socket.startConnect(addresses.first, target.port);
      try {
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        request.maxRedirects = 0;
        _applyHeaders(request, headers);
        final response = await request.close();
        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>();
          if (location == null) {
            throw const PluginException('Redirect without a location.');
          }
          uri = validatePluginUrl(uri.resolve(location).toString(), manifest);
          continue;
        }
        if (response.statusCode != 200 && response.statusCode != 206) {
          await response.drain<void>();
          throw PluginException('Download failed (${response.statusCode}).');
        }
        var written = 0;
        await sink.addStream(
          response.map((chunk) {
            written += chunk.length;
            if (written > maxBytes) {
              throw const PluginException('Download is too large.');
            }
            return chunk;
          }).timeout(
            const Duration(seconds: 30),
            onTimeout: (sink) =>
                sink.addError(const PluginException('Download stalled.')),
          ),
        );
        return written;
      } finally {
        client.close(force: true);
      }
    }
    throw const PluginException('Too many redirects.');
  }

  /// Confirms [host] resolves only to public addresses. Used before the app
  /// hands a plugin-provided URL to a component it cannot pin itself.
  Future<void> assertPublicHost(String host) async {
    await _resolvePublic(host);
  }

  Future<List<InternetAddress>> _resolvePublic(String host) async {
    final List<InternetAddress> addresses;
    try {
      addresses = await _resolver(host);
    } on SocketException {
      throw PluginException('Could not resolve "$host".');
    }
    if (addresses.isEmpty) {
      throw PluginException('Could not resolve "$host".');
    }
    // One private answer is enough to refuse: a mixed answer is a classic
    // rebinding trick.
    if (!addresses.every(isPublicAddress)) {
      throw PluginException('"$host" resolves to a non-public address.');
    }
    return addresses;
  }

  void _applyHeaders(HttpClientRequest request, Map<String, String> headers) {
    if (headers.length > 20) {
      throw const PluginException('Too many request headers.');
    }
    for (final entry in headers.entries) {
      final name = entry.key.trim();
      final value = entry.value;
      if (!_headerName.hasMatch(name) ||
          _forbiddenRequestHeaders.contains(name.toLowerCase()) ||
          value.length > 2000 ||
          value.contains('\r') ||
          value.contains('\n')) {
        throw PluginException('Header "$name" is not allowed.');
      }
      request.headers.set(name, value);
    }
  }
}
