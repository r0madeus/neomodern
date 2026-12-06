import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/ui/widgets/online_search_helpers.dart';

void main() {
  test('foldTurkishSearch folds Turkish and Latin diacritics', () {
    expect(foldTurkishSearch('Şebnem Ferah'), 'sebnem ferah');
    expect(foldTurkishSearch('İSTANBUL IŞIK'), 'istanbul isik');
    expect(foldTurkishSearch('Çığlık Ölümsüzlük'), 'ciglik olumsuzlu' 'k');
  });

  test('filterLocalPlaylists matches Turkish diacritics and ranks relevance', () {
    final playlists = <UiPlaylistInfo>[
      UiPlaylistInfo(
        id: PlatformInt64Util.from(1),
        name: 'Aaa Gece İstanbul',
        trackCount: 8,
        albumCovers: const [],
        coverMode: 'auto',
      ),
      UiPlaylistInfo(
        id: PlatformInt64Util.from(2),
        name: 'İstanbul',
        trackCount: 12,
        albumCovers: const [],
        coverMode: 'auto',
      ),
      UiPlaylistInfo(
        id: PlatformInt64Util.from(3),
        name: 'İstanbul Geceleri',
        trackCount: 5,
        albumCovers: const [],
        coverMode: 'auto',
      ),
      UiPlaylistInfo(
        id: PlatformInt64Util.from(4),
        name: 'Jazz Classics',
        trackCount: 20,
        albumCovers: const [],
        coverMode: 'auto',
      ),
    ];

    final res = filterLocalPlaylists(playlists, 'istanbul');
    expect(
      res.map((p) => p.name).toList(),
      ['İstanbul', 'İstanbul Geceleri', 'Aaa Gece İstanbul'],
    );
  });

  test('isOnlinePlaylist distinguishes playlists from studio albums', () {
    const dzPlaylist = UiOnlineAlbum(
      id: 'deezer-playlist:908622995',
      title: 'Turkish Rock',
      artist: 'Deezer',
      trackCount: 40,
    );
    const ytPlaylist = UiOnlineAlbum(
      id: 'ytpl:https://youtube.com/playlist?list=PL123',
      title: 'Mix',
      artist: 'YouTube',
      trackCount: 15,
    );
    const itunesAlbum = UiOnlineAlbum(
      id: 'itunes:12345',
      title: 'Discovery',
      artist: 'Daft Punk',
      trackCount: 14,
    );
    const dzAlbum = UiOnlineAlbum(
      id: 'deezer-album:302127',
      title: 'Discovery',
      artist: 'Daft Punk',
      trackCount: 14,
    );

    expect(isOnlinePlaylist(dzPlaylist), isTrue);
    expect(isOnlinePlaylist(ytPlaylist), isTrue);
    expect(isOnlinePlaylist(itunesAlbum), isFalse);
    expect(isOnlinePlaylist(dzAlbum), isFalse);
  });

  testWidgets('SearchFilterBar exposes Playlists chip and reports selection', (
    tester,
  ) async {
    SearchFilter selected = SearchFilter.all;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SearchFilterBar(
              selected: selected,
              onChanged: (f) => setState(() => selected = f),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Playlists'), findsOneWidget);
    await tester.tap(find.text('Playlists'));
    await tester.pump();
    expect(selected, SearchFilter.playlists);

    await tester.tap(find.text('Albums'));
    await tester.pump();
    expect(selected, SearchFilter.albums);
  });
}
