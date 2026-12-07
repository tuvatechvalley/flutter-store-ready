// SARIF 2.1.0 exporter for project_report.dart findings (plus a small CLI
// helper for GitHub Actions output writing so action.yml needs no Node/Python).
//
// Only dart:convert and dart:io: runs on Windows, macOS and Linux without
// `pub get`.

import 'dart:convert';
import 'dart:io';

const sarifSchema = 'https://json.schemastore.org/sarif-2.1.0.json';
const sarifVersion = '2.1.0';
const sarifToolName = 'flutter-store-ready';
const sarifToolInfoUri =
    'https://github.com/tuvatechvalley/flutter-store-ready';
const sarifToolVersion = '0.2.0';
const _maxDescriptionLength = 1024;

const _levelToSarif = <String, String>{
  'fail': 'error',
  'warn': 'warning',
  'manual': 'note',
};

const _levelToProblemSeverity = <String, String>{
  'fail': 'error',
  'warn': 'warning',
  'manual': 'recommendation',
};

const _levelToSecuritySeverity = <String, String>{
  'fail': '8.0',
  'warn': '5.0',
  'manual': '2.0',
};

const _levelRank = <String, int>{'manual': 1, 'warn': 2, 'fail': 3};

const _knownExtensions =
    r'(?:dart|xml|gradle|kts|plist|pbxproj|json|yaml|yml|swift|kt|java|arb|properties|entitlements|xcprivacy|md|txt|ts|tsx|js|jsx|m|mm|h|lock)';

const _rootFileNames = <String>[
  'pubspec.yaml',
  'pubspec.lock',
  'AndroidManifest.xml',
  'Info.plist',
  'key.properties',
  'keystore.properties',
  'store_policies.json',
  'app.json',
  'eas.json',
  'package.json',
  'Podfile',
  'build.gradle',
  'build.gradle.kts',
  'settings.gradle',
  'settings.gradle.kts',
  'PrivacyInfo.xcprivacy',
  'analysis_options.yaml',
];

final _pathWithSepLineRe = RegExp(
  '(?:[A-Za-z]:[/\\\\]|/)?(?:[A-Za-z0-9_.-]+[/\\\\])+[A-Za-z0-9_.-]+\\.$_knownExtensions:(\\d+)',
);

final _pathWithSepOnlyRe = RegExp(
  '(?:[A-Za-z]:[/\\\\]|/)?(?:[A-Za-z0-9_.-]+[/\\\\])+[A-Za-z0-9_.-]+\\.$_knownExtensions(?![A-Za-z0-9_.:/-])',
);

final _rootFilePattern = _rootFileNames.map(RegExp.escape).join('|');
final _rootFileLineRe = RegExp(
  '(?<![A-Za-z0-9_./\\\\-])($_rootFilePattern):(\\d+)',
);
final _rootFileOnlyRe = RegExp(
  '(?<![A-Za-z0-9_./\\\\-])($_rootFilePattern)(?![A-Za-z0-9_.:/-])',
);

final _domainPrefixRe = RegExp(
  r'^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.(?:com|dev|org|io|net|app|gov|edu|co)/',
  caseSensitive: false,
);

final _securityRuleRe = RegExp(
  r'\b(security|secret|secrets|forbidden|pinning|ats|cleartext|keychain|keystore|token|https|credential|credentials|signing|password|api.?key)\b',
  caseSensitive: false,
);

String _slug(String text) {
  final lowered = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  final trimmed = lowered.replaceAll(RegExp(r'^-+|-+$'), '');
  return trimmed.isEmpty ? 'general' : trimmed;
}

String _truncate(String text, int maxLength) {
  if (text.length <= maxLength) return text;
  return '${text.substring(0, maxLength - 1)}…';
}

bool _isSecurityRule(String section, String title) =>
    _securityRuleRe.hasMatch('$section $title');

