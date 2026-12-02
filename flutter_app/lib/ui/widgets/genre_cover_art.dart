import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';
import '../cover_art.dart';

/// Deterministic FNV-1a 32-bit hash for stable per-genre visual motifs.
int _genreHash(String name) {
  final key = name.trim().toLowerCase();
  var hash = 2166136261;
  for (var i = 0; i < key.length; i++) {
    hash ^= key.codeUnitAt(i);
    final lo = (hash & 0xFFFF) * 16777619;
    final hi = (((hash >> 16) & 0xFFFF) * 16777619) << 16;
    hash = (lo + hi) & 0xFFFFFFFF;
  }
  return hash;
}

/// Automatic K30 Editorial Catalog cover artwork for genres.
///
/// Renders in priority order:
/// 1. A 2x2 editorial collage when [coverPaths] has at least 4 distinct covers.
/// 2. A real [CoverArt] image when [coverPath] (or [coverPaths.first]) exists.
/// 3. A deterministic generative Editorial geometric cover (vinyl grooves,
///    acoustic arcs, diagonal catalog rules, or modernist quadrants) tinted
///    with [genreColor] so no genre ever falls back to a generic placeholder.
class GenreCoverArt extends StatelessWidget {
  const GenreCoverArt({
    super.key,
    required this.genreName,
    this.coverPath,
    this.coverPaths = const [],
    this.size = 76,
    this.borderRadius = 6,
    this.showMonogram = true,
  });

  final String genreName;
  final String? coverPath;
  final List<String> coverPaths;
  final double size;
  final double borderRadius;
  final bool showMonogram;

  List<String> _distinctCovers() {
    final seen = <String>{};
    final out = <String>[];
    if (coverPath != null && coverPath!.isNotEmpty) {
      seen.add(coverPath!);
      out.add(coverPath!);
    }
    for (final p in coverPaths) {
      if (p.isNotEmpty && seen.add(p)) {
        out.add(p);
        if (out.length == 4) break;
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final covers = _distinctCovers();

    Widget inner;
    if (covers.length >= 4 && size >= 96) {
      final cell = size / 2;
      inner = Column(
        children: [
          Row(
            children: [
              CoverArt(path: covers[0], size: cell, borderRadius: 0),
              CoverArt(path: covers[1], size: cell, borderRadius: 0),
            ],
          ),
          Row(
            children: [
              CoverArt(path: covers[2], size: cell, borderRadius: 0),
              CoverArt(path: covers[3], size: cell, borderRadius: 0),
            ],
          ),
        ],
      );
    } else if (covers.isNotEmpty) {
      inner = CoverArt(
        path: covers.first,
        size: size,
        borderRadius: 0,
        iconSize: size * 0.36,
      );
    } else {
      inner = _GenerativeGenreArtwork(
        genreName: genreName,
        size: size,
        showMonogram: showMonogram,
      );
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: AppTheme.hairline),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(
          (borderRadius - 1).clamp(0.0, borderRadius),
        ),
        child: inner,
      ),
    );
  }
}

class _GenerativeGenreArtwork extends StatelessWidget {
  const _GenerativeGenreArtwork({
    required this.genreName,
    required this.size,
    required this.showMonogram,
  });

  final String genreName;
  final double size;
  final bool showMonogram;

  String _monogram() {
    final words = genreName
        .trim()
        .split(RegExp(r'[\s/\-&]+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return 'G';
    if (words.length == 1) {
      final w = words.first;
      return w.length >= 2
          ? w.substring(0, 2).toUpperCase()
          : w.toUpperCase();
    }
    return '${words[0][0]}${words[1][0]}'.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final accent = genreColor(genreName);
    final hash = _genreHash(genreName);
    final motif = hash % 4;
    final darkBase = Color.lerp(AppTheme.editorialInk, accent, 0.24)!;
    final deepCorner = Color.lerp(AppTheme.editorialInk, accent, 0.08)!;

    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color.lerp(accent, AppTheme.editorialInk, 0.32)!,
                darkBase,
                deepCorner,
              ],
            ),
          ),
        ),
        CustomPaint(
          painter: _EditorialMotifPainter(
            motif: motif,
            accent: accent,
            seed: hash,
          ),
        ),
        if (showMonogram)
          Positioned(
            left: size * 0.11,
            bottom: size * 0.08,
            child: Text(
              _monogram(),
              style: AppTheme.displayStyle(
                fontSize: (size * 0.28).clamp(14.0, 44.0),
                color: AppTheme.editorialPaper.withValues(alpha: 0.88),
                height: 1.0,
                letterSpacing: -0.4,
              ),
            ),
          ),
      ],
    );
  }
}

class _EditorialMotifPainter extends CustomPainter {
  const _EditorialMotifPainter({
    required this.motif,
    required this.accent,
    required this.seed,
  });

  final int motif;
  final Color accent;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = AppTheme.editorialPaper.withValues(alpha: 0.16)
      ..style = PaintingStyle.stroke
      ..strokeWidth = (size.width * 0.012).clamp(0.8, 1.5);

    final accentFill = Paint()
      ..color = accent.withValues(alpha: 0.26)
      ..style = PaintingStyle.fill;

