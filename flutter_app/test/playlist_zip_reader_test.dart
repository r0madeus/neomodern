import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/playlist_zip_reader.dart';

Uint8List _buildMinimalZip(
  Map<String, String> files, {
  bool deflate = false,
  int? declaredUncompressed,
}) {
  final localParts = <int>[];
  final cdParts = <int>[];
  final offsets = <int>[];
  final rawDeflate = ZLibEncoder(raw: true);

  void writeU16(List<int> buf, int v) => buf.addAll([v & 0xff, (v >> 8) & 0xff]);
  void writeU32(List<int> buf, int v) => buf.addAll([
        v & 0xff,
        (v >> 8) & 0xff,
        (v >> 16) & 0xff,
        (v >> 24) & 0xff,
      ]);

  for (final entry in files.entries) {
    final nameBytes = utf8.encode(entry.key);
    final rawBytes = utf8.encode(entry.value);
    final compBytes = deflate ? rawDeflate.convert(rawBytes) : rawBytes;
    final method = deflate ? 8 : 0;

    offsets.add(localParts.length);
    writeU32(localParts, 0x04034b50);
    writeU16(localParts, 20);
    writeU16(localParts, 0);
    writeU16(localParts, method);
    writeU16(localParts, 0);
    writeU16(localParts, 0);
    writeU32(localParts, 0);
    writeU32(localParts, compBytes.length);
    writeU32(localParts, declaredUncompressed ?? rawBytes.length);
    writeU16(localParts, nameBytes.length);
    writeU16(localParts, 0);
    localParts.addAll(nameBytes);
    localParts.addAll(compBytes);

    writeU32(cdParts, 0x02014b50);
    writeU16(cdParts, 20);
    writeU16(cdParts, 20);
    writeU16(cdParts, 0);
    writeU16(cdParts, method);
    writeU16(cdParts, 0);
    writeU16(cdParts, 0);
    writeU32(cdParts, 0);
    writeU32(cdParts, compBytes.length);
    writeU32(cdParts, declaredUncompressed ?? rawBytes.length);
    writeU16(cdParts, nameBytes.length);
    writeU16(cdParts, 0);
    writeU16(cdParts, 0);
    writeU16(cdParts, 0);
    writeU16(cdParts, 0);
    writeU32(cdParts, 0);
    writeU32(cdParts, offsets.last);
    cdParts.addAll(nameBytes);
  }

  final eocd = <int>[];
  writeU32(eocd, 0x06054b50);
  writeU16(eocd, 0);
  writeU16(eocd, 0);
  writeU16(eocd, files.length);
  writeU16(eocd, files.length);
  writeU32(eocd, cdParts.length);
  writeU32(eocd, localParts.length);
  writeU16(eocd, 0);

  return Uint8List.fromList([...localParts, ...cdParts, ...eocd]);
}

void main() {
  test('extractPlaylistFilesFromZip reads stored and deflated CSV/M3U entries', () {
    final map = {
      'Takeout/YouTube Music/Liked Songs.csv': 'Track Name,Artist Name(s)\nTime,Pink Floyd\n',
      'Takeout/YouTube Music/Roadtrip.m3u8': '#EXTM3U\n#EXTINF:200,Daft Punk - One More Time\n',
      '__MACOSX/._Liked Songs.csv': 'garbage',
      'Takeout/readme.txt': 'ignored',
    };

    for (final deflate in [false, true]) {
      final zipBytes = _buildMinimalZip(map, deflate: deflate);
      final extracted = extractPlaylistFilesFromZip(zipBytes);
      expect(extracted.map((e) => e.name).toList(), [
        'Liked Songs.csv',
        'Roadtrip.m3u8',
      ]);
      expect(extracted.first.content, contains('Pink Floyd'));
      expect(extracted.last.content, contains('Daft Punk'));
    }
  });

  test('path traversal entry names are reduced to a safe base name', () {
    final zipBytes = _buildMinimalZip({
      '../../evil.csv': 'Track Name\nx\n',
      'folder/..\\..\\nested.m3u': '#EXTM3U\n',
      'bad\u0000name.csv': 'a\n',
    });
    final extracted = extractPlaylistFilesFromZip(zipBytes);
    expect(extracted.map((e) => e.name).toList(), [
      'evil.csv',
      'nested.m3u',
      'badname.csv',
    ]);
  });

  test('a deflate bomb entry is skipped even with a lying size header', () {
    final big = 'A' * (16 * 1024 * 1024 + 1);
    final zipBytes = _buildMinimalZip(
      {'bomb.csv': big, 'ok.csv': 'Track Name\nx\n'},
      deflate: true,
      declaredUncompressed: 64,
    );
    final extracted = extractPlaylistFilesFromZip(zipBytes);
    expect(extracted.map((e) => e.name).toList(), ['ok.csv']);
  });

  test('total extracted playlist bytes are bounded', () {
    final chunk = 'B' * (12 * 1024 * 1024);
    final zipBytes = _buildMinimalZip(
      {'a.csv': chunk, 'b.csv': chunk, 'c.csv': chunk},
      deflate: true,
    );
    expect(
      () => extractPlaylistFilesFromZip(zipBytes),
      throwsA(isA<FormatException>()),
    );
  });

  test('rejects data that is not a ZIP archive', () {
    expect(
      () => extractPlaylistFilesFromZip(Uint8List.fromList([1, 2, 3])),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => extractPlaylistFilesFromZip(Uint8List(64)),
      throwsA(isA<FormatException>()),
    );
  });

  test('isFavoritesPlaylistName detects Liked Songs and Turkish Beğenilenler', () {
    expect(isFavoritesPlaylistName('Liked Songs.csv'), isTrue);
    expect(isFavoritesPlaylistName('Beğenilen Şarkılar.csv'), isTrue);
    expect(isFavoritesPlaylistName('Roadtrip.csv'), isFalse);
  });

  test('onlineTracksToExportifyCsv formats and escapes tracks cleanly', () {
    const tracks = [
      UiOnlineTrack(
        id: 'spotify:1',
        title: 'Hello, World',
        artist: 'Artist "A"',
        album: 'Album 1',
        albumArtist: 'Artist "A"',
        inLibrary: false,
      ),
    ];
    final csv = onlineTracksToExportifyCsv(tracks);
    expect(
      csv,
      'Track Name,Artist Name(s),Album Name\n"Hello, World","Artist ""A""",Album 1\n',
    );
  });
}
