import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Lightweight local JSON store for recent search queries shared between
/// Desktop SearchView and Mobile _SearchTab.
class SearchHistoryStore {
  SearchHistoryStore._();

  static const int maxItems = 10;
  static final ValueNotifier<List<String>> items =
      ValueNotifier<List<String>>(const []);
  static bool _loaded = false;
  static File? _file;

  static Future<File?> _resolveFile() async {
    if (_file != null) return _file;
    try {
      final dir = await getApplicationSupportDirectory();
      _file = File('${dir.path}${Platform.pathSeparator}search_history.json');
      return _file;
    } catch (_) {
      return null;
    }
  }

  static Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final file = await _resolveFile();
    if (file == null || !file.existsSync()) return;
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final list = decoded
            .whereType<String>()
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .take(maxItems)
            .toList(growable: false);
        items.value = list;
      }
    } catch (_) {}
  }

  static Future<void> add(String query) async {
    final trimmed = query.trim();
    if (trimmed.length < 2) return;
    final lower = trimmed.toLowerCase();
    final next = <String>[
      trimmed,
      ...items.value.where((e) => e.toLowerCase() != lower),
    ].take(maxItems).toList(growable: false);
    items.value = next;
    await _persist(next);
  }

  static Future<void> remove(String query) async {
    final lower = query.trim().toLowerCase();
    final next = items.value
        .where((e) => e.toLowerCase() != lower)
        .toList(growable: false);
    items.value = next;
    await _persist(next);
  }

  static Future<void> clear() async {
    items.value = const [];
    await _persist(const []);
  }

  static Future<void> _persist(List<String> list) async {
    final file = await _resolveFile();
    if (file == null) return;
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(list));
    } catch (_) {}
  }
}
