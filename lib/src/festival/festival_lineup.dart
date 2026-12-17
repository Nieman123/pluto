import 'festival_models.dart';

/// Splits an artist's genre text ("House, techno / disco") into tags.
List<String> festivalArtistGenres(FestivalArtist artist) => artist.genres
    .split(RegExp(r'\s*(?:,|/|·|\||&|\band\b)\s*', caseSensitive: false))
    .map((String g) => g.trim())
    .where((String g) => g.isNotEmpty)
    .toList(growable: false);

/// Genre chips for the lineup: each genre once (case-insensitive), most
/// common first, then A to Z. The first spelling seen is kept.
List<String> festivalLineupGenres(Iterable<FestivalArtist> artists) {
  final Map<String, String> spelling = <String, String>{};
  final Map<String, int> counts = <String, int>{};
  for (final FestivalArtist artist in artists) {
    final Set<String> seen = <String>{};
    for (final String genre in festivalArtistGenres(artist)) {
      final String key = genre.toLowerCase();
      if (!seen.add(key)) continue;
      spelling.putIfAbsent(key, () => _capitalize(genre));
      counts[key] = (counts[key] ?? 0) + 1;
    }
  }
  final List<String> keys = counts.keys.toList()
    ..sort((String a, String b) {
      final int byCount = counts[b]!.compareTo(counts[a]!);
      return byCount != 0 ? byCount : a.compareTo(b);
    });
  return <String>[for (final String key in keys) spelling[key]!];
}

/// Whether [artist] matches the search text and the chosen genre (if any).
/// Search looks at the name first, then genres and bio.
bool festivalArtistMatches(
  FestivalArtist artist, {
  String query = '',
  String? genre,
}) {
  if (genre != null &&
      !festivalArtistGenres(artist)
          .any((String g) => g.toLowerCase() == genre.toLowerCase())) {
    return false;
  }
  final String q = _fold(query.trim());
  if (q.isEmpty) return true;
  final String haystack = _fold(
    '${artist.name} ${artist.genres} ${artist.bio}',
  );
  return q.split(RegExp(r'\s+')).every(haystack.contains);
}

String _capitalize(String value) =>
    value.isEmpty ? value : value[0].toUpperCase() + value.substring(1);

/// Lowercase without common accents, so "Beyonce" finds "Beyoncé".
String _fold(String value) {
  const String from = 'àáâãäåèéêëìíîïòóôõöùúûüñçýÿ';
  const String to = 'aaaaaaeeeeiiiiooooouuuuncyy';
  final StringBuffer out = StringBuffer();
  for (final int rune in value.toLowerCase().runes) {
    final String char = String.fromCharCode(rune);
    final int i = from.indexOf(char);
    out.write(i < 0 ? char : to[i]);
  }
  return out.toString();
}
