// SARIF 2.1.0 exporter for project_report.dart findings.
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

const _levelToSarif = <String, String>{
  'fail': 'error',
  'warn': 'warning',
  'manual': 'note',
};

const _levelToSecuritySeverity = <String, String>{
  'fail': '8.0',
  'warn': '5.0',
  'manual': '2.0',
};

const _knownExtensions =
    r'(?:dart|xml|gradle|kts|plist|pbxproj|json|yaml|yml|swift|kt|java|arb|properties|entitlements|xcprivacy|md|txt|ts|tsx|js|jsx|m|mm|h)';

final _fileLineRe = RegExp(
  '(?<![a-zA-Z0-9_./\\\\:-])'
  '((?:[A-Za-z0-9_.-]+[/\\\\])+[A-Za-z0-9_.-]+\\.$_knownExtensions)'
  ':(\\d+)',
);

final _fileOnlyRe = RegExp(
  '(?<![a-zA-Z0-9_./\\\\:-])'
  '((?:[A-Za-z0-9_.-]+[/\\\\])+[A-Za-z0-9_.-]+\\.$_knownExtensions)'
  '(?![a-zA-Z0-9_.-])',
);

String _slug(String text) {
  final lowered = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  final trimmed = lowered.replaceAll(RegExp(r'^-+|-+$'), '');
  return trimmed.isEmpty ? 'general' : trimmed;
}

String _normalizeUri(String rawPath) {
  var cleaned = rawPath.trim().replaceAll('\\', '/');
  while (cleaned.startsWith('./')) {
    cleaned = cleaned.substring(2);
  }
  while (cleaned.startsWith('/')) {
    cleaned = cleaned.substring(1);
  }
  return cleaned.isEmpty ? '.' : cleaned;
}

List<Map<String, Object?>> _extractLocations(String detail) {
  final locations = <Map<String, Object?>>[];
  final seen = <String>{};

  for (final m in _fileLineRe.allMatches(detail)) {
    final uri = _normalizeUri(m.group(1)!);
    final line = int.tryParse(m.group(2)!) ?? 1;
    final startLine = line < 1 ? 1 : line;
    final key = '$uri:$startLine';
    if (!seen.add(key)) continue;
    locations.add({
      'physicalLocation': {
        'artifactLocation': {'uri': uri},
        'region': {'startLine': startLine},
      },
    });
    if (locations.length >= 20) return locations;
  }
  if (locations.isNotEmpty) return locations;

  for (final m in _fileOnlyRe.allMatches(detail)) {
    final uri = _normalizeUri(m.group(1)!);
    if (!seen.add(uri)) continue;
    locations.add({
      'physicalLocation': {
        'artifactLocation': {'uri': uri},
      },
    });
    if (locations.length >= 20) return locations;
  }
  if (locations.isNotEmpty) return locations;

  return [
    {
      'physicalLocation': {
        'artifactLocation': {'uri': '.'},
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
}) {
  final rulesById = <String, Map<String, Object?>>{};
  final results = <Map<String, Object?>>[];

  for (final item in items) {
    final level = '${item['level'] ?? ''}'.toLowerCase();
    final sarifLevel = _levelToSarif[level];
    if (sarifLevel == null) continue;

    final section = '${item['section'] ?? 'General'}';
    final title = '${item['title'] ?? 'Finding'}';
    final detail = '${item['detail'] ?? ''}'.replaceAll('\n', ' ').trim();
    final fixRaw = item['fix'] as String?;
    final fix = (fixRaw ?? '').replaceAll('\n', ' ').trim();
    final ruleId = '${_slug(section)}/${_slug(title)}';

    if (!rulesById.containsKey(ruleId)) {
      final helpText = fix.isNotEmpty ? fix : title;
      rulesById[ruleId] = {
        'id': ruleId,
        'shortDescription': {'text': title},
        'fullDescription': {'text': detail.isNotEmpty ? detail : title},
        'help': {
          'text': helpText,
          'markdown': '**Section:** $section\n\n**Fix:** $helpText',
        },
        'defaultConfiguration': {'level': sarifLevel},
        'properties': {
          'tags': [section, 'level:$level'],
          'problem.severity': sarifLevel,
          'security-severity': _levelToSecuritySeverity[level]!,
        },
      };
    }

    final messageBuffer = StringBuffer(title);
    if (detail.isNotEmpty) {
      messageBuffer.write(' — $detail');
    }
    if (fix.isNotEmpty) {
      messageBuffer.write(' (Fix: $fix)');
    }
    final messageText = messageBuffer.toString();

    final locs = _extractLocations(detail);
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
}) {
  final payload = findingsToSarif(items, toolVersion: toolVersion);
  final file = File(outputPath);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
  );
  return file;
}