/// Normalizes an optional relative path prefix (for monorepos where the
/// audited app lives in a subdirectory such as `apps/mobile`).
String normalizePathPrefix(String? rawPrefix) {
  if (rawPrefix == null) return '';
  var cleaned = rawPrefix.trim().replaceAll('\\', '/');
  while (cleaned.startsWith('./')) {
    cleaned = cleaned.substring(2);
  }
  while (cleaned.startsWith('/')) {
    cleaned = cleaned.substring(1);
  }
  while (cleaned.endsWith('/')) {
    cleaned = cleaned.substring(0, cleaned.length - 1);
  }
  if (cleaned.isEmpty || cleaned == '.') return '';
  final segments = cleaned.split('/');
  if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) return '';
  return cleaned;
}

/// Picks a real project entry file (instead of `.`) for project-wide findings
/// that do not mention a specific source file.
String resolveDefaultSarifUri(String? projectRoot) {
  if (projectRoot != null && projectRoot.isNotEmpty) {
    const candidates = [
      'pubspec.yaml',
      'app.json',
      'package.json',
      'android/app/src/main/AndroidManifest.xml',
      'ios/Runner/Info.plist',
      'AndroidManifest.xml',
      'Info.plist',
    ];
    for (final rel in candidates) {
      if (File('$projectRoot/$rel').existsSync()) return rel;
    }
  }
  return 'pubspec.yaml';
}

String? _normalizeCandidateUri(
  String rawPath, {
  String? projectRoot,
  String pathPrefix = '',
}) {
  var cleaned = rawPath.trim().replaceAll('\\', '/');
  if (cleaned.isEmpty || cleaned.contains('://')) return null;
  if (_domainPrefixRe.hasMatch(cleaned)) return null;

  if (projectRoot != null && projectRoot.isNotEmpty) {
    var rootNorm = projectRoot.trim().replaceAll('\\', '/');
    while (rootNorm.endsWith('/')) {
      rootNorm = rootNorm.substring(0, rootNorm.length - 1);
    }
    if (rootNorm.isNotEmpty) {
      final lowerCleaned = cleaned.toLowerCase();
      final lowerRoot = '${rootNorm.toLowerCase()}/';
      if (lowerCleaned.startsWith(lowerRoot)) {
        cleaned = cleaned.substring(rootNorm.length + 1);
      }
    }
  }

  // Strip Windows drive prefix (e.g. C:/) or leading slash for relative SARIF URI.
  cleaned = cleaned.replaceFirst(RegExp(r'^[A-Za-z]:/'), '');
  while (cleaned.startsWith('./')) {
    cleaned = cleaned.substring(2);
  }
  while (cleaned.startsWith('/')) {
    cleaned = cleaned.substring(1);
  }
  if (cleaned.isEmpty) return null;

  final segments = cleaned.split('/');
  if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) return null;

  if (pathPrefix.isNotEmpty &&
      cleaned != pathPrefix &&
      !cleaned.startsWith('$pathPrefix/')) {
    cleaned = '$pathPrefix/$cleaned';
  }
  return cleaned;
}

bool _precededByUrlScheme(String text, int start) {
  final before = text.substring(0, start);
  return RegExp(r'[A-Za-z][A-Za-z0-9+.-]*://[^\s]*$').hasMatch(before);
}

