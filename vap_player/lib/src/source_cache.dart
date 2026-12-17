import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

/// The shared disk and in-flight identity for a network request.
class VapNetworkSource {
  VapNetworkSource(this.uri, Map<String, String>? headers)
    : headers = _normalize(headers);

  final Uri uri;
  final Map<String, List<String>> headers;

  late final String cacheKey = sha256
      .convert(utf8.encode(jsonEncode([uri.toString(), headers])))
      .toString();

  static Map<String, List<String>> _normalize(Map<String, String>? headers) {
    final normalized = SplayTreeMap<String, List<String>>();
    headers?.forEach((name, value) {
      normalized.putIfAbsent(name.toLowerCase(), () => []).add(value);
    });
    for (final values in normalized.values) {
      values.sort();
    }
    return Map.unmodifiable(
      normalized.map((name, values) {
        return MapEntry(name, List<String>.unmodifiable(values));
      }),
    );
  }
}

/// A consumer's share of an in-flight network transfer.
class VapNetworkLoad {
  VapNetworkLoad(this.filePath, this._release);

  final Future<String> filePath;
  void Function()? _release;

  void release() {
    _release?.call();
    _release = null;
  }
}

/// Materializes VAP data sources into local files, since the native VAP
/// libraries only play local file paths.
class SourceCache {
  SourceCache._();

  static Directory get _cacheDir =>
      Directory('${Directory.systemTemp.path}/vap_player_cache');

  static final _assets = <String, Future<String>>{};
  static final _network = <String, _NetworkTransfer>{};

  /// Copies a Flutter asset to a cache file once and returns its path.
  static Future<String> materializeAsset(String assetKey) =>
      _assets.putIfAbsent(
        assetKey,
        () => _loadAsset(assetKey).whenComplete(() {
          _assets.remove(assetKey);
        }),
      );

  static Future<String> _loadAsset(String assetKey) async {
    final key = sha1.convert(utf8.encode(assetKey));
    final file = File('${_cacheDir.path}/asset_$key.mp4');
    if (await _isCacheHit(file)) return file.path;
    final data = await rootBundle.load(assetKey);
    return _writeAtomically(file, (tempFile) async {
      await tempFile.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
    });
  }

  /// Acquires a shared transfer. Release the returned load when done.
  static VapNetworkLoad acquireNetwork(VapNetworkSource source) {
    final key = source.cacheKey;
    final transfer = _network.putIfAbsent(
      key,
      () => _NetworkTransfer(source, () => _network.remove(key)),
    );
    return transfer.acquire();
  }

  static Future<bool> _isCacheHit(File file) async =>
      await file.exists() && await file.length() > 0;

  static Future<String> _writeAtomically(
    File file,
    Future<void> Function(File) write,
  ) async {
    await file.parent.create(recursive: true);
    final staging = await file.parent.createTemp('partial_');
    try {
      final tempFile = File('${staging.path}/clip.mp4');
      await write(tempFile);
      if (await tempFile.length() == 0) {
        throw const FormatException('Empty VAP source');
      }
      await tempFile.rename(file.path);
      return file.path;
    } finally {
      await staging.delete(recursive: true);
    }
  }
}

class _NetworkTransfer {
  _NetworkTransfer(this.source, this.remove);

  final VapNetworkSource source;
  final void Function() remove;
  HttpClient? _client;
  int _consumers = 0;
  bool _finished = false;
  late final _result = _load().whenComplete(() {
    if (_finished) return;
    _finished = true;
    remove();
  });

  VapNetworkLoad acquire() {
    _consumers++;
    return VapNetworkLoad(_result, () {
      if (--_consumers != 0 || _finished) return;
      _finished = true;
      remove();
      _client?.close(force: true);
    });
  }

  void _checkActive() {
    if (_finished) throw const HttpException('VAP download cancelled');
  }

  Future<String> _load() async {
    final file = File(
      '${SourceCache._cacheDir.path}/net_v2_${source.cacheKey}.mp4',
    );
    try {
      if (await SourceCache._isCacheHit(file)) return file.path;
      _checkActive();
      final client = _client = HttpClient();
      return await SourceCache._writeAtomically(file, (tempFile) async {
        _checkActive();
        final request = await client.getUrl(source.uri);
        source.headers.forEach(request.headers.set);
        final response = await request.close();
        if (response.statusCode != HttpStatus.ok) {
          throw _DownloadStatusFailure(response.statusCode);
        }
        final sink = tempFile.openWrite();
        try {
          await sink.addStream(response);
        } finally {
          await sink.close();
        }
        _checkActive();
      });
    } on _DownloadStatusFailure catch (error, stack) {
      Error.throwWithStackTrace(
        HttpException('VAP download failed with HTTP ${error.code}'),
        stack,
      );
    } on Object catch (_, stack) {
      // HttpClient errors can embed a request URI or invalid header value.
      Error.throwWithStackTrace(
        const HttpException('VAP download failed'),
        stack,
      );
    } finally {
      _client?.close(force: true);
      _client = null;
    }
  }
}

class _DownloadStatusFailure implements Exception {
  const _DownloadStatusFailure(this.code);

  final int code;
}
