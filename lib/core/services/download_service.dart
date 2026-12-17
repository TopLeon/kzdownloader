import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:rhttp_plus/rhttp_plus.dart';

import 'package:kzdownloader/core/download/logic/idm_downloader.dart'
    show ProxyConfig;

ClientSettings _buildClientSettings({ProxyConfig? proxy}) {
  if (proxy != null && proxy.host.isNotEmpty) {
    final scheme = proxy.type == 'socks5' ? 'socks5' : 'http';
    final auth = (proxy.username != null && proxy.username!.isNotEmpty)
        ? '${Uri.encodeComponent(proxy.username!)}:${Uri.encodeComponent(proxy.password ?? '')}@'
        : '';
    final proxyUrl = '$scheme://$auth${proxy.host}:${proxy.port}';
    return ClientSettings(
      emulator: Emulation.chrome136,
      redirectSettings: const RedirectSettings.limited(10),
      proxySettings: ProxySettings.proxy(proxyUrl),
    );
  }
  return const ClientSettings(
    emulator: Emulation.chrome136,
    redirectSettings: RedirectSettings.limited(10),
  );
}

Future<Map<String, String>> getHeadInfo(
  String url,
  Map<String, String> headers, {
  ProxyConfig? proxy,
}) async {
  // Clean headers (skip 'host' like in the Rust code)
  final cleanedHeaders = Map<String, String>.from(headers)
    ..removeWhere((k, _) => k.toLowerCase() == 'host');

  final settings = _buildClientSettings(proxy: proxy);

  // Try HEAD request
  List<(String, String)>? responseHeaders;
  try {
    final response = await Rhttp.head(
      url,
      headers: HttpHeaders.rawMap(cleanedHeaders),
      settings: settings,
    );
    if (response.statusCode >= 200 && response.statusCode < 300) {
      responseHeaders = response.headers;
    }
  } catch (e) {
    debugPrint('HEAD request failed, attempting streaming Range GET fallback: $e');
  }

  // Fallback to streaming 1-byte Range GET if HEAD failed or returned non-2xx.
  // Never use Rhttp.get here because it downloads the entire file into RAM.
  if (responseHeaders == null) {
    try {
      final fallbackHeaders = Map<String, String>.from(cleanedHeaders);
      fallbackHeaders.putIfAbsent('range', () => 'bytes=0-0');

      final streamResponse = await Rhttp.getStream(
        url,
        headers: HttpHeaders.rawMap(fallbackHeaders),
        settings: settings,
      );

      final isGetSuccess =
          streamResponse.statusCode >= 200 && streamResponse.statusCode < 300;
      if (!isGetSuccess && streamResponse.statusCode != 206) {
        throw Exception('Fallback GET failed: ${streamResponse.statusCode}');
      }

      responseHeaders = streamResponse.headers;

      // Immediately cancel the body stream so we don't download the file
      final sub = streamResponse.body.listen((_) {}, onError: (_) {});
      await sub.cancel();

      final resultHeaders = <String, String>{};
      for (final header in responseHeaders) {
        resultHeaders[header.$1.toLowerCase()] = header.$2;
      }

      // For 206 Partial Content, extract total size from Content-Range (e.g., "bytes 0-0/12345")
      if (streamResponse.statusCode == 206) {
        resultHeaders['accept-ranges'] = 'bytes';
        final contentRange = resultHeaders['content-range'];
        if (contentRange != null) {
          final slashIndex = contentRange.lastIndexOf('/');
          if (slashIndex != -1) {
            final totalStr = contentRange.substring(slashIndex + 1).trim();
            if (int.tryParse(totalStr) != null) {
              resultHeaders['content-length'] = totalStr;
            }
          }
        }
      }

      return resultHeaders;
    } catch (e) {
      throw Exception('GET fallback failed: $e');
    }
  }

  // Extract headers (lowercase keys)
  final resultHeaders = <String, String>{};
  for (final header in responseHeaders) {
    resultHeaders[header.$1.toLowerCase()] = header.$2;
  }

  return resultHeaders;
}

// Stream-based variant that returns a Stream<Uint8List> for compatibility with existing code
Stream<Uint8List> downloadChunkStream(
  String url,
  int start,
  int end,
  Map<String, String> headers, {
  ProxyConfig? proxy,
}) async* {
  if (start > end && end != -1) {
    throw Exception('Invalid range: start > end');
  }

  // Clean headers (skip 'host')
  final cleanedHeaders = Map<String, String>.from(headers)
    ..removeWhere((k, _) => k.toLowerCase() == 'host');

  // Add Range header for partial download if needed
  final requestedRange = start > 0 || end != -1;
  if (requestedRange) {
    if (end == -1) {
      cleanedHeaders['range'] = 'bytes=$start-';
    } else {
      cleanedHeaders['range'] = 'bytes=$start-$end';
    }
  }

  final settings = _buildClientSettings(proxy: proxy);

  // Get streaming response
  final streamResponse = await Rhttp.getStream(
    url,
    headers: HttpHeaders.rawMap(cleanedHeaders),
    settings: settings,
  );

  // If we requested a non-zero offset and server returned 200 OK instead of 206,
  // the server ignored our Range header — writing from byte 0 at offset `start`
  // would corrupt the file.
  if (start > 0 && streamResponse.statusCode == 200) {
    final sub = streamResponse.body.listen((_) {}, onError: (_) {});
    await sub.cancel();
    throw Exception(
        'Server ignored Range header (returned 200 instead of 206 for start=$start)');
  }

  final isSuccess =
      streamResponse.statusCode >= 200 && streamResponse.statusCode < 300;
  if (!isSuccess && streamResponse.statusCode != 206) {
    // 206 = Partial Content
    throw Exception('Server refused connection: ${streamResponse.statusCode}');
  }

  // Stream chunks without redundant copies when chunk is already Uint8List
  await for (final chunk in streamResponse.body) {
    yield chunk;
  }
}

// Original sink-based variant
Future<void> downloadChunk(
  StreamSink<List<int>> streamSink,
  String url,
  int start,
  int end,
  Map<String, String> headers,
) async {
  if (start > end) {
    throw Exception('Invalid range: start > end');
  }

  // Clean headers (skip 'host')
  final cleanedHeaders = Map<String, String>.from(headers)
    ..removeWhere((k, _) => k.toLowerCase() == 'host');

  // Add Range header for partial download
  cleanedHeaders['range'] = 'bytes=$start-$end';

  final settings = _buildClientSettings();

  // Get streaming response
  final streamResponse = await Rhttp.getStream(
    url,
    headers: HttpHeaders.rawMap(cleanedHeaders),
    settings: settings,
  );

  if (start > 0 && streamResponse.statusCode == 200) {
    final sub = streamResponse.body.listen((_) {}, onError: (_) {});
    await sub.cancel();
    throw Exception(
        'Server ignored Range header (returned 200 instead of 206 for start=$start)');
  }

  final isSuccess =
      streamResponse.statusCode >= 200 && streamResponse.statusCode < 300;
  if (!isSuccess && streamResponse.statusCode != 206) {
    // 206 = Partial Content
    throw Exception('Server refused connection: ${streamResponse.statusCode}');
  }

  // Stream chunks to the sink
  await for (final chunk in streamResponse.body) {
    streamSink.add(chunk);
  }
}