List<Map<String, Object?>> _extractLocations(
  String detail, {
  String? projectRoot,
  String pathPrefix = '',
  required String fallbackUri,
}) {
  final locations = <Map<String, Object?>>[];
  final seen = <String>{};

  void addLocation(String rawPath, int? line) {
    if (locations.length >= 20) return;
    final uri = _normalizeCandidateUri(
      rawPath,
      projectRoot: projectRoot,
      pathPrefix: pathPrefix,
    );
    if (uri == null) return;
    final startLine = line == null ? null : (line < 1 ? 1 : line);
    final key = startLine == null ? uri : '$uri:$startLine';
    if (!seen.add(key)) return;
    final physical = <String, Object?>{
      'artifactLocation': {'uri': uri},
    };
    if (startLine != null) {
      physical['region'] = {'startLine': startLine};
    }
    locations.add({'physicalLocation': physical});
  }

  for (final m in _pathWithSepLineRe.allMatches(detail)) {
    if (_precededByUrlScheme(detail, m.start)) continue;
    final full = m.group(0)!;
    final colonIdx = full.lastIndexOf(':');
    final pathPart = full.substring(0, colonIdx);
    final line = int.tryParse(m.group(1)!);
    addLocation(pathPart, line);
  }
  for (final m in _rootFileLineRe.allMatches(detail)) {
    if (_precededByUrlScheme(detail, m.start)) continue;
    addLocation(m.group(1)!, int.tryParse(m.group(2)!));
  }
  if (locations.isNotEmpty) return locations;

  for (final m in _pathWithSepOnlyRe.allMatches(detail)) {
    if (_precededByUrlScheme(detail, m.start)) continue;
    addLocation(m.group(0)!, null);
  }
  for (final m in _rootFileOnlyRe.allMatches(detail)) {
    if (_precededByUrlScheme(detail, m.start)) continue;
    addLocation(m.group(1)!, null);
  }
  if (locations.isNotEmpty) return locations;

  final prefixedFallback =
      _normalizeCandidateUri(fallbackUri, pathPrefix: pathPrefix) ??
      fallbackUri;
  return [
    {
      'physicalLocation': {
        'artifactLocation': {'uri': prefixedFallback},
      },
    },
  ];
}

/// Converts [items] (the `items` list from `findings.json`) to a SARIF 2.1.0
/// JSON-serializable map. `pass` items are omitted because SARIF encodes
/// actionable findings rather than passed checks.
Map<String, Object?> findingsToSarif(
  List<Map<String, Object?>> items, {
  String toolVersion = sarifToolVersion,
  String? projectRoot,
  String? pathPrefix,
  String? defaultUri,
}) {
  final normalizedPrefix = normalizePathPrefix(pathPrefix);
  final fallbackUri = defaultUri ?? resolveDefaultSarifUri(projectRoot);
  final rulesById = <String, Map<String, Object?>>{};
  final ruleKeyById = <String, String>{};
  final ruleIdByKey = <String, String>{};
  final ruleRankById = <String, int>{};
  final results = <Map<String, Object?>>[];

  String resolveRuleId(String section, String title) {
    final key = '$section\u0000$title';
    final existing = ruleIdByKey[key];
    if (existing != null) return existing;
    final base = '${_slug(section)}/${_slug(title)}';
    var candidate = base;
    var suffix = 2;
    while (ruleKeyById.containsKey(candidate) &&
        ruleKeyById[candidate] != key) {
      candidate = '$base-$suffix';
      suffix++;
    }
    ruleKeyById[candidate] = key;
    ruleIdByKey[key] = candidate;
    return candidate;
  }

  for (final item in items) {
    final level = '${item['level'] ?? ''}'.toLowerCase();
    final sarifLevel = _levelToSarif[level];
    if (sarifLevel == null) continue;

    final section = '${item['section'] ?? 'General'}';
    final title = '${item['title'] ?? 'Finding'}';
    final detail = '${item['detail'] ?? ''}'.replaceAll('\n', ' ').trim();
    final fixRaw = item['fix'] as String?;
    final fix = (fixRaw ?? '').replaceAll('\n', ' ').trim();
    final ruleId = resolveRuleId(section, title);
    final problemSeverity = _levelToProblemSeverity[level]!;
    final isSecurity = _isSecurityRule(section, title);
    final rank = _levelRank[level] ?? 0;

    if (!rulesById.containsKey(ruleId)) {
      final helpText = fix.isNotEmpty ? fix : title;
      final fullDesc = _truncate(
        detail.isNotEmpty ? '$title: $detail' : title,
        _maxDescriptionLength,
      );
      final properties = <String, Object?>{
        'tags': [section, 'level:$level'],
        'problem.severity': problemSeverity,
      };
      if (isSecurity) {
        properties['security-severity'] = _levelToSecuritySeverity[level]!;
      }
      rulesById[ruleId] = {
        'id': ruleId,
        'shortDescription': {'text': _truncate(title, _maxDescriptionLength)},
        'fullDescription': {'text': fullDesc},
        'help': {
          'text': helpText,
          'markdown': '**Section:** $section\n\n**Fix:** $helpText',
        },
        'defaultConfiguration': {'level': sarifLevel},
        'properties': properties,
      };
      ruleRankById[ruleId] = rank;
    } else if (rank > (ruleRankById[ruleId] ?? 0)) {
      final rule = rulesById[ruleId]!;
      rule['defaultConfiguration'] = {'level': sarifLevel};
      final props = (rule['properties']! as Map<String, Object?>);
      props['problem.severity'] = problemSeverity;
      if (isSecurity) {
        props['security-severity'] = _levelToSecuritySeverity[level]!;
      }
      ruleRankById[ruleId] = rank;
    }

    final messageBuffer = StringBuffer(title);
    if (detail.isNotEmpty) {
      messageBuffer.write(' — $detail');
    }
    if (fix.isNotEmpty) {
      messageBuffer.write(' (Fix: $fix)');
    }
    final messageText = messageBuffer.toString();

    final locs = _extractLocations(
      detail,
      projectRoot: projectRoot,
      pathPrefix: normalizedPrefix,
      fallbackUri: fallbackUri,
    );
    for (final loc in locs) {
      results.add({
        'ruleId': ruleId,
        'level': sarifLevel,
        'message': {'text': messageText},
        'locations': [loc],
      });
    }
  }

  return {
    r'$schema': sarifSchema,
    'version': sarifVersion,
    'runs': [
      {
        'tool': {
          'driver': {
            'name': sarifToolName,
            'informationUri': sarifToolInfoUri,
            'version': toolVersion,
            'rules': rulesById.values.toList(),
          },
        },
        'results': results,
      },
    ],
  };
}

