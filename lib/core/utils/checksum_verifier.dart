import 'dart:io';
import 'dart:isolate';
import 'package:crypto/crypto.dart';

/// Verifies file checksums using MD5 or SHA256 with constant-memory streaming.
class ChecksumVerifier {
  static final _hexRegex = RegExp(r'^[a-f0-9]+$');

  /// Auto-detect algorithm from hash length.
  /// MD5 = 32 hex chars, SHA256 = 64 hex chars.
  static String? detectAlgorithm(String hash) {
    final cleaned = hash.trim().toLowerCase();
    if (cleaned.length == 32 && _hexRegex.hasMatch(cleaned)) {
      return 'md5';
    } else if (cleaned.length == 64 && _hexRegex.hasMatch(cleaned)) {
      return 'sha256';
    }
    return null;
  }

  /// Compute checksum of a file using the specified algorithm.
  /// Streams chunks in a background isolate to avoid blocking UI and prevent OOM on large files.
  static Future<String> computeChecksum(
      String filePath, String algorithm) async {
    final algo = algorithm.trim().toLowerCase();
    return Isolate.run(() => _computeChecksumStreaming(filePath, algo));
  }

  /// Verify a file against an expected checksum.
  /// Returns 'match' or 'mismatch'.
  static Future<String> verify(
      String filePath, String expectedChecksum, String algorithm) async {
    final computed = await computeChecksum(filePath, algorithm);
    final expected = expectedChecksum.trim().toLowerCase();
    return computed == expected ? 'match' : 'mismatch';
  }

  static Future<String> _computeChecksumStreaming(
      String filePath, String algorithm) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw Exception('File not found: $filePath');
    }

    final Hash hasher;
    switch (algorithm) {
      case 'md5':
        hasher = md5;
        break;
      case 'sha256':
        hasher = sha256;
        break;
      default:
        throw Exception('Unsupported algorithm: $algorithm');
    }

    final digest = await hasher.bind(file.openRead()).first;
    return digest.toString();
  }
}
