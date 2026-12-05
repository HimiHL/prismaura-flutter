/// SemVer / short-numeric version comparator for plugin downgrade protection
/// per PLUGIN_API §3.5.
class PluginVersion {
  static final RegExp _pattern = RegExp(
    r'^v?(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:-([0-9A-Za-z.-]+))?(?:\+.*)?$',
  );

  /// Returns negative if [a] < [b], 0 if equal, positive if [a] > [b],
  /// or `null` if either version string is not comparable.
  static int? compare(String a, String b) {
    final pa = _parse(a.trim());
    final pb = _parse(b.trim());
    if (pa == null || pb == null) return null;

    for (var i = 0; i < 3; i++) {
      final diff = pa.core[i].compareTo(pb.core[i]);
      if (diff != 0) return diff;
    }
    if (pa.pre.isEmpty && pb.pre.isEmpty) return 0;
    if (pa.pre.isEmpty) return 1;
    if (pb.pre.isEmpty) return -1;

    final len = pa.pre.length < pb.pre.length ? pa.pre.length : pb.pre.length;
    for (var i = 0; i < len; i++) {
      final sa = pa.pre[i];
      final sb = pb.pre[i];
      final na = int.tryParse(sa);
      final nb = int.tryParse(sb);
      int cmp;
      if (na != null && nb != null) {
        cmp = na.compareTo(nb);
      } else if (na != null) {
        cmp = -1;
      } else if (nb != null) {
        cmp = 1;
      } else {
        cmp = sa.compareTo(sb);
      }
      if (cmp != 0) return cmp;
    }
    return pa.pre.length.compareTo(pb.pre.length);
  }

  /// True when updating from [currentVersion] to [nextVersion] is allowed
  /// (same or higher version, or non-comparable custom version strings).
  static bool isUpdateAllowed(String currentVersion, String nextVersion) {
    final cmp = compare(nextVersion, currentVersion);
    return cmp == null || cmp >= 0;
  }

  static _ParsedVersion? _parse(String input) {
    if (input.isEmpty) return null;
    final m = _pattern.firstMatch(input);
    if (m == null) return null;
    final major = int.tryParse(m.group(1) ?? '');
    if (major == null) return null;
    final minor = int.tryParse(m.group(2) ?? '0') ?? 0;
    final patch = int.tryParse(m.group(3) ?? '0') ?? 0;
    final pre = m.group(4)?.split('.') ?? const <String>[];
    return _ParsedVersion([major, minor, patch], pre);
  }
}

class _ParsedVersion {
  const _ParsedVersion(this.core, this.pre);
  final List<int> core;
  final List<String> pre;
}