    switch (motif) {
      case 0:
        // Concentric vinyl grooves anchored off the top-right edge
        final center = Offset(size.width * 0.84, size.height * 0.24);
        canvas.drawCircle(center, size.width * 0.14, accentFill);
        for (var i = 1; i <= 4; i++) {
          canvas.drawCircle(center, size.width * (0.14 + i * 0.13), linePaint);
        }
      case 1:
        // Acoustic frequency arcs rising from bottom-right
        final center = Offset(size.width * 0.92, size.height * 0.92);
        for (var i = 1; i <= 5; i++) {
          final r = size.width * (0.18 + i * 0.15);
          canvas.drawArc(
            Rect.fromCircle(center: center, radius: r),
            math.pi,
            math.pi / 2,
            false,
            linePaint,
          );
        }
        canvas.drawCircle(
          Offset(size.width * 0.76, size.height * 0.26),
          size.width * 0.09,
          accentFill,
        );
      case 2:
        // Diagonal editorial catalog rule lines
        final step = size.width * 0.16;
        for (var x = -size.height; x < size.width + size.height; x += step) {
          canvas.drawLine(
            Offset(x, size.height),
            Offset(x + size.height * 0.65, 0),
            linePaint,
          );
        }
        canvas.drawRect(
          Rect.fromLTWH(
            size.width * 0.58,
            size.height * 0.12,
            size.width * 0.28,
            size.height * 0.28,
          ),
          accentFill,
        );
      default:
        // Minimalist Bauhaus quadrant + hairline cross
        canvas.drawCircle(
          Offset(size.width * 0.72, size.height * 0.30),
          size.width * 0.26,
          accentFill,
        );
        canvas.drawLine(
          Offset(0, size.height * 0.54),
          Offset(size.width, size.height * 0.54),
          linePaint,
        );
        canvas.drawLine(
          Offset(size.width * 0.54, 0),
          Offset(size.width * 0.54, size.height),
          linePaint,
        );
    }
  }

  @override
  bool shouldRepaint(covariant _EditorialMotifPainter oldDelegate) =>
      oldDelegate.motif != motif ||
      oldDelegate.accent != accent ||
      oldDelegate.seed != seed;
}

/// Vibrant, high-contrast Spotify-style palette for Browse All genre tiles.
const List<Color> _spotifyTilePalette = [
  Color(0xFFDC148C), // Magenta
  Color(0xFF006450), // Deep Emerald
  Color(0xFF8400E7), // Vivid Violet
  Color(0xFF1E3264), // Cobalt Navy
  Color(0xFFE8115B), // Crimson Rose
  Color(0xFF27856A), // Pine Teal
  Color(0xFFE13300), // Vermilion Orange
  Color(0xFF503750), // Aubergine Plum
  Color(0xFF148A08), // Forest Green
  Color(0xFFBA5D07), // Burnt Ochre
  Color(0xFF0D73EC), // Electric Blue
  Color(0xFFAF2896), // Orchid Purple
];

Color _spotifyGenreTileColor(String name) {
  final idx = _genreHash(name) % _spotifyTilePalette.length;
  return _spotifyTilePalette[idx];
}

/// Spotify-style vibrant genre tile used by both desktop SearchView and mobile
/// _SearchTab: bold solid color background, crisp white top-left title, and a
/// tilted album cover tucked into the bottom-right corner.
class GenreBrowseCard extends StatefulWidget {
  const GenreBrowseCard({
    super.key,
    required this.name,
    required this.subtitle,
    required this.onTap,
    this.coverPath,
    this.compact = false,
  });

  final String name;
  final String subtitle;
  final String? coverPath;
  final VoidCallback onTap;
  final bool compact;

  @override
  State<GenreBrowseCard> createState() => _GenreBrowseCardState();
}

class _GenreBrowseCardState extends State<GenreBrowseCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final baseColor = _spotifyGenreTileColor(widget.name);
    final tileColor = _hovered
        ? Color.lerp(baseColor, Colors.white, 0.08)!
        : baseColor;
    final coverSize = widget.compact ? 62.0 : 76.0;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(8),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            decoration: BoxDecoration(
              color: tileColor,
              borderRadius: BorderRadius.circular(8),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Tilted album cover tucked into the bottom-right corner
                Positioned(
                  right: widget.compact ? -10 : -12,
                  bottom: widget.compact ? -6 : -8,
                  child: Transform.rotate(
                    angle: 0.42, // ~24 degrees
                    child: Container(
                      width: coverSize,
                      height: coverSize,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(5),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.36),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(5),
                        child: widget.coverPath != null &&
                                widget.coverPath!.isNotEmpty
                            ? CoverArt(
                                path: widget.coverPath,
                                size: coverSize,
                                borderRadius: 0,
                                iconSize: coverSize * 0.36,
                              )
                            : Container(
                                color: Colors.black.withValues(alpha: 0.22),
                                alignment: Alignment.center,
                                child: Text(
                                  widget.name.trim().isNotEmpty
                                      ? widget.name
                                          .trim()
                                          .substring(0, 1)
                                          .toUpperCase()
                                      : '♪',
                                  style: TextStyle(
                                    fontSize: coverSize * 0.42,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white.withValues(alpha: 0.42),
                                  ),
                                ),
                              ),
                      ),
                    ),
                  ),
                ),
                // Top-left bold white title + subtle track count
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    widget.compact ? 12 : 14,
                    widget.compact ? 11 : 13,
                    coverSize * 0.82,
                    10,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: widget.compact ? 15.5 : 17.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                          height: 1.15,
                          letterSpacing: -0.2,
                        ),
                      ),
                      if (widget.subtitle.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          widget.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: Colors.white.withValues(alpha: 0.78),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
