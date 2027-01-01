import 'dart:ui';

/// Supported UI language choices and Turkish/English translation lookup.
class AppStrings {
  AppStrings._();

  static const String system = 'system';
  static const String en = 'en';
  static const String tr = 'tr';

  static String _language = system;

  static String get currentLanguage => _language;

  static void setLanguage(String language) {
    final normalized = language.trim().toLowerCase();
    if (normalized == en || normalized == tr || normalized == system) {
      _language = normalized;
    } else {
      _language = system;
    }
  }

  static String resolveLanguage([Locale? locale]) {
    if (_language == en || _language == tr) {
      return _language;
    }
    final activeLocale = locale ?? PlatformDispatcher.instance.locale;
    return activeLocale.languageCode.toLowerCase() == tr ? tr : en;
  }

  static bool get isTurkish => resolveLanguage() == tr;

  static String translate(String key, [Map<String, Object?>? params]) {
    final text = isTurkish ? (_tr[key] ?? key) : key;
    if (params == null || params.isEmpty) return text;
    return text.replaceAllMapped(RegExp(r'\{(\w+)\}'), (match) {
      final name = match.group(1);
      if (name != null && params.containsKey(name)) {
        return '${params[name]}';
      }
      return match.group(0) ?? '';
    });
  }

  static const Map<String, String> _tr = {
    // App & initialization
    'Starting NeoModern...': 'NeoModern başlatılıyor...',
    'Failed to initialize NeoModern core': 'NeoModern çekirdeği başlatılamadı',

    // Navigation & sidebar
    'Home': 'Ana Menü',
    'Songs': 'Şarkılar',
    'Albums': 'Albümler',
    'Artists': 'Sanatçılar',
    'Sources': 'Kaynaklar',
    'Recap': 'Özet',
    'Settings': 'Ayarlar',
    'YOUR LIBRARY': 'KÜTÜPHANEN',
    'PINNED': 'SABİTLENENLER',
    'Favorites': 'Favoriler',
    'Create Playlist': 'Çalma Listesi Oluştur',
    'Import M3U Playlist': 'M3U Çalma Listesi İçe Aktar',
    'Scanning ({n})': 'Taranıyor ({n})',
    'Add folder in Settings': 'Ayarlar\'dan klasör ekle',
    '{songs} songs · {albums} albums': '{songs} şarkı · {albums} albüm',
    'Profile': 'Profil',
    'Resize sidebar': 'Kenar çubuğunu yeniden boyutlandır',
    'Resize right panel': 'Sağ paneli yeniden boyutlandır',

    // Common actions & labels
    'Play': 'Çal',
    'Play All': 'Tümünü Çal',
    'Shuffle': 'Karıştır',
    'Save': 'Kaydet',
    'Cancel': 'Vazgeç',
    'Close': 'Kapat',
    'Create': 'Oluştur',
    'Delete': 'Sil',
    'Rename': 'Yeniden Adlandır',
    'Edit': 'Düzenle',
    'Apply': 'Uygula',
    'Undo': 'Geri Al',
    'Retry': 'Tekrar Dene',
    'Refresh': 'Yenile',
    'Add': 'Ekle',
    'Remove': 'Kaldır',
    'Clear': 'Temizle',
    'Search': 'Ara',
    'Skip': 'Geç',
    'Reset': 'Sıfırla',
    'Unknown Artist': 'Bilinmeyen Sanatçı',
    'Unknown Album': 'Bilinmeyen Albüm',
    'Loading...': 'Yükleniyor...',
    'Title': 'Başlık',
    'Artist': 'Sanatçı',
    'Album': 'Albüm',
    'Time': 'Süre',
    'Off': 'Kapalı',
    'Active': 'Etkin',
    'Disabled': 'Devre dışı',

    // Player bar
    'Nothing playing': 'Çalan bir şey yok',
    'Pick a track to play': 'Çalmak için bir parça seç',
    'Shuffle on': 'Karıştırma açık',
    'Shuffle off': 'Karıştırma kapalı',
    'Previous': 'Önceki',
    'Next': 'Sonraki',
    'Repeat: off': 'Tekrar: Kapalı',
    'Repeat: all': 'Tekrar: Tümü',
    'Repeat: one': 'Tekrar: Tek parça',
    'Sleep Timer active': 'Uyku Zamanlayıcısı etkin',
    'Lyrics': 'Şarkı Sözleri',
    'Queue': 'Sıra',
    'Mute': 'Sesi kapat',
    'Unmute': 'Sesi aç',

    // Right panel (Lyrics & Queue)
    'Close panel': 'Paneli kapat',
    'Now Playing': 'Şimdi Çalıyor',
    'Recently played': 'Son çalınanlar',
    'Play a track to view lyrics.': 'Şarkı sözlerini görmek için bir parça çal.',
    'Reload lyrics': 'Sözleri yenile',
    'Save .lrc': '.lrc kaydet',
    'Saved .lrc to {path}': '.lrc kaydedildi: {path}',
    'No local lyrics found (Offline Mode is on).':
        'Yerel şarkı sözü bulunamadı (Çevrimdışı Mod açık).',
    'No lyrics found for this track.': 'Bu parça için şarkı sözü bulunamadı.',
    'Instrumental': 'Enstrümantal',
    'NOW PLAYING': 'ŞİMDİ ÇALIYOR',
    'Queue ({n})': 'Sıra ({n})',
    'Clear Added': 'Eklenenleri Temizle',
    'Queue is empty.': 'Sıra boş.',
    'Remove from queue': 'Sıradan kaldır',

    // Home view
    'Welcome to NeoModern': 'NeoModern\'e Hoş Geldin',
    'Add a music folder in Settings to scan your local collection.':
        'Yerel arşivini taramak için Ayarlar\'dan bir müzik klasörü ekle.',
    'Open Folder Settings': 'Klasör Ayarlarını Aç',
    'Refresh Home': 'Ana Menüyü Yenile',
    '{n} starred tracks': '{n} favori parça',
    'Dynamic Mixes': 'Dinamik Karışımlar',
    'Recently Added': 'Son Eklenenler',
    'Recently Played': 'Son Çalınanlar',
    'Save as Playlist': 'Çalma Listesi Olarak Kaydet',
    'Save Mix as Playlist': 'Karışımı Çalma Listesi Olarak Kaydet',
    'Saved "{name}"': '"{name}" kaydedildi',
    'Back to Home': 'Ana Menüye Dön',
    'Play Mix': 'Karışımı Çal',
    '{n} tracks': '{n} parça',
    '{n} track': '{n} parça',
    '{subtitle} · {n} tracks': '{subtitle} · {n} parça',
    '{n} tracks · {subtitle}': '{n} parça · {subtitle}',
    'Scan QR': 'QR Tara',
    'See all': 'Tümünü gör',
    'App Icon': 'Uygulama Simgesi',
    'Choose the launcher icon style': 'Başlatıcı simge stilini seç',
    'Your launcher may take a moment to refresh the icon.':
        'Başlatıcının simgeyi güncellemesi birkaç saniye sürebilir.',
    'Ink': 'Mürekkep',
    'Paper': 'Kağıt',
    'Sage': 'Adaçayı',
    'Terracotta': 'Toprak',
    'Mono': 'Monokrom',
    'Something went wrong. Please try again.':
        'Bir sorun oluştu. Lütfen tekrar dene.',
    'Offline mode is enabled. Turn it off in Settings to use online features.':
        'Çevrimdışı mod açık. Çevrimiçi özellikler için Ayarlar\'dan kapat.',
    'Could not reach the server. Check your connection or address and try again.':
        'Sunucuya ulaşılamadı. Bağlantını veya adresi kontrol edip tekrar dene.',
    'Access denied by the remote source (401/403). Check credentials or try again later.':
        'Uzak kaynak erişimi reddetti (401/403). Bilgileri kontrol et veya sonra tekrar dene.',
    'The requested track or resource could not be found.':
        'İstenen parça veya kaynak bulunamadı.',
    'Permission denied while accessing the file or folder.':
        'Dosya veya klasöre erişim izni reddedildi.',
    'Audio file could not be found on disk. Try rescanning your library.':
        'Ses dosyası diskte bulunamadı. Kütüphaneyi yeniden taramayı dene.',
    'The selected file is not a valid NeoModern backup archive.':
        'Seçilen dosya geçerli bir NeoModern yedek arşivi değil.',
    'Pairing code is invalid or expired. Generate a new code on your computer.':
        'Eşleştirme kodu geçersiz veya süresi dolmuş. Bilgisayardan yeni kod üret.',
    'This track could not be played. The file or stream may be unavailable.':
        'Bu parça çalınamadı. Dosya veya akış erişilemiyor olabilir.',
    'Connect to a Computer': 'Bilgisayara Bağlan',
    'Enter your computer\'s IP:port and 6-digit pairing code, or scan its QR code.':
        'Bilgisayarının IP:port adresini ve 6 haneli eşleştirme kodunu gir ya da QR kodunu tara.',
    'Address (e.g. 192.168.1.20:47321)': 'Adres (örn. 192.168.1.20:47321)',
    '6-digit code': '6 haneli kod',
    'Connect': 'Bağlan',
    'Paired successfully!': 'Eşleştirme başarılı!',
    'Show audio format badges': 'Ses formatı etiketlerini göster',
    'Display small FLAC, OPUS, MP3 tags next to tracks':
        'Parçaların yanında küçük FLAC, OPUS, MP3 etiketleri göster',
    'Scan library on startup': 'Açılışta kütüphaneyi tara',
    'Automatically check watched folders for new tracks when opening NeoModern':
        'NeoModern açıldığında izlenen klasörlerdeki yeni parçaları otomatik tara',
    'Choose cover image': 'Kapak görseli seç',
    'Set custom cover': 'Özel kapak seç',
    'Reset cover': 'Kapağı sıfırla',
    'Replace custom cover?': 'Özel kapak değiştirilsin mi?',
    'You manually set a custom cover for this item. Fetching automatically from the internet will replace your custom cover. Continue?':
        'Bu öğe için elle özel bir kapak seçtiniz. İnternetten otomatik çekmek özel kapağınızın yerini alacak. Devam edilsin mi?',
    'Replace': 'Değiştir',
    'Edit cover': 'Kapağı düzenle',
    'Done': 'Bitti',
    'Review tags': 'Etiketleri İncele',
    'Review': 'İncele',

    // Songs view
    'Search songs, artists, albums...': 'Şarkı, sanatçı, albüm ara...',
    'Search songs, artists, albums, podcasts...': 'Şarkı, sanatçı, albüm, podcast ara...',
    'No matching songs found.': 'Eşleşen şarkı bulunamadı.',
    'No songs in library yet.': 'Kütüphanede henüz şarkı yok.',
    'Add Music Folder in Settings': 'Ayarlar\'dan Müzik Klasörü Ekle',

    // Albums view
    '{n} albums': '{n} albüm',
    'Search albums or artists...': 'Albüm veya sanatçı ara...',
    'No matching albums found.': 'Eşleşen albüm bulunamadı.',
    'No albums yet.': 'Henüz albüm yok.',
    'Back to Albums': 'Albümlere Dön',
    'Pin': 'Sabitle',
    'Unpin': 'Sabitlemeyi Kaldır',
    'Match Metadata': 'Meta Veri Eşleştir',

    // Artists view
    '{n} artists': '{n} sanatçı',
    'Search artists...': 'Sanatçı ara...',
    'No matching artists found.': 'Eşleşen sanatçı bulunamadı.',
    'No artists yet. Add a music folder in Settings.':
        'Henüz sanatçı yok. Ayarlar\'dan bir müzik klasörü ekle.',
    'Back to Artists': 'Sanatçılara Dön',
    '{albums} albums · {tracks} tracks': '{albums} albüm · {tracks} parça',
    '{n} plays': '{n} dinlenme',
    'Popular Tracks': 'Popüler Parçalar',
    'All Tracks': 'Tüm Parçalar',

    // Favorites view
    '{n} starred track': '{n} favori parça',
    'No favorite songs yet.': 'Henüz favori şarkı yok.',
    'Click the star icon on any track to add it here.':
        'Buraya eklemek için herhangi bir parçanın yıldız simgesine tıkla.',

    // Playlists view
    'PLAYLIST': 'ÇALMA LİSTESİ',
    'Playlist not found.': 'Çalma listesi bulunamadı.',
    'Rename Playlist': 'Çalma Listesini Yeniden Adlandır',
    'Playlist name': 'Çalma listesi adı',
    'Delete Playlist': 'Çalma Listesini Sil',
    'Delete "{name}"? Your audio files will not be touched.':
        '"{name}" silinsin mi? Ses dosyalarına dokunulmayacak.',
    'This playlist is empty. Right-click any song or use ... to add tracks.':
        'Bu çalma listesi boş. Parça eklemek için herhangi bir şarkıya sağ tıkla veya ... menüsünü kullan.',
    'Remove from Playlist': 'Çalma Listesinden Çıkar',
    'Change Cover': 'Kapağı Değiştir',
    'Export M3U': 'M3U Dışa Aktar',
    'Exported {n} tracks to M3U': '{n} parça M3U olarak dışa aktarıldı',
    'Import M3U': 'M3U İçe Aktar',
    'Imported playlist "{name}"': '"{name}" çalma listesi içe aktarıldı',

    // Track menu & multi-select
    'Play Next': 'Sıradaki Olarak Çal',
    'Add to Queue': 'Sıraya Ekle',
    'Add to Favorites': 'Favorilere Ekle',
    'Remove from Favorites': 'Favorilerden Kaldır',
    'Add to Playlist...': 'Çalma Listesine Ekle...',
    'Edit Tags...': 'Etiketleri Düzenle...',
    'Go to Artist': 'Sanatçıya Git',
    'Go to Album': 'Albüme Git',
    'More options': 'Diğer seçenekler',
    'Add to Playlist': 'Çalma Listesine Ekle',
    'New Playlist': 'Yeni Çalma Listesi',
    'Create New Playlist': 'Yeni Çalma Listesi Oluştur',
    'No playlists yet.': 'Henüz çalma listesi yok.',
    '{n} selected': '{n} seçili',
    'Star': 'Yıldızla',
    'Unstar': 'Yıldızı Kaldır',
    'Add to Playlist ': 'Listeye Ekle',

    // Settings view
    'Audio playback, watched folders, and offline privacy':
        'Ses çalma, izlenen klasörler, dil ve çevrimdışı gizlilik',
    'Language': 'Dil',
    'Choose the interface language': 'Arayüz dilini seç',
    'System': 'Sistem',
    'English': 'English',
    'Türkçe': 'Türkçe',
    'Library Folders': 'Kütüphane Klasörleri',
    '{n} watched folder': '{n} izlenen klasör',
    '{n} watched folders': '{n} izlenen klasör',
    'Rescan': 'Yeniden Tara',
    'Scanning...': 'Taranıyor...',
    'Add Folder': 'Klasör Ekle',
    'Scanning library... {n} files processed':
        'Kütüphane taranıyor... {n} dosya işlendi',
    'No music folders added yet. Click "Add Folder" to scan local audio files.':
        'Henüz müzik klasörü eklenmedi. Yerel ses dosyalarını taramak için "Klasör Ekle"ye tıkla.',
    'Remove folder': 'Klasörü kaldır',
    'Select music folder': 'Müzik klasörü seç',
    'Playlists & M3U': 'Çalma Listeleri ve M3U',
    'Import an .m3u or .m3u8 playlist file into your library':
        'Bir .m3u veya .m3u8 çalma listesi dosyasını kütüphanene aktar',
    'Playback': 'Çalma',
    'ReplayGain': 'ReplayGain',
    'Normalize loudness using embedded ReplayGain tags':
        'Gömülü ReplayGain etiketleriyle ses yüksekliğini dengele',
    'Track': 'Parça',
    'Gapless Playback': 'Kesintisiz Çalma',
    'Seamless transitions between consecutive tracks':
        'Ardışık parçalar arasında boşluksuz geçişler',
    'WASAPI Exclusive Mode': 'WASAPI Özel Modu',
    'Bypass Windows audio mixer for bit-perfect output (takes effect on next track)':
        'Bit-mükemmel çıkış için Windows ses karıştırıcısını atla (sonraki parçada geçerli olur)',
    'Crossfade': 'Geçiş (Crossfade)',
    'Smoothly blend into the next local track':
        'Sonraki yerel parçaya yumuşak geçiş yap',
    'Sleep Timer': 'Uyku Zamanlayıcısı',
    'Automatically fade out and pause playback':
        'Sesi yavaşça kısıp çalmayı otomatik duraklat',
    'Active: End of track': 'Etkin: Parça sonu',
    '{n} min': '{n} dk',
    'End of Track': 'Parça Sonu',
    '10-Band Equalizer': '10 Bantlı Ekolayzer',
    'Reset Flat': 'Düzleştir',
    'Preamp': 'Ön Kazanç',
    'Network': 'Ağ',
    'Offline Mode': 'Çevrimdışı Mod',
    'Block all network requests (online lyrics lookups remain disabled)':
        'Tüm ağ isteklerini engelle (çevrimiçi söz aramaları kapalı kalır)',

    // Recap view
    'Your Wrapped': 'Özetin',
    'Listening Stats': 'Dinleme İstatistikleri',
    'Recap of your local listening activity':
        'Yerel dinleme etkinliğinin özeti',
    '7 Days': '7 Gün',
    '30 Days': '30 Gün',
    'This Year': 'Bu Yıl',
    'All Time': 'Tüm Zamanlar',
    'Custom': 'Özel',
    'From': 'Başlangıç',
    'To': 'Bitiş',
    'Select start date': 'Başlangıç tarihi seç',
    'Select end date': 'Bitiş tarihi seç',
    'Refresh Stats': 'İstatistikleri Yenile',
    'No listening history for this period yet.':
        'Bu dönem için henüz dinleme geçmişi yok.',
    'Play tracks to build up your local listening recap.':
        'Yerel dinleme özetini oluşturmak için parça çal.',
    'Listening time': 'Dinleme süresi',
    'Listening Time': 'Dinleme Süresi',
    'Plays': 'Dinlenme',
    'Total Plays': 'Toplam Dinlenme',
    'Unique tracks': 'Farklı parça',
    'Unique Tracks': 'Farklı Parça',
    'Unique artists': 'Farklı sanatçı',
    'Unique Artists': 'Farklı Sanatçı',
    'Active Days': 'Etkin Gün',
    'Longest streak': 'En uzun seri',
    'Longest Streak': 'En Uzun Seri',
    'Completion rate': 'Tamamlama oranı',
    'Current streak': 'Güncel seri',
    '{n} day': '{n} gün',
    '{n} days': '{n} gün',
    '{n}d streak': '{n}g seri',
    'Peak hour': 'En yoğun saat',
    'Favorite day': 'Favori gün',
    'Completed / Skipped': 'Tamamlanan / Atlanan',
    '{done} finished · {skipped} skipped':
        '{done} tamamlandı · {skipped} atlandı',
    'Morning listener': 'Sabah dinleyicisi',
    'Afternoon listener': 'Öğleden sonra dinleyicisi',
    'Evening listener': 'Akşam dinleyicisi',
    'Night owl': 'Gece kuşu',
    'Monday': 'Pazartesi',
    'Tuesday': 'Salı',
    'Wednesday': 'Çarşamba',
    'Thursday': 'Perşembe',
    'Friday': 'Cuma',
    'Saturday': 'Cumartesi',
    'Sunday': 'Pazar',
    'Mon': 'Pzt',
    'Tue': 'Sal',
    'Wed': 'Çar',
    'Thu': 'Per',
    'Fri': 'Cum',
    'Sat': 'Cmt',
    'Sun': 'Paz',
    'By time': 'Süreye göre',
    'By plays': 'Dinlenmeye göre',
    'Save as playlist': 'Çalma listesi olarak kaydet',
    'Top tracks': 'En çok dinlenen parçalar',
    'Top Tracks': 'En Çok Dinlenen Parçalar',
    'No track plays recorded.': 'Kayıtlı parça dinlenmesi yok.',
    'Top artists': 'En çok dinlenen sanatçılar',
    'Top Artists': 'En Çok Dinlenen Sanatçılar',
    'No artist plays recorded.': 'Kayıtlı sanatçı dinlenmesi yok.',
    'Top albums': 'En çok dinlenen albümler',
    'Top Albums': 'En Çok Dinlenen Albümler',
    'No album plays recorded.': 'Kayıtlı albüm dinlenmesi yok.',
    'Top genres': 'En çok dinlenen türler',
    'No genres recorded.': 'Kayıtlı tür yok.',
    'Listening rhythm': 'Dinleme ritmi',
    'Hours of the day': 'Günün saatleri',
    'Weekdays': 'Haftanın günleri',
    'Monthly trend': 'Aylık eğilim',
    'Recent activity': 'Son etkinlikler',
    'Clear history': 'Geçmişi temizle',
    'Clear all listening history?': 'Tüm dinleme geçmişi temizlensin mi?',
    'Completed': 'Tamamlandı',
    'Skipped': 'Atlandı',
    'Partial': 'Kısmi',
    'Online': 'Çevrimiçi',

    // Search & Genre views
    'Browse all': 'Tümüne göz at',
    'In your library': 'Kütüphanende',
    'No matches in your library.': 'Kütüphanende eşleşme yok.',
    'External Sources': 'Harici Kaynaklar',
    'Search your library': 'Kütüphanende ara',
    'Type to search your local library.':
        'Yerel kütüphanende aramak için yaz.',
    'Clear search': 'Aramayı temizle',
    'No tracks found for this genre.': 'Bu tür için parça bulunamadı.',
    '< 1 min': '< 1 dk',
    '{m} min': '{m} dk',
    '{h} hr {m} min': '{h} sa {m} dk',
    '{n} album': '{n} albüm',
    'Load more': 'Daha fazla yükle',

    // External sources & Sync
    'External Sources (HTTP/JSON)': 'Harici Kaynaklar (HTTP/JSON)',
    'Optional external catalog and stream providers':
        'İsteğe bağlı harici katalog ve yayın sağlayıcıları',
    'Add Source': 'Kaynak Ekle',
    'Add External Source': 'Harici Kaynak Ekle',
    'No external sources configured. Add a neutral HTTP/JSON provider (e.g. self-hosted bridge) to search and stream external catalogs.':
        'Yapılandırılmış harici kaynak yok. Harici katalogları aramak ve dinlemek için tarafsız bir HTTP/JSON sağlayıcı (ör. kendi barındırdığın köprü) ekle.',
    'Search and stream from configured HTTP/JSON providers':
        'Yapılandırılmış HTTP/JSON sağlayıcılarından ara ve dinle',
    'Search external catalog...': 'Harici katalogda ara...',
    'Enable an external source in Settings to search and stream.':
        'Aramak ve dinlemek için Ayarlar\'dan bir harici kaynağı etkinleştir.',
    'Enter a query above to search this provider.':
        'Bu sağlayıcıda arama yapmak için yukarıya bir sorgu gir.',
    'No matching tracks found.': 'Eşleşen parça bulunamadı.',
    'Phone Sync & Remote Control': 'Telefon Eşitleme ve Uzaktan Kontrol',
    'Experimental — Party Queue': 'Deneysel — Parti Sırası',
    'Disabled by default. Turn on to host a local Party Queue session.':
        'Varsayılan olarak kapalıdır. Yerel bir Parti Sırası oturumu başlatmak için aç.',
    'Start Session': 'Oturumu Başlat',

    // Tag Editor Dialog
    'Edit Tags': 'Etiketleri Düzenle',
    'Track Title': 'Parça Başlığı',
    'Album Artist': 'Albüm Sanatçısı',
    'Track #': 'Parça No',
    'Disc #': 'Disk No',
    'Year': 'Yıl',
    'Genre': 'Tür',
    'Tags saved': 'Etiketler kaydedildi',
    'Track # must be a whole number': 'Parça No tam sayı olmalı',
    'Disc # must be a whole number': 'Disk No tam sayı olmalı',
    'Year must be a whole number': 'Yıl tam sayı olmalı',

    // MusicBrainz Metadata Match Dialog
    'Match Album Metadata': 'Albüm Meta Verilerini Eşleştir',
    'Searching MusicBrainz...': 'MusicBrainz aranıyor...',
    'No matching releases found on MusicBrainz.':
        'MusicBrainz\'te eşleşen sürüm bulunamadı.',
    'Release Candidates': 'Sürüm Adayları',
    'Score: {score}': 'Puan: {score}',
    'Album Field Changes': 'Albüm Alan Değişiklikleri',
    'Track Changes': 'Parça Değişiklikleri',
    'No field changes': 'Alan değişikliği yok',
    'Unmatched': 'Eşleşmedi',
    'Download cover art': 'Kapak görselini indir',
    'Undo Last Batch': 'Son Toplu İşlemi Geri Al',
    'Undid {n} tracks': '{n} parça geri alındı',
    'Applied metadata to {n} tracks': '{n} parçaya meta veri uygulandı',
    'Confirm & Apply': 'Onayla ve Uygula',

    // Playlist Cover Picker Dialog
    'Playlist Cover': 'Çalma Listesi Kapağı',
    'Auto 4-cover collage': 'Otomatik 4 kapak kolajı',
    'Gradient + Icon': 'Gradyan + Simge',
    'Custom Image': 'Özel Görsel',
    'Choose Image...': 'Görsel Seç...',
    'Select cover image': 'Kapak görseli seç',
    'Color Palette': 'Renk Paleti',
    'Music Icon': 'Müzik Simgesi',
    'Selected: {path}': 'Seçilen: {path}',
    'No image selected yet.': 'Henüz görsel seçilmedi.',

    // Welcome Dialog
    'Set up your music library': 'Müzik kütüphaneni kur',
    'Choose where NeoModern should scan your local music files. Your files stay in place.':
        'NeoModern\'in yerel müzik dosyalarını nereden tarayacağını seç. Dosyaların yerinde kalır.',
    'Detected Music Folder': 'Algılanan Müzik Klasörü',
    'Add & Scan': 'Ekle ve Tara',
    'Choose Folder': 'Klasör Seç',
    'No default Music folder was detected automatically.':
        'Varsayılan Müzik klasörü otomatik olarak algılanamadı.',

    // Online search, tools & downloads
    'Online Search': 'Çevrimiçi Ara',
    'Online Albums': 'Çevrimiçi Albümler',
    'Online Playlists': 'Çevrimiçi Çalma Listeleri',
    'Online Songs': 'Çevrimiçi Şarkılar',
    'Online Search & Downloads': 'Çevrimiçi Arama ve İndirmeler',
    'Manage yt-dlp, ffmpeg, download folder, and active transfers':
        'yt-dlp, ffmpeg, indirme klasörü ve etkin aktarımları yönet',
    'Search online music...': 'Çevrimiçi müzik ara...',
    'Search online albums and songs...': 'Çevrimiçi albüm ve şarkı ara...',
    'Detected on this system: {tools}': 'Sistemde algılandı: {tools}',
    'Add as external tool? NeoModern never downloads these tools automatically.':
        'Harici araç olarak eklensin mi? NeoModern bu araçları hiçbir zaman otomatik olarak indirmez.',
    'Add detected tools': 'Algılanan araçları ekle',
    'Dismiss': 'Yoksay',
    'Complete missing metadata': 'Eksik bilgileri tamamla',
    'Fills missing genre, year, track number and album artwork from the iTunes/Deezer catalogs with high-confidence (85%+) matches':
        'Eksik tür, yıl, parça numarası ve albüm kapağını iTunes/Deezer kataloglarından yüksek güvenli (≥%85) eşleşmelerle doldurur',
    'Completing metadata...': 'Bilgiler tamamlanıyor...',
    'Updated {n} tracks.': 'Güncellenen parça: {n}.',
    'Matches only high-confidence (85%+) catalog results; applied changes are kept in tag history.':
        'Yalnız yüksek güvenli (≥%85) katalog sonuçlarını uygular; yapılan değişiklikler etiket geçmişinde saklanır.',
    'Organize downloads into Artist/Album folders':
        'İndirilenleri Sanatçı/Albüm klasörlerine yerleştir',
    'Moves newly downloaded tracks that matched with high confidence into Artist/Album (Year) folders inside the library. Existing files are never overwritten.':
        'Yüksek güvenle eşleşen yeni indirmeleri kütüphane içindeki Sanatçı/Albüm (Yıl) klasörlerine taşır. Mevcut dosyaların üzerine asla yazılmaz.',
    'Downloads': 'İndirilenler',
    'Download': 'İndir',
    'Download Track': 'Parçayı İndir',
    'Download Album': 'Albümü İndir',
    'Download Folder': 'İndirme Klasörü',
    'Select download folder': 'İndirme klasörü seç',
    'No active downloads.': 'Etkin indirme yok.',
    'Clear Finished': 'Tamamlananları Temizle',
    'Queued': 'Sırada',
    'Downloading': 'İndiriliyor',
    'Failed': 'Başarısız',
    'Cancelled': 'İptal edildi',
    'yt-dlp path': 'yt-dlp yolu',
    'Custom yt-dlp Path': 'Özel yt-dlp Yolu',
    'Manual executable path (optional)':
        'Elle çalıştırılabilir dosya yolu (isteğe bağlı)',
    'Select yt-dlp executable': 'yt-dlp çalıştırılabilir dosyasını seç',
    'Browse...': 'Gözat...',
    'Choose...': 'Seç...',
    'yt-dlp & FFmpeg': 'yt-dlp ve FFmpeg',
    'Available': 'Kullanılabilir',
    'Not installed': 'Kurulu değil',

    // Artist enrichment
    'Fetch artist info': 'Sanatçı bilgisini getir',
    'Fetch Artist Info': 'Sanatçı Bilgisini Getir',
    'Enrich all artists': 'Tüm sanatçıları zenginleştir',
    'Enrich All Artists': 'Tüm Sanatçıları Zenginleştir',
    'Enriching artists...': 'Sanatçılar zenginleştiriliyor...',
    'Enriching artists ({done}/{total})':
        'Sanatçılar zenginleştiriliyor ({done}/{total})',
    'Artist Enrichment': 'Sanatçı Zenginleştirme',
    'About Artist': 'Sanatçı Hakkında',
    'Biography': 'Biyografi',
    'Discography': 'Diskografi',

    // Network & Privacy
    'Network & Privacy': 'Ağ ve Gizlilik',
    'Offline mode': 'Çevrimdışı mod',
    'Online search & streaming': 'Çevrimiçi arama ve dinleme',
    'Lyrics lookup': 'Şarkı sözü arama',
    'Artist info & bio': 'Sanatçı bilgisi ve biyografi',
    'Metadata matching': 'Meta veri eşleştirme',
    'Update checks': 'Güncelleme denetimleri',
    'Save fetched lyrics': 'Bulunan sözleri kaydet',
    'Sidecar (.lrc)': 'Yan dosya (.lrc)',
    'Embed in audio file': 'Ses dosyasına göm',
    'Do not save': 'Kaydetme',

    // Lyrics coverage & sharing
    'Lyrics Coverage': 'Şarkı Sözü Kapsamı',
    'With lyrics': 'Sözlü',
    'Without lyrics': 'Sözsüz',
    'Unchecked': 'Denetlenmemiş',
    'Save Cached Lyrics': 'Önbellekteki Sözleri Kaydet',
    'Saved {saved} · Skipped {skipped}': '{saved} kaydedildi · {skipped} atlandı',
    'Attach .lrc File...': '.lrc Dosyası Ekle...',
    'Select .lrc file': '.lrc dosyası seç',
    'Share lyrics to LRCLIB': 'Sözleri LRCLIB ile paylaş',
    'Share Lyrics to LRCLIB': 'Sözleri LRCLIB ile Paylaş',
    'Cancel Sharing': 'Paylaşımı İptal Et',
    'Published to LRCLIB': 'LRCLIB\'de yayınlandı',
    'Already on LRCLIB': 'Zaten LRCLIB\'de mevcut',

    // Single-track metadata match
    'Match track metadata': 'Parça meta verisini eşleştir',
    'Match Track Metadata': 'Parça Meta Verisini Eşleştir',
    'No matching tracks found on MusicBrainz.':
        'MusicBrainz\'te eşleşen parça bulunamadı.',
    'Track Candidates': 'Parça Adayları',

    // About & Updates
    'About': 'Hakkında',
    'Version': 'Sürüm',
    'Updates': 'Güncellemeler',
    'Check for updates': 'Güncellemeleri denetle',
    'Check for Updates': 'Güncellemeleri Denetle',
    'Checking...': 'Denetleniyor...',
    'Checking for updates...': 'Güncellemeler denetleniyor...',
    'You are up to date': 'Uygulama güncel',
    'You are up to date ({v}).': 'Uygulama güncel ({v}).',
    'Current version: {v}': 'Mevcut sürüm: {v}',
    'Check GitHub releases for a newer version of NeoModern':
        'NeoModern\'in yeni sürümü için GitHub sürümlerini denetle',
    'Updates are delivered through Flathub.':
        'Güncellemeler Flathub üzerinden gelir.',
    'Open Flathub': 'Flathub\'u Aç',
    'Click "Check for updates" to verify whether a new version is available.':
        'Yeni bir sürüm olup olmadığını kontrol etmek için "Güncellemeleri denetle"ye tıkla.',
    'Update available: {version}': 'Güncelleme mevcut: {version}',
    'Update available: {latest} (current {current})':
        'Güncelleme mevcut: {latest} (mevcut {current})',
    'NeoModern {version} is available': 'NeoModern {version} hazır',
    'Download & Install': 'İndir ve Kur',
    'Update': 'Güncelle',
    'Install': 'Kur',
    'Downloading update...': 'Güncelleme indiriliyor...',
    'Downloading {progress}': 'İndiriliyor {progress}',
    'Installing update and restarting...':
        'Güncelleme kuruluyor ve yeniden başlatılıyor...',
    'Installer opened. Follow the prompt to finish updating.':
        'Kurulum açıldı. Güncellemeyi tamamlamak için adımları izle.',
    'Allow "Install unknown apps" for NeoModern, then tap Install again.':
        'Ayarlar\'da NeoModern için "Bilinmeyen uygulamaları yükle" iznini verip tekrar Kur\'a dokun.',
    'View Release': 'Sürümü Görüntüle',

    // Backup, Restore & Move Folder
    'Backup & Restore': 'Yedekleme ve Geri Yükleme',
    'Export or restore your profiles, favorites, playlists, history, settings, and artwork. Music files are not included.':
        'Profillerini, favorilerini, çalma listelerini, geçmişini, ayarlarını ve kapak görsellerini dışa aktar veya geri yükle. Müzik dosyaları dahil edilmez.',
    'Export backup': 'Yedeği dışa aktar',
    'Exporting...': 'Dışa aktarılıyor...',
    'Import backup…': 'Yedeği içe aktar…',
    'Inspecting...': 'İnceleniyor...',
    'Select backup file': 'Yedek dosyası seç',
    'Backup exported ({size}, {n} items)':
        'Yedek dışa aktarıldı ({size}, {n} öğe)',
    'Restore Backup': 'Yedeği Geri Yükle',
    'Created at': 'Oluşturulma tarihi',
    'App version': 'Uygulama sürümü',
    'Source platform': 'Kaynak platform',
    'File size': 'Dosya boyutu',
    'Profiles': 'Profiller',
    'Tracks': 'Parçalar',
    'Playlists': 'Çalma listeleri',
    'Listening events': 'Dinleme etkinlikleri',
    'Replace all data on this device? Your current data will be copied to a safety backup first.':
        'Bu cihazdaki tüm veriler değiştirilsin mi? Mevcut verilerin önce bir güvenlik yedeğine kopyalanacaktır.',
    'Replace & Import': 'Değiştir ve İçe Aktar',
    'Importing...': 'İçe aktarılıyor...',
    'Import staged': 'İçe aktarma hazırlandı',
    'Import staged. Restart NeoModern to apply.':
        'İçe aktarma hazırlandı. Uygulamak için NeoModern\'i yeniden başlatın.',
    'Safety backup saved to: {path}': 'Güvenlik yedeği şuraya kaydedildi: {path}',
    'Later': 'Daha sonra',
    'Close app': 'Uygulamayı kapat',
    'Automatic backup': 'Otomatik yedekleme',
    'Periodically save a backup to a local or cloud-synced folder':
        'Yerel veya bulutla eşitlenen bir klasöre düzenli olarak yedek kaydet',
    'Target folder': 'Hedef klasör',
    'No folder selected': 'Klasör seçilmedi',
    'Select backup folder': 'Yedekleme klasörü seç',
    'Choose…': 'Seç…',
    'Cadence': 'Sıklık',
    'How often automatic backups run when due':
        'Süresi geldiğinde otomatik yedeklemelerin ne sıklıkla çalışacağı',
    'Daily': 'Günlük',
    'Weekly': 'Haftalık',
    'Keep backups': 'Saklanacak yedek sayısı',
    'Oldest automatic backups beyond this count are removed':
        'Bu sayıyı aşan en eski otomatik yedekler silinir',
    'Back up now': 'Şimdi yedekle',
    'Backing up...': 'Yedekleniyor...',
    'Last backup: {time} ({size})': 'Son yedekleme: {time} ({size})',
    'No automatic backup run yet.': 'Henüz otomatik yedekleme yapılmadı.',
    'Choose a target folder first to enable automatic backups.':
        'Otomatik yedeklemeyi etkinleştirmek için önce bir hedef klasör seçin.',
    'Music folders not found': 'Müzik klasörleri bulunamadı',
    'One or more watched folders could not be found on disk. Move a folder to update its path without losing your stats or playlists.':
        'İzlenen klasörlerden biri veya birkaçı diskte bulunamadı. İstatistiklerini ve çalma listelerini kaybetmeden yolunu güncellemek için klasörü taşı.',
    'Move folder': 'Klasörü taşı',
    'Move folder…': 'Klasörü taşı…',
    'Move music folder': 'Müzik klasörünü taşı',
    'Update the folder path in your library without losing favorites, playlists, or listening history. Audio files on disk are not moved.':
        'Favorileri, çalma listelerini veya dinleme geçmişini kaybetmeden kütüphanedeki klasör yolunu güncelle. Diskteki ses dosyaları taşınmaz.',
    'Current location': 'Mevcut konum',
    'New location': 'Yeni konum',
    'No new folder selected': 'Yeni klasör seçilmedi',
    'Choose new folder…': 'Yeni klasör seç…',
    'Select new music folder': 'Yeni müzik klasörü seç',
    'Checking folder...': 'Klasör denetleniyor...',
    'Found {found} of {total} songs': '{total} şarkıdan {found} tanesi bulundu',
    'No known songs were found in this folder. Make sure you selected the right location before applying.':
        'Bu klasörde bilinen hiçbir şarkı bulunamadı. Uygulamadan önce doğru konumu seçtiğinden emin ol.',
    '{n} songs were not found in the new location.':
        'Yeni konumda {n} şarkı bulunamadı.',
    'Moved folder ({n} tracks updated)': 'Klasör taşındı ({n} parça güncellendi)',
    'Morning Daylist': 'Sabah Daylist\'i',
    'Afternoon Daylist': 'Öğleden Sonra Daylist\'i',
    'Evening Daylist': 'Akşam Daylist\'i',
    'Late Night Daylist': 'Gece Daylist\'i',
    'Based on what you usually play at this time':
        'Bu saatlerde genelde dinlediklerinden',
    'Library tools': 'Kütüphane araçları',
    'Audio quality & duplicates': 'Ses kalitesi ve kopyalar',
    'Inspect audio quality scores and review or hide lower-quality duplicate tracks':
        'Ses kalitesi puanlarını incele, düşük kaliteli kopya şarkıları gizle veya yönet',
    'Inspect': 'İncele',
    'Import playlist (M3U / CSV)': 'Çalma listesi içe aktar (M3U / CSV)',
    'Import .m3u, .m3u8, Spotify/Exportify or YouTube Music CSV playlists matched to your local library':
        '.m3u, .m3u8, Spotify/Exportify veya YouTube Music CSV listelerini yerel kütüphanenle eşleştirerek içe aktar',
    'Import playlist': 'Çalma listesi içe aktar',
    '{matched} of {total} tracks matched in your library':
        'Kütüphanende {total} şarkıdan {matched} tanesi eşleşti',
    '{n} missing': '{n} eksik',
    'Matched': 'Eşleşen',
    'Every track was matched!': 'Tüm şarkılar eşleşti!',
    'No matching tracks found in your local library.':
        'Yerel kütüphanende eşleşen şarkı bulunamadı.',
    'Import {n} tracks': '{n} şarkıyı içe aktar',
    'Library quality breakdown': 'Kütüphane kalite dağılımı',
    '{analyzed} of {total} tracks analyzed ({pending} pending)':
        '{total} şarkıdan {analyzed} tanesi analiz edildi ({pending} bekliyor)',
    '{total} tracks analyzed': '{total} şarkı analiz edildi',
    'Analyzing': 'Analiz ediliyor',
    'Analyze library': 'Kütüphaneyi analiz et',
    'Analyzed {n} tracks': '{n} şarkı analiz edildi',
    'All tracks are already analyzed': 'Tüm şarkılar zaten analiz edildi',
    'Hi-Res': 'Hi-Res',
    'Lossless': 'Kayıpsız',
    'High': 'Yüksek',
    'Standard': 'Standart',
    'Low': 'Düşük',
    'Duplicate tracks': 'Kopya şarkılar',
    '{groups} groups · {extra} extra copies ({size})':
        '{groups} grup · {extra} fazladan kopya ({size})',
    'Hide lower-quality copies': 'Düşük kaliteli kopyaları gizle',
    'Hidden {n} lower-quality copies (files kept on disk)':
        '{n} düşük kaliteli kopya gizlendi (dosyalar diskte korundu)',
    'All lower-quality copies are already hidden':
        'Tüm düşük kaliteli kopyalar zaten gizli',
    'No duplicate songs found in your library.':
        'Kütüphanende kopya şarkı bulunamadı.',
    'Recommended': 'Önerilen',
    'Hidden': 'Gizli',
    'Hide': 'Gizle',
    'Unhide': 'Göster',
    'Delete duplicate file?': 'Kopya dosya silinsin mi?',
    'This permanently deletes the audio file from your device. You can hide it instead if you want to keep the file.':
        'Bu işlem ses dosyasını cihazından kalıcı olarak siler. Dosyayı korumak istiyorsan bunun yerine gizleyebilirsin.',
    'Delete file': 'Dosyayı sil',
    'Playback speed': 'Oynatma hızı',
    'Adjust playback tempo with pitch preservation':
        'Ses perdesini koruyarak oynatma hızını ayarla',
    'Audio output device': 'Ses çıkış cihazı',
    'Choose which speaker, headphones, or DAC receives audio':
        'Sesin hangi hoparlör, kulaklık veya DAC üzerinden verileceğini seç',
    'System default': 'Sistem varsayılanı',
    'Refresh devices': 'Cihazları yenile',
    'Background & System Tray': 'Arka Plan ve Sistem Tepsisi',
    'Keep running in system tray when closed':
        'Kapatıldığında sistem tepsisinde çalışmaya devam et',
    'Closing the window hides NeoModern to the tray so music keeps playing in the background':
        'Pencereyi kapattığında NeoModern sistem tepsisine gizlenir ve müzik arka planda çalmaya devam eder',
    'Offline stream cache': 'Çevrimdışı akış önbelleği',
    'Cache streamed tracks locally for offline listening or save them to your library':
        'İnternetten çalınan şarkıları çevrimdışı dinlemek için önbelleğe al veya kalıcı olarak kütüphanene kaydet',
    'Manage': 'Yönet',
    'Cache streamed tracks for offline playback':
        'Çevrimdışı çalma için akışları önbelleğe al',
    'Automatically keeps played remote streams in a size-limited LRU cache':
        'Çalınan uzak akışları boyut sınırlı önbellekte otomatik tutar',
    'Cache size limit': 'Önbellek boyut sınırı',
    'Auto-save played streams to library':
        'Çalınan akışları otomatik olarak kütüphaneye kaydet',
    'Copies every cached stream permanently into your library folder (off by default)':
        'Önbelleğe alınan her akışı kalıcı olarak kütüphane klasörüne kopyalar (varsayılan kapalı)',
    'Cached tracks': 'Önbellekteki şarkılar',
    'Clear cache': 'Önbelleği temizle',
    'Stream cache cleared': 'Akış önbelleği temizlendi',
    'No cached streams yet. Tracks played from external sources will appear here.':
        'Henüz önbellekte akış yok. Dış kaynaklardan çalınan şarkılar burada görünür.',
    'Play offline': 'Çevrimdışı çal',
    'Save to library': 'Kütüphaneye kaydet',
    'Saved': 'Kaydedildi',
    'Saved to library: {path}': 'Kütüphaneye kaydedildi: {path}',
    'Remove from cache': 'Önbellekten kaldır',
    'Unavailable': 'Kullanılamıyor',
    'Listen Together (sync playback)': 'Birlikte Dinle (eşzamanlı çalma)',
    'Play the same track in sync on every connected guest device over LAN':
        'Yerel ağdaki tüm bağlı misafir cihazlarda aynı şarkıyı eşzamanlı çal',
    'Open files': 'Dosya aç',
    'Open Audio Files': 'Ses Dosyalarını Aç',
    'Add Audio Files to Queue': 'Sıraya Ses Dosyası Ekle',
    'Opened files': 'Açılan dosyalar',
    'Selected files have no local path and cannot be played directly.':
        'Seçilen dosyaların yerel yolu olmadığı için doğrudan çalınamadı.',
    'Find on Wi-Fi': 'Wi-Fi\'da Bul',
    'No computers found on this Wi-Fi network.':
        'Bu Wi-Fi ağında bilgisayar bulunamadı.',
    'Forget Computer': 'Bilgisayarı Unut',
    'Remote': 'Kumanda',
    'Remote: {name}': 'Kumanda: {name}',
    'Waiting for playback state from {name}...':
        '{name} cihazından oynatma durumu bekleniyor...',
    'Computer player is stopped': 'Bilgisayar oynatıcısı durduruldu',
    'UP NEXT': 'SIRADAKİLER',
    'Queue is empty': 'Sıra boş',
    'Large deletion blocked by Sync Guard':
        'Büyük silme işlemi Eşitleme Koruması tarafından durduruldu',
    'This sync would remove {favs} favorites and delete {pls} playlists. Apply anyway?':
        'Bu eşitleme {favs} favoriyi kaldıracak ve {pls} çalma listesini silecek. Yine de uygulansın mı?',
    'Experimental — Party Queue (Guest)':
        'Deneysel — Parti Sırası (Misafir)',
    'Joined {host}': '{host} oturumuna katılındı',
    'Join a computer\'s local Party Queue or Listen Together session':
        'Bir bilgisayarın yerel Parti Sırası veya Birlikte Dinle oturumuna katıl',
    'Disabled by default. Turn on to join a nearby Party Queue.':
        'Varsayılan olarak kapalı. Yakındaki bir Parti Sırasına katılmak için aç.',
    'Connected to {host}': '{host} cihazına bağlanıldı',
    'Listen Together active — playback synced with host':
        'Birlikte Dinle aktif — çalma ev sahibiyle eşzamanlı',
    'Open Party Queue': 'Parti Sırasını Aç',
    'Leave': 'Ayrıl',
    'Host IP:port (optional)': 'Ev sahibi IP:port (isteğe bağlı)',
    'Join': 'Katıl',
    'Enter the 6-digit Party Queue code.': '6 haneli Parti Sırası kodunu gir.',
    'Party Queue · {host}': 'Parti Sırası · {host}',
    'Search host library to add tracks...':
        'Sıraya eklemek için ev sahibi kütüphanesinde ara...',
    'No matching tracks on host': 'Ev sahibinde eşleşen şarkı bulunamadı',
    'Added "{title}" to the host queue':
        '"{title}" ev sahibi sırasına eklendi',
    'Host queue is empty. Search above to add tracks.':
        'Ev sahibi sırası boş. Şarkı eklemek için yukarıdan ara.',
    'UP NEXT ON HOST': 'EV SAHİBİNDE SIRADAKİLER',
    'Diagnostics & Problem Report': 'Tanılama ve Sorun Bildirimi',
    'Collect app info, settings, and recent logs with home paths hidden':
        'Uygulama bilgisi, ayarlar ve son günlükleri kullanıcı yolu gizli olarak toplar',
    'Report a Problem': 'Sorun Bildir',
    'Generates a redacted plain-text report you can copy, save, or attach to a GitHub issue.':
        'Kopyalayabileceğin, kaydedebileceğin veya GitHub sorununa ekleyebileceğin temizlenmiş düz metin raporu üretir.',
    'Problem Report': 'Sorun Raporu',
    'Home folder paths are replaced with ~ before sharing.':
        'Paylaşmadan önce ev klasörü yolları ~ ile gizlenir.',
    'Could not build problem report.': 'Sorun raporu oluşturulamadı.',
    'Copied report to clipboard.': 'Rapor panoya kopyalandı.',
    'Save Problem Report': 'Sorun Raporunu Kaydet',
    'Saved report to {path}': 'Rapor kaydedildi: {path}',
    'Report on GitHub': 'GitHub\'da Bildir',
    'Folders': 'Klasörler',
    'Up one folder': 'Üst klasöre çık',
    'Could not load folder.': 'Klasör yüklenemedi.',
    'No folders or tracks found here.': 'Burada klasör veya şarkı bulunamadı.',
    '{n} folders': '{n} klasör',
    'Hide from Library': 'Kütüphaneden Gizle',
    'Hidden "{title}"': '"{title}" gizlendi',
    'Move to Trash': 'Çöp Kutusuna Taşı',
    'Move to Trash?': 'Çöp Kutusuna Taşınsın mı?',
    '"{title}" will be moved to NeoModern Trash. You can restore it later from Settings → Trash.':
        '"{title}" NeoModern Çöp Kutusu\'na taşınacak. Daha sonra Ayarlar → Çöp Kutusu\'ndan geri yükleyebilirsin.',
    'Moved "{title}" to Trash': '"{title}" Çöp Kutusu\'na taşındı',
    'Trash': 'Çöp Kutusu',
    'Restore deleted tracks or permanently remove them from disk':
        'Silinen şarkıları geri yükle veya diskten kalıcı olarak kaldır',
    'Open': 'Aç',
    'Empty Trash': 'Çöp Kutusunu Boşalt',
    'Empty Trash?': 'Çöp Kutusu Boşaltılsın mı?',
    'All {n} trashed tracks will be permanently removed from disk.':
        'Çöp kutusundaki {n} şarkının tamamı diskten kalıcı olarak silinecek.',
    'Trash is empty.': 'Çöp kutusu boş.',
    'Could not load Trash.': 'Çöp kutusu yüklenemedi.',
    'Restored "{title}"': '"{title}" geri yüklendi',
    'Could not restore track.': 'Şarkı geri yüklenemedi.',
    'Delete permanently': 'Kalıcı olarak sil',
    'Delete permanently?': 'Kalıcı olarak silinsin mi?',
    '"{title}" will be permanently removed from disk and cannot be recovered.':
        '"{title}" diskten kalıcı olarak silinecek ve geri getirilemeyecek.',
    'Auto-empty Trash': 'Çöp Kutusunu otomatik boşalt',
    'After {n} days': '{n} gün sonra',
    'Copy songs from PC (Wi-Fi)': 'PC\'den şarkı kopyala (Wi-Fi)',
    'Copy from {name}': '{name} cihazından kopyala',
    'Search songs on your computer...': 'Bilgisayarındaki şarkılarda ara...',
    'No matching tracks on computer.': 'Bilgisayarda eşleşen şarkı bulunamadı.',
    'Could not reach the paired computer.': 'Eşleşmiş bilgisayara ulaşılamadı.',
    'Track transfer failed.': 'Şarkı aktarımı başarısız oldu.',
    'Copied "{title}" to this device': '"{title}" bu cihaza kopyalandı',
    'Copy to this device': 'Bu cihaza kopyala',
    'Transfer': 'Aktar',
    'No hidden tracks.': 'Gizlenmiş şarkı yok.',
    'Unhidden "{title}"': '"{title}" tekrar gösteriliyor',
    'From PC': 'PC\'den Al',
    'Send to PC': 'PC\'ye Gönder',
    'Send to PC (Wi-Fi)': 'Bilgisayara Gönder (Wi-Fi)',
    'Sent "{title}" to PC': '"{title}" bilgisayara gönderildi',
    'Search songs on this device...': 'Bu cihazdaki şarkılarda ara...',
    'No matching songs on this device.': 'Bu cihazda eşleşen şarkı bulunamadı.',
    'Wi-Fi Transfer': 'Wi-Fi Aktarımı',
    'Offline': 'Çevrimdışı',
    'Streamed tracks are cached here automatically for offline playback.':
        'Dinlenen çevrimiçi akışlar çevrimdışı oynatma için otomatik olarak burada önbelleğe alınır.',
    'No offline cached tracks yet.': 'Henüz çevrimdışı önbelleğe alınmış şarkı yok.',
    'Saved "{title}" to library': '"{title}" kütüphaneye kaydedildi',
    'Edit Album Tags': 'Albüm Etiketlerini Düzenle',
    'Leave a field blank to keep each track\'s existing value.':
        'Boş bırakılan alanlar her şarkıdaki mevcut değerini korur.',
    'Track Artist': 'Parça Sanatçısı',
    'Unchanged if blank': 'Boş bırakılırsa değişmez',
    'Apply to all tracks': 'Tüm parçalara uygula',
    'Enter a valid 4-digit year.': 'Geçerli bir 4 haneli yıl gir.',
    'Updated tags for {n} tracks': '{n} parçanın etiketi güncellendi',
    'Could not update tags.': 'Etiketler güncellenemedi.',
    'Export playlists & favorites (M3U)': 'Çalma listelerini ve favorileri dışa aktar (M3U)',
    'Export all playlists and Favorites as standard .m3u files for other players':
        'Tüm çalma listelerini ve Favorileri başka oynatıcılar için standart .m3u dosyaları olarak kaydeder',
    'Exported {n} M3U playlists': '{n} adet M3U listesi dışa aktarıldı',
    'No playlists or favorites to export.': 'Dışa aktarılacak çalma listesi veya favori yok.',
    'Lyrics timing': 'Söz zamanlaması',
    'Lyrics earlier': 'Sözleri öne al',
    'Lyrics later': 'Sözleri geciktir',
    'Reset timing': 'Zamanlamayı sıfırla',
    'Copy error': 'Hatayı kopyala',
    'Error copied': 'Hata panoya kopyalandı',
    'Active and recent downloads appear here.':
        'Devam eden ve son indirmeler burada görünür.',
    'No failed downloads.': 'Hatalı indirme yok.',
    'No completed downloads.': 'Tamamlanan indirme yok.',
    '{n} active': '{n} aktif',
    '{n} failed': '{n} hatalı',
    '{n} done': '{n} tamamlandı',
    'Play next': 'Sıradaki olarak çal',
    'Playing next': 'Sıradaki olarak eklendi',
    'Add to queue': 'Sıraya ekle',
    'Added to queue': 'Sıraya eklendi',
    'Still caching stream — try again in a moment.':
        'Akış hâlâ önbelleğe alınıyor — birkaç saniye sonra tekrar dene.',
    'Already saved to library': 'Kütüphaneye zaten kaydedildi',
    'Download to device': 'Cihaza indir',
    'On device': 'Cihazda',
    'Already on device': 'Zaten cihazda',
    'Downloaded "{title}" to device': '"{title}" cihaza indirildi',
    'Keep permanently': 'Kalıcı kaydet',
    'Automatic cache — tap download to keep permanently':
        'Otomatik geçici önbellek — kalıcı yapmak için indir simgesine bas',
    'Add a music folder or search online to start listening right away.':
        'Hemen dinlemeye başlamak için bir müzik klasörü ekle veya çevrimiçi ara.',
    'Allow access to your music files': 'Müzik dosyalarına erişime izin ver',
    'Grant audio permission to scan and play songs on your device.':
        'Cihazındaki şarkıları taramak ve çalmak için ses izni ver.',
    'Allow': 'İzin ver',
    'Waiting...': 'Bekleniyor...',
    'Your Library': 'Kütüphanen',
    'Your library is empty.': 'Kütüphanen henüz boş.',
    'Filter your library...': 'Kütüphanende filtrele...',
    'Recents': 'Son eklenenler',
    'Alphabetical': 'Alfabetik',
    'Songs, artists or albums': 'Şarkı, sanatçı veya albüm ara',
    'Songs, artists, albums or podcasts': 'Şarkı, sanatçı, albüm veya podcast ara',
    'Complete missing tags': 'Eksik etiketleri tamamla',
    'Scan albums and tracks with missing covers, years, or artist/album tags via MusicBrainz':
        'Kapak, yıl veya sanatçı/albüm etiketi eksik kayıtları MusicBrainz ile toplu tara',
    'Scans albums missing covers or years and tracks missing artist/album tags via MusicBrainz. Only high-confidence matches (85%+) are shown for review.':
        'Kapağı veya yılı eksik albümleri ve sanatçı/albüm etiketi eksik parçaları MusicBrainz ile tarar. Yalnızca yüksek güvenli (%85+) eşleşmeler onayına sunulur.',
    'Metadata matching is disabled. Enable it in Modules and turn off Offline Mode.':
        'Etiket eşleştirme kapalı. Modüller sekmesinden açıp Çevrimdışı Modu kapat.',
    'All albums and tracks already have complete tags.':
        'Tüm albüm ve parçalarda temel etiketler zaten dolu.',
    'No high-confidence matches found for the scanned items.':
        'Taranan kayıtlar için yüksek güvenli eşleşme bulunamadı.',
    'Updated {n} items.': '{n} kayıt güncellendi.',
    'Scanning library...': 'Kütüphane taranıyor...',
    'Applying: {name}': 'Uygulanıyor: {name}',
    '{n} matches ready': '{n} eşleşme hazır',
    'Select all': 'Tümünü seç',
    'Clear selection': 'Seçimi temizle',
    'Download missing album covers': 'Eksik albüm kapaklarını indir',
    'Start scan': 'Taramayı başlat',
    'Scan again': 'Tekrar tara',
    'Apply selected ({n})': 'Seçilenleri uygula ({n})',
    'Keyboard Shortcuts & Tips': 'Klavye Kısayolları ve İpuçları',
    'Keyboard Shortcuts': 'Klavye Kısayolları',
    'Play / Pause': 'Oynat / Duraklat',
    'Seek backward / forward 5s': '5 sn geri / ileri sar',
    'Previous / Next track': 'Önceki / Sonraki parça',
    'Volume up / down': 'Sesi artır / azalt',
    'Mute / Unmute': 'Sesi kapat / aç',
    'Toggle shuffle': 'Karıştırmayı aç / kapat',
    'Cycle repeat mode': 'Tekrar modunu değiştir',
    'Navigation & Library': 'Gezinme ve Kütüphane',
    'Focus search': 'Aramaya odaklan',
    'Open audio file or folder': 'Ses dosyası veya klasör aç',
    'Select multiple tracks in Songs': 'Şarkılarda çoklu seçim yap',
    'Right-click': 'Sağ tık',
    'Track actions, tag editor & queue': 'Parça menüsü, etiket düzenleyici ve sıra',
    'Show this shortcuts guide': 'Bu kısayol rehberini aç',
    'Online search on desktop needs yt-dlp':
        'Masaüstünde çevrimiçi arama için yt-dlp gerekir',
    'Install yt-dlp once using the command below, then attach it in Settings → Modules.':
        'Aşağıdaki komutla yt-dlp aracını bir kez kurup Ayarlar → Modüller bölümünden bağlayabilirsin.',
    'Command copied': 'Komut kopyalandı',
    'Open Settings': 'Ayarları Aç',
    'Local & online music': 'Yerel ve çevrimiçi müzik',
    'Play lossless local files or search and stream online tracks in one place.':
        'Kayıpsız yerel dosyaları çal veya çevrimiçi parçaları tek yerden arayıp dinle.',
    'Smart tags & synced lyrics': 'Akıllı etiketler ve senkron sözler',
    'Auto-complete missing tags and covers via MusicBrainz and follow live lyrics.':
        'Eksik etiket ve kapakları MusicBrainz ile tamamla, canlı şarkı sözlerini takip et.',
    'Profiles & Wi-Fi sync': 'Profiller ve Wi-Fi senkronizasyon',
    'Keep separate favorites and podcasts per profile and sync or remote-control across devices.':
        'Her profil için ayrı favoriler ve podcastler tut, cihazlar arası senkronize et veya uzaktan kontrol et.',
    'Choose profile photo': 'Profil fotoğrafı seç',
    'Welcome, {name}!': 'Hoş geldin, {name}!',
    'Your personal listening space is ready.':
        'Kişisel dinleme alanın hazır.',
    'Personal favorites, playlists & Recap':
        'Kişisel favoriler, çalma listeleri ve Özet',
    'Your likes, playlists, queue, and listening stats stay separate from other profiles.':
        'Beğenilerin, çalma listelerin, sıran ve dinleme istatistiklerin diğer profillerden ayrı tutulur.',
    'Shared music library': 'Ortak müzik kütüphanesi',
    'Music folders already added on this device are immediately ready to play.':
        'Bu cihazda ekli müzik klasörleri hemen çalmaya hazır.',
    'Optional PIN & photo': 'İsteğe bağlı PIN ve fotoğraf',
    'Personalize your avatar or add a PIN anytime from Profiles.':
        'Profiller ekranından istediğin zaman fotoğraf ekleyebilir veya PIN koyabilirsin.',
    'Set photo': 'Fotoğraf seç',
    'Start listening': 'Dinlemeye başla',
    'Enter a profile name.': 'Bir profil adı gir.',
    'Profile photo': 'Profil fotoğrafı',
    'Remove photo': 'Fotoğrafı kaldır',
    'Change photo': 'Fotoğrafı değiştir',
    'Enter PIN for {name}': '{name} için PIN gir',
    'Switch': 'Geç',
    'Rename Profile': 'Profili Yeniden Adlandır',
    'Profile name': 'Profil adı',
    'Delete Profile': 'Profili Sil',
    'Delete "{name}" and its favorites, podcasts, playlists, and listening history?':
        '"{name}" profilini ve favorileri, podcastleri, çalma listeleri ile dinleme geçmişini silmek istiyor musun?',
    'Each profile keeps its own queue, favorites, podcasts, playlists, and listening history.':
        'Her profil kendi sırasını, favorilerini, podcastlerini, çalma listelerini ve dinleme geçmişini ayrı tutar.',
    'PIN protected': 'PIN korumalı',
    'Change / Clear PIN': 'PIN değiştir / kaldır',
    'Set PIN': 'PIN koy',
    'Switch away before deleting': 'Silmeden önce başka profile geç',
    'Delete profile': 'Profili sil',
    'New profile name': 'Yeni profil adı',
    'Maximum of {n} profiles reached': 'En fazla {n} profil oluşturulabilir',
    '4 to 8 digits': '4 ile 8 rakam',
    'Manage PIN ({name})': 'PIN Yönetimi ({name})',
    'Set PIN ({name})': 'PIN Koy ({name})',
    'Enter 4–8 digit PIN': '4–8 haneli PIN gir',
    'Remove PIN': 'PIN kaldır',
    'PIN must be 4 to 8 digits.': 'PIN 4 ile 8 rakam arasında olmalı.',
    'Save PIN': 'PIN kaydet',
    'Enter your PIN.': 'PIN kodunu gir.',
    'Locked Profile': 'Kilitli Profil',
    'Enter PIN to unlock this profile': 'Bu profili açmak için PIN gir',
    'PIN (4–8 digits)': 'PIN (4–8 rakam)',
    'Unlock': 'Kilidi Aç',
    'Or switch profile': 'Veya başka profile geç',
    'Album Purist': 'Albüm Tutkunu',
    'Album not found.': 'Albüm bulunamadı.',
    'Albums, genres, rhythm & activity': 'Albümler, türler, ritim ve aktivite',
    'All': 'Tümü',
    'Allow configured HTTP/JSON and OpenSubsonic providers':
        'Yapılandırılmış HTTP/JSON ve OpenSubsonic kaynaklarına izin ver',
    'Allow configured HTTP/JSON, OpenSubsonic, and CLI providers':
        'Yapılandırılmış HTTP/JSON, OpenSubsonic ve CLI kaynaklarına izin ver',
    'Allow phone connections': 'Telefon bağlantılarına izin ver',
    'Artist Info': 'Sanatçı Bilgisi',
    'Artist enrichment cancelled ({done}/{total}).':
        'Sanatçı bilgisi zenginleştirme iptal edildi ({done}/{total}).',
    'Attach .lrc file': '.lrc dosyası ekle',
    'Attached .lrc file': '.lrc dosyası eklendi',
    'Auto-Save Fetched Lyrics': 'Çekilen Sözleri Otomatik Kaydet',
    'Auto-save, library coverage, offline export, and LRCLIB sharing':
        'Otomatik kaydetme, kütüphane kapsamı, çevrimdışı dışa aktarma ve LRCLIB paylaşımı',
    'Back': 'Geri',
    'Block all network requests (online search, lyrics, metadata, and updates)':
        'Tüm ağ isteklerini engelle (çevrimiçi arama, sözler, etiketler ve güncellemeler)',
    'Cannot share lyrics: {reason}': 'Şarkı sözü paylaşılamadı: {reason}',
    'Check GitHub Releases for new Neomodern builds':
        'Yeni NeoModern sürümleri için GitHub Releases\'ı kontrol et',
    'Clear finished': 'Bitenleri temizle',
    'Collapse sidebar': 'Kenar çubuğunu daralt',
    'Configure a neutral external provider: HTTP/JSON (http:// or https://), OpenSubsonic / Navidrome (subsonic://user:pass@host or subsonics://), or a desktop CLI/JSON adapter (cli:/path/to/adapter).':
        'Harici bir kaynak yapılandır: HTTP/JSON (http:// veya https://), OpenSubsonic / Navidrome (subsonic://kullanici:sifre@adres veya subsonics://) ya da masaüstü CLI/JSON bağdaştırıcısı (cli:/yol/bagdastirici).',
    'Connected': 'Bağlı',
    'Copied QR code to clipboard.': 'QR kodu panoya kopyalandı.',
    'Copy': 'Kopyala',
    'Copy URL': 'URL Kopyala',
    'Could not export playlists.': 'Çalma listeleri dışa aktarılamadı.',
    'Daily Mixes': 'Günlük Karışımlar',
    'Default music downloads folder': 'Varsayılan müzik indirme klasörü',
    'Device name': 'Cihaz adı',
    'Download album': 'Albümü indir',
    'Downloads ({n})': 'İndirmeler ({n})',
    'Embedded': 'Gömülü',
    'End': 'Bitir',
    'End Session': 'Oturumu Bitir',
    'End of this song': 'Bu şarkının sonunda',
    'Endpoint': 'Uç nokta',
    'Enriching {artist}...': '{artist} zenginleştiriliyor...',
    'Equivalent in back-to-back films': 'Arka arkaya film eşdeğeri',
    'Expand Lyrics': 'Sözleri Büyüt',
    'Expand sidebar': 'Kenar çubuğunu genişlet',
    'Failed to start download.': 'İndirme başlatılamadı.',
    'Fetch biographies and artist artwork for your library':
        'Kütüphanendeki sanatçılar için biyografi ve görsel çek',
    'Field Changes': 'Alan Değişiklikleri',
    'Focus': 'Odak',
    'GUESTS': 'MİSAFİRLER',
    'Good afternoon': 'Tünaydın',
    'Good evening': 'İyi akşamlar',
    'Good morning': 'Günaydın',
    'Good night': 'İyi geceler',
    'Hide details': 'Detayları gizle',
    'Host': 'Sunucu',
    'Host a LAN Jam so nearby devices can queue songs':
        'Yakındaki cihazların sıraya şarkı ekleyebilmesi için yerel ağ Jam oturumu aç',
    'Import': 'İçe Aktar',
    'Individual network features (Lyrics, Metadata, External Sources, Updates) can be toggled in the Modules tab.':
        'Tekil ağ özellikleri (Sözler, Etiketler, Harici Kaynaklar, Güncellemeler) Modüller sekmesinden açılıp kapatılabilir.',
    'JOIN CODE': 'KATILIM KODU',
    'LAN Sync & Remote': 'Yerel Ağ Senkronizasyonu ve Kumanda',
    'LRCLIB synced & plain lyrics and local .lrc files':
        'LRCLIB senkron/düz sözler ve yerel .lrc dosyaları',
    'Listen on your local network so paired phones can sync and control playback':
        'Eşleşmiş telefonların senkronize olup çalmayı kontrol edebilmesi için yerel ağda dinle',
    'Loading lyrics coverage...': 'Şarkı sözü kapsamı yükleniyor...',
    'Looking for lyrics...': 'Şarkı sözleri aranıyor...',
    'Lyrics for "{title}" are already on LRCLIB.':
        '"{title}" için şarkı sözleri zaten LRCLIB\'de mevcut.',
    'Lyrics preview': 'Söz önizlemesi',
    'Lyrics share finished': 'Şarkı sözü paylaşımı tamamlandı',
    'Lyrics sharing cancelled': 'Şarkı sözü paylaşımı iptal edildi',
    'Manage paired devices in the Sync tab':
        'Eşleşmiş cihazları Senkron sekmesinden yönet',
    'Master switch for all outbound network traffic':
        'Tüm dış ağ trafiği için ana anahtar',
    'Metadata & Artist Info': 'Etiketler ve Sanatçı Bilgisi',
    'Modules & Extensions': 'Modüller ve Eklentiler',
    'Most active around {hour}': 'En aktif saat: {hour}',
    'MusicBrainz album tags, tracklists, and artist info':
        'MusicBrainz albüm etiketleri, parça listeleri ve sanatçı bilgisi',
    'My Computer': 'Bilgisayarım',
    'Name': 'Ad',
    'Network access for lyrics is currently disabled.':
        'Şarkı sözleri için ağ erişimi şu anda kapalı.',
    'New Code': 'Yeni Kod',
    'Next in queue': 'Sırada sonraki',
    'Next up': 'Sıradaki',
    'No active or recent downloads.': 'Aktif veya yakın tarihli indirme yok.',
    'No guests have joined yet.': 'Henüz katılan misafir yok.',
    'No local lyrics found for "{title}".':
        '"{title}" için yerel şarkı sözü bulunamadı.',
    'No paired devices yet.': 'Henüz eşleşmiş cihaz yok.',
    'No results for "{query}"': '"{query}" için sonuç bulunamadı',
    'Nothing after this song.': 'Bu şarkıdan sonra sırada parça yok.',
    'Nothing playing.': 'Şu anda çalan parça yok.',
    'Now playing': 'Şimdi çalıyor',
    'OFFLINE': 'ÇEVRİMDIŞI',
    'Offline mode active — all external requests blocked':
        'Çevrimdışı mod etkin — tüm dış istekler engellendi',
    'Offline mode active — network modules are paused':
        'Çevrimdışı mod etkin — ağ modülleri duraklatıldı',
    'On Repeat': 'Tekrar Tekrar',
    'Only local .lrc or embedded lyrics can be shared.':
        'Yalnızca yerel .lrc veya dosyaya gömülü sözler paylaşılabilir.',
    'Open queue': 'Sırayı aç',
    'PAIRED DEVICES': 'EŞLEŞMİŞ CİHAZLAR',
    'PAIRING CODE': 'EŞLEŞTİRME KODU',
    'Pair Phone': 'Telefon Eşleştir',
    'Pairing / party code detected:': 'Eşleştirme / parti kodu algılandı:',
    'Party Queue (Jam)': 'Parti Sırası (Jam)',
    'Pause': 'Duraklat',
    'Play a local track with local lyrics to share it with LRCLIB.':
        'LRCLIB ile paylaşmak için yerel sözlü bir parça çal.',
    'Playing': 'Çalıyor',
    'Playlist': 'Çalma Listesi',
    'Profile: {name} · Expires in {secs}s':
        'Profil: {name} · {secs} sn içinde dolacak',
    'Published current track lyrics to LRCLIB.':
        'Çalan parçanın sözleri LRCLIB\'e gönderildi.',
    'QR scan failed: {error}': 'QR tarama başarısız: {error}',
    'Queued download: {name}': 'İndirme sıraya alındı: {name}',
    'RECENT GUEST ADDITIONS': 'SON MİSAFİR EKLEMELERİ',
    'Ready to share "{title}" to LRCLIB.':
        '"{title}" LRCLIB ile paylaşılmaya hazır.',
    'Recently added': 'Son eklenenler',
    'Refresh Pairing Code': 'Eşleştirme Kodunu Yenile',
    'Refresh lyrics': 'Sözleri yenile',
    'Release URL copied': 'Sürüm bağlantısı kopyalandı',
    'Release Updates': 'Sürüm Güncellemeleri',
    'Repeat': 'Tekrarla',
    'Repeat: {mode}': 'Tekrar: {mode}',
    'Restore': 'Geri Yükle',
    'Save Cached Lyrics to Files': 'Önbellekteki Sözleri Dosyaya Yaz',
    'Save cached lyrics to files': 'Önbellekteki sözleri dosyaya yaz',
    'Saved {saved} lyrics files ({skipped} skipped)':
        '{saved} şarkı sözü kaydedildi ({skipped} atlandı)',
    'Saving...': 'Kaydediliyor...',
    'Scan all library artists to populate missing biographies and images.':
        'Eksik biyografi ve görselleri tamamlamak için tüm sanatçıları tara.',
    'Scanned QR Code': 'Taranan QR Kodu',
    'Search failed': 'Arama başarısız',
    'Search online': 'Çevrimiçi ara',
    'Searching...': 'Aranıyor...',
    'Secondary lookup when LRCLIB has no match':
        'LRCLIB eşleşme bulamadığında yedek arama',
    'Share of your total listening time': 'Toplam dinleme sürendeki payı',
    'Shared lyrics to LRCLIB': 'Şarkı sözleri LRCLIB ile paylaşıldı',
    'Sharing cancelled.': 'Paylaşım iptal edildi.',
    'Sharing lyrics to LRCLIB...': 'Sözler LRCLIB ile paylaşılıyor...',
    'Sharing...': 'Paylaşılıyor...',
    'Show less': 'Daha az göster',
    'Show lyrics': 'Sözleri göster',
    'Show more': 'Daha fazla göster',
    'Show more details': 'Daha fazla detay göster',
    'Sidecar': 'Yan dosya (.lrc)',
    'Skip Explorer': 'Hızlı Gezgin',
    'Sleep timer': 'Uyku zamanlayıcısı',
    'Start a local Party Queue so nearby devices can scan or enter a join code to append tracks.':
        'Yakındaki cihazların QR tarayarak veya kod girerek sıraya parça ekleyebilmesi için yerel Parti Sırası başlat.',
    'Steady Listener': 'İstikrarlı Dinleyici',
    'Stop': 'Durdur',
    'Store online lyrics alongside audio files or in tags':
        'Çevrimiçi sözleri ses dosyalarının yanına veya etiketlerine kaydet',
    'Superfan': 'Sıkı Hayran',
    'Sync': 'Senkron',
    'Sync Now': 'Şimdi Senkronize Et',
    'Synced Lyrics': 'Senkron Şarkı Sözleri',
    'Syncing...': 'Senkronize ediliyor...',
    'Time Warp': 'Zaman Yolculuğu',
    'Toggle built-in modules and external providers':
        'Yerleşik modülleri ve harici kaynakları aç/kapat',
    'Track needs title, artist, album, and duration metadata to share.':
        'Paylaşım için parçanın başlık, sanatçı, albüm ve süre bilgisi gerekir.',
    'Turn off timer': 'Zamanlayıcıyı kapat',
    'Unknown artist': 'Bilinmeyen sanatçı',
    'Updated {n} artists.': '{n} sanatçı güncellendi.',
    'Write cached lyrics to sidecar .lrc files or audio tags according to your save mode':
        'Önbellekteki sözleri seçili kaydetme moduna göre .lrc yan dosyalarına veya ses etiketlerine yaz',
    'Your Vibe': 'Dinleme Tarzın',
    'managed': 'yönetilen',
    'missing': 'eksik',
    'new version': 'yeni sürüm',
    'ready': 'hazır',
    '{n} added': '{n} eklendi',
    '{n} paired device(s) on local Wi-Fi':
        'Yerel Wi-Fi\'da {n} eşleşmiş cihaz',
    '{pct}% tracks finished': 'Parçaların %{pct} kadarı sonuna kadar dinlendi',
    '{plays} plays · {time} on one song':
        'Tek şarkıda {plays} dinleme · {time}',
    '≈ {n} movies': '≈ {n} film',
    'Auto-process downloads': 'İndirilenleri otomatik düzenle',
    'Automatically clean titles, complete missing tags & covers (85%+ match), and pre-fetch lyrics after downloading':
        'İndirme sonrası başlıkları temizle, eksik etiket ve kapakları (%85+ eşleşmede) tamamla ve şarkı sözlerini önceden çek',
    'Host Library': 'Host Kütüphanesi',
    'My Device': 'Cihazımdan',
    'Search online tracks via host...': 'Host üzerinden çevrimiçi parça ara...',
    'Search your library to send to host...':
        'Host sırasına göndermek için kütüphanende ara...',
    'No online tracks found': 'Çevrimiçi parça bulunamadı',
    'No matching tracks on this device': 'Bu cihazda eşleşen parça bulunamadı',
    'Sent "{title}" to the host queue': '"{title}" host sırasına gönderildi',
    'Send to host queue': 'Host sırasına gönder',
    'Recent searches': 'Son aramalar',
    'Remove from history': 'Geçmişten kaldır',
    'Identify by audio': 'Sesten tanı',
    'Fingerprinting audio & querying AcoustID...':
        'Ses parmak izi çıkarılıyor ve AcoustID sorgulanıyor...',
    'Audio fingerprinting (AcoustID)': 'Ses parmak izi (AcoustID)',
    'Configured — identify untagged tracks by sound':
        'Yapılandırıldı — etiketsiz parçaları sesten tanı',
    'Add a free AcoustID API key to identify untagged tracks by audio':
        'Etiketsiz parçaları sesten tanımak için ücretsiz AcoustID API anahtarı ekle',
    'Change key': 'Anahtarı değiştir',
    'Configure': 'Ayarla',
    'AcoustID API Key': 'AcoustID API Anahtarı',
    'Get a free application API key at acoustid.org/new-application and paste it here.':
        'acoustid.org/new-application adresinden ücretsiz bir uygulama API anahtarı alıp buraya yapıştır.',
    'API key': 'API anahtarı',
    'Matched via audio ({pct}%) — review and click Save.':
        'Sesten tanındı (%{pct}) — kontrol edip Kaydet\'e bas.',
    'No audio fingerprint match found on AcoustID.':
        'AcoustID üzerinde ses parmak izi eşleşmesi bulunamadı.',
    'New playlist': 'Yeni çalma listesi',
    'Keep missing tracks to stream & download on tap':
        'Yüklü olmayan parçaları tıkla-çal / indir olarak sakla',
    'Imported {matched} local + {pending} cloud tracks to Favorites':
        'Beğenilenler\'e {matched} yerel + {pending} bulut parça aktarıldı',
    'Not downloaded yet ({n})': 'Henüz indirilmemiş ({n})',
    'Download missing ({n})': 'Eksikleri indir ({n})',
    'No online match found for "{title}"': '"{title}" için çevrimiçi eşleşme bulunamadı',
    'Playing & downloading "{title}"...': '"{title}" çalınıyor ve indiriliyor...',
    'Queued download for "{title}"': '"{title}" indirme sırasına eklendi',
    'Queued {n} missing tracks for download':
        '{n} eksik parça indirme sırasına eklendi',
    'Online Artists': 'Çevrimiçi Sanatçılar',
    'In Library': 'Kütüphanede',
    'Import playlist (M3U / CSV / ZIP)':
        'Çalma listesi içe aktar (M3U / CSV / ZIP)',
    'File / ZIP': 'Dosya / ZIP',
    'Paste link': 'Link yapıştır',
    'Choose an M3U/CSV playlist file, or an Exportify / Google Takeout .zip archive to import all playlists at once.':
        'Tek bir M3U/CSV dosyası veya tüm listeleri tek seferde aktarmak için Exportify / Google Takeout .zip arşivi seç.',
    'Choose file or .zip': 'Dosya veya .zip seç',
    'Paste a public YouTube Music, YouTube, Spotify, or Deezer playlist link.':
        'Herkese açık YouTube Music, YouTube, Spotify veya Deezer çalma listesi linkini yapıştır.',
    'Fetch playlist': 'Listeyi çek',
    'No CSV or M3U playlists found inside this ZIP.':
        'Bu ZIP arşivinde CSV veya M3U çalma listesi bulunamadı.',
    'Paste a valid http(s) playlist link.':
        'Geçerli bir http(s) çalma listesi linki yapıştır.',
    'No tracks found at this link.': 'Bu linkte parça bulunamadı.',
    'Bulk ZIP import ({n} lists)': 'Toplu ZIP aktarımı ({n} liste)',
    'Import {n} lists': '{n} listeyi aktar',
    'Imported {lists} playlists ({matched} local + {pending} cloud tracks)':
        '{lists} liste aktarıldı ({matched} yerel + {pending} bulut parça)',
    'PCM verification (spectral & bit-depth)':
        'PCM doğrulama (spektrum ve bit derinliği)',
    'Verify lossless (PCM)': 'Kayıpsızları doğrula (PCM)',
    'Verifying PCM': 'PCM doğrulanıyor',
    'Verified {n} lossless tracks via PCM':
        '{n} kayıpsız parça PCM ile doğrulandı',
    'All lossless tracks are already verified':
        'Tüm kayıpsız parçalar zaten doğrulandı',
    'Inspect spectrum (PCM)': 'Spektrumu incele (PCM)',
    'Verified': 'Doğrulandı',
    'Suspect transcode': 'Şüpheli transcode',
    'Padded 24→16 bit': 'Doldurulmuş 24→16 bit',
    'Unverified': 'Doğrulanmadı',
    'Add to playlist': 'Çalma listesine ekle',
    'Find a playlist': 'Çalma listesi ara',
    'No matching playlists.': 'Eşleşen çalma listesi yok.',
    'Lyrics options': 'Söz seçenekleri',
    'Source: {source}': 'Kaynak: {source}',
    'Podcasts': 'Podcastler',
    'Continue listening': 'Dinlemeye devam et',
    'Latest episodes': 'Son bölümler',
    'Your shows': 'Programların',
    'Following': 'Takipte',
    'Podcasts & Shows': 'Podcastler ve Programlar',
    'Subscribe from link': 'Bağlantıdan abone ol',
    'Searching podcasts...': 'Podcastler aranıyor...',
    'Offline mode is active — podcast network features are paused.': 'Çevrimdışı mod etkin — podcast ağ özellikleri duraklatıldı.',
    'More': 'Daha fazla',
    'Podcast': 'Podcast',
    'Import OPML': 'OPML içe aktar',
    'Export OPML': 'OPML dışa aktar',
    'Refresh all': 'Tümünü yenile',
    'Search podcasts or paste an RSS / Apple Podcasts link': 'Podcast ara veya RSS / Apple Podcasts bağlantısı yapıştır',
    'Search podcasts in Search, or paste an RSS / Apple Podcasts link': 'Search ekranında podcast ara veya RSS / Apple Podcasts bağlantısı yapıştır',
    'Shows': 'Programlar',
    'Latest': 'Son Bölümler',
    'In Progress': 'Devam Edenler',
    'No podcasts found.': 'Podcast bulunamadı.',
    '{n} episodes': '{n} bölüm',
    'Subscribe': 'Abone ol',
    'No podcast subscriptions yet. Search above or paste an RSS feed link.': 'Henüz podcast aboneliği yok. Yukarıdan ara veya bir RSS bağlantısı yapıştır.',
    'No podcast downloads yet.': 'Henüz podcast indirmesi yok.',
    '{n} downloaded · {size}': '{n} indirildi · {size}',
    'Subscribed to {title}': '{title} abone olundu',
    'Refreshed {count} show(s), {added} new episode(s)': '{count} program yenilendi, {added} yeni bölüm',
    'Refreshed {count} show(s), {added} new episode(s), {failed} failed': '{count} program yenilendi, {added} yeni bölüm, {failed} başarısız',
    'Imported {subscribed} subscribed, {already} already subscribed, {failed} failed': '{subscribed} abone olundu, {already} zaten abone, {failed} başarısız',
    'Could not import OPML: {error}': 'OPML içe aktarılamadı: {error}',
    'Podcasts exported': 'Podcastler dışa aktarıldı',
    'Could not export OPML: {error}': 'OPML dışa aktarılamadı: {error}',
    'Unsubscribe': 'Abonelikten çık',
    'Unsubscribe from this podcast? Downloaded episodes will be deleted.': 'Bu podcast\'ten çıkılsın mı? İndirilen bölümler silinecek.',
    'Play latest': 'En yeni bölümü çal',
    'Auto-download on': 'Otomatik indirme açık',
    'Auto-download off': 'Otomatik indirme kapalı',
    'Search episodes': 'Bölüm ara',
    'Unplayed': 'Dinlenmemiş',
    'Downloaded': 'İndirilenler',
    'No episodes to play yet.': 'Henüz çalınacak bölüm yok.',
    'Refresh failed: {error}': 'Yenileme başarısız: {error}',
    'Already up to date': 'Zaten güncel',
    'Refreshed: {added} new episode(s)': 'Yenilendi: {added} yeni bölüm',
    'No episodes found.': 'Bölüm bulunamadı.',
    'Mark as unplayed': 'Dinlenmedi işaretle',
    'Mark as played': 'Dinlendi işaretle',
    'Delete download': 'İndirmeyi sil',
    'Cancel download': 'İndirmeyi iptal et',
    'Download again': 'Tekrar indir',
    'Show notes': 'Bölüm notları',
    'No description.': 'Açıklama yok.',
    'Download failed': 'İndirme başarısız',
    'Back 15 seconds': '15 saniye geri',
    'Forward 30 seconds': '30 saniye ileri',
    'Back 15s': '15 sn geri',
    'Forward 30s': '30 sn ileri',
    'RSS/OPML feeds, directory search, artwork and downloads': 'RSS/OPML beslemeleri, dizin arama, kapak ve indirmeler',
    'Podcast Index API': 'Podcast Index API',
    'Optional: enter your own Podcast Index API key and secret. They are stored locally and only sent to api.podcastindex.org. Clearing the key removes both.': 'İsteğe bağlı: kendi Podcast Index API anahtarını ve gizli anahtarını gir. Yalnız bu cihazda saklanır ve sadece api.podcastindex.org adresine gönderilir. Anahtarı temizlemek ikisini de siler.',
    'API secret': 'API gizli anahtarı',
    'Paste your Podcast Index API key': 'Podcast Index API anahtarını yapıştır',
    'Saved — leave blank to keep': 'Kayıtlı — korumak için boş bırak',
    'Paste your Podcast Index API secret': 'Podcast Index API gizli anahtarını yapıştır',
    'Could not save credentials': 'Kimlik bilgileri kaydedilemedi',
    'Podcast Index API credentials saved': 'Podcast Index API bilgileri kaydedildi',
    'Chapters': 'Bölümler',
    'No chapters.': 'Bölüm yok.',
    'Could not load chapters.': 'Bölümler yüklenemedi.',
    'Untitled chapter': 'Başlıksız bölüm',
    'Transcript': 'Transkript',
    'Could not load transcript.': 'Transkript yüklenemedi.',
    'No transcript cues.': 'Transkript satırı yok.',
    'Audio sources': 'Ses kaynakları',
    'Original source': 'Özgün kaynak',
    'Alternate source': 'Alternatif kaynak',
  };
}

/// Translates [key] into the currently selected language, substituting `{param}`.
String t(String key, [Map<String, Object?>? params]) =>
    AppStrings.translate(key, params);