/// Writes [items] as a formatted SARIF 2.1.0 file at [outputPath].
File writeSarifReport(
  List<Map<String, Object?>> items,
  String outputPath, {
  String toolVersion = sarifToolVersion,
  String? projectRoot,
  String? pathPrefix,
  String? defaultUri,
}) {
  final payload = findingsToSarif(
    items,
    toolVersion: toolVersion,
    projectRoot: projectRoot,
    pathPrefix: pathPrefix,
    defaultUri: defaultUri,
  );
  final file = File(outputPath);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
  );
  return file;
}

/// CLI helper for `action.yml`: reads `findings.json` and writes GitHub Action
/// outputs safely using a unique heredoc delimiter (no `node`/`python` needed).
void main(List<String> args) {
  if (args.length != 5 || args[0] != '--github-output') {
    stderr.writeln(
      'Usage: dart run sarif_export.dart --github-output <findings.json> <sarifFile> <reportFile> <githubOutputFile>',
    );
    exitCode = 2;
    return;
  }
  final findingsPath = args[1];
  final sarifPath = args[2];
  final reportPath = args[3];
  final githubOutputPath = args[4];

  for (final value in [findingsPath, sarifPath, reportPath]) {
    if (value.contains('\n') || value.contains('\r')) {
      stderr.writeln('Invalid output path containing newline character.');
      exitCode = 2;
      return;
    }
  }

  final data =
      jsonDecode(File(findingsPath).readAsStringSync()) as Map<String, Object?>;
  final counts = (data['counts'] as Map?)?.cast<String, Object?>() ?? const {};
  final entries = <String, String>{
    'verdict': '${data['verdict'] ?? 'not_ready'}',
    'blocking-count': '${counts['fail'] ?? 0}',
    'warning-count': '${counts['warn'] ?? 0}',
    'manual-count': '${counts['manual'] ?? 0}',
    'sarif-file': sarifPath,
    'report-file': reportPath,
    'findings-file': findingsPath,
  };

  final delim = '__FSR_OUT_${DateTime.now().microsecondsSinceEpoch}__';
  final buf = StringBuffer();
  for (final e in entries.entries) {
    buf
      ..writeln('${e.key}<<$delim')
      ..writeln(e.value)
      ..writeln(delim);
  }
  File(
    githubOutputPath,
  ).writeAsStringSync(buf.toString(), mode: FileMode.append);
}
