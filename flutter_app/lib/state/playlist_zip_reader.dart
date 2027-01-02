import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:neomodern/src/rust/api/neomodern.dart';

/// A `.csv`, `.m3u`, or `.m3u8` file extracted from an Exportify / Google
/// Takeout `.zip` archive.
class ZipPlaylistFile {
  const ZipPlaylistFile({
    required this.name,
    required this.content,
  });

  final String name;
  final String content;
}

const int _eocdSig = 0x06054b50;
const int _cdSig = 0x02014b50;
const int _lfhSig = 0x04034b50;
const int _maxZipFiles = 100;
const int _maxEntryBytes = 16 * 1024 * 1024;
const int _maxTotalBytes = 32 * 1024 * 1024;

class _ZipEntryTooLarge implements Exception {
  const _ZipEntryTooLarge();
}

/// Collects decompressed bytes and aborts as soon as an entry would exceed
/// [limit], so a deflate bomb is never fully expanded in memory.
class _LimitedBytesSink implements Sink<List<int>> {
  _LimitedBytesSink(this.limit);

  final int limit;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int _length = 0;

  @override
  void add(List<int> data) {
    _length += data.length;
    if (_length > limit) throw const _ZipEntryTooLarge();
    _builder.add(data);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

/// Returns true when a playlist filename looks like Spotify "Liked Songs" or
/// YouTube Music "Favorites / Beğenilenler".
bool isFavoritesPlaylistName(String name) {
  final lower = name.toLowerCase();
  return lower.contains('liked') ||
      lower.contains('favorite') ||
      lower.contains('favourite') ||
      lower.contains('beğeni') ||
      lower.contains('begeni');
}

/// Extracts all `.csv`, `.m3u`, and `.m3u8` files from a standard ZIP archive
/// (stored or raw-deflate entries) without requiring external packages.
List<ZipPlaylistFile> extractPlaylistFilesFromZip(Uint8List bytes) {
  if (bytes.length < 22) {
    throw const FormatException('File is not a valid ZIP archive.');
  }
  final bd = ByteData.sublistView(bytes);

  // Locate End of Central Directory record from the tail (comment <= 65535 B).
  final minOff = (bytes.length - 22 - 65535).clamp(0, bytes.length - 22);
  int eocd = -1;
  for (int i = bytes.length - 22; i >= minOff; i--) {
    if (bd.getUint32(i, Endian.little) == _eocdSig) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) {
    throw const FormatException('ZIP central directory not found.');
  }

  final cdSize = bd.getUint32(eocd + 12, Endian.little);
  final cdOffset = bd.getUint32(eocd + 16, Endian.little);
  if (cdOffset + cdSize > bytes.length) {
    throw const FormatException('Corrupt ZIP central directory.');
  }

  final out = <ZipPlaylistFile>[];
  int pos = cdOffset;
  final cdEnd = cdOffset + cdSize;
  int totalBytes = 0;

  while (pos + 46 <= cdEnd && out.length < _maxZipFiles) {
    if (bd.getUint32(pos, Endian.little) != _cdSig) break;
    final method = bd.getUint16(pos + 10, Endian.little);
    final compSize = bd.getUint32(pos + 20, Endian.little);
    final uncompSize = bd.getUint32(pos + 24, Endian.little);
    final nameLen = bd.getUint16(pos + 28, Endian.little);
    final extraLen = bd.getUint16(pos + 30, Endian.little);
    final commentLen = bd.getUint16(pos + 32, Endian.little);
    final localOff = bd.getUint32(pos + 42, Endian.little);

    final nameStart = pos + 46;
    if (nameStart + nameLen > cdEnd) break;
    final rawPath = utf8.decode(
      bytes.sublist(nameStart, nameStart + nameLen),
      allowMalformed: true,
    );
    pos = nameStart + nameLen + extraLen + commentLen;

    if (rawPath.endsWith('/') || rawPath.contains('__MACOSX/')) continue;
    // Nothing is written to disk; only the final path segment is kept as a
    // display/playlist name, so `../` entries cannot escape anywhere.
    final baseName = rawPath
        .split('/')
        .last
        .split('\\')
        .last
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '')
        .trim();
    if (baseName.isEmpty || baseName.startsWith('._')) continue;
    final lower = baseName.toLowerCase();
    if (!lower.endsWith('.csv') &&
        !lower.endsWith('.m3u') &&
        !lower.endsWith('.m3u8')) {
      continue;
    }
    if (uncompSize > _maxEntryBytes || compSize > _maxEntryBytes) continue;
    if (localOff + 30 > bytes.length) continue;
    if (bd.getUint32(localOff, Endian.little) != _lfhSig) continue;

    final lfhNameLen = bd.getUint16(localOff + 26, Endian.little);
    final lfhExtraLen = bd.getUint16(localOff + 28, Endian.little);
    final dataStart = localOff + 30 + lfhNameLen + lfhExtraLen;
    final dataEnd = dataStart + compSize;
    if (dataEnd > bytes.length) continue;

    final slice = Uint8List.sublistView(bytes, dataStart, dataEnd);
    List<int> decoded;
    if (method == 0) {
      if (slice.length > _maxEntryBytes) continue;
      decoded = slice;
    } else if (method == 8) {
      // The decoded length is bounded while inflating; the header's declared
      // uncompressed size is only used for the cheap early rejection above.
      final limited = _LimitedBytesSink(_maxEntryBytes);
      try {
        final sink = ZLibDecoder(raw: true).startChunkedConversion(limited);
        sink.add(slice);
        sink.close();
        decoded = limited.takeBytes();
      } on _ZipEntryTooLarge {
        totalBytes += _maxEntryBytes;
        if (totalBytes > _maxTotalBytes) {
          throw const FormatException(
            'ZIP archive contains too much playlist data.',
          );
        }
        continue;
      } catch (_) {
        continue;
      }
    } else {
      continue;
    }
    if (decoded.length > _maxEntryBytes) continue;
    totalBytes += decoded.length;
    if (totalBytes > _maxTotalBytes) {
      throw const FormatException('ZIP archive contains too much playlist data.');
    }

    final text = utf8.decode(decoded, allowMalformed: true);
    if (text.trim().isEmpty) continue;
    out.add(ZipPlaylistFile(name: baseName, content: text));
  }

  return out;
}

String _csvEscape(String value) {
  final clean = value.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
  if (clean.contains(',') || clean.contains('"')) {
    return '"${clean.replaceAll('"', '""')}"';
  }
  return clean;
}

/// Converts online playlist tracks into an Exportify-compatible CSV string so
/// the existing local matcher and `pending_tracks` importer can preview and
/// import them without extra FFI endpoints.
String onlineTracksToExportifyCsv(List<UiOnlineTrack> tracks) {
  final sb = StringBuffer('Track Name,Artist Name(s),Album Name\n');
  for (final tr in tracks) {
    final title = tr.title.trim();
    if (title.isEmpty) continue;
    sb
      ..write(_csvEscape(title))
      ..write(',')
      ..write(_csvEscape(tr.artist))
      ..write(',')
      ..writeln(_csvEscape(tr.album));
  }
  return sb.toString();
}
