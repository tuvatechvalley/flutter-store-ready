// Regression tests for the audit scripts.
//
//   dart run tests/run.dart [fixture ...]
//
// Each folder in tests/fixtures/ is a tiny project with planted problems and
// decoys (things that look like a problem and are not), plus an
// expected.json:
//
//   args         extra flags for project_report.dart
//   must         findings that have to be there: title, level, and optionally
//                section_contains / detail_contains / detail_not_contains
//   must_not     findings that must be absent (or absent at the given levels)
//   forbidden    exact counts check_forbidden.dart has to report
//
// "must" measures recall, "must_not" and the decoys measure false positives.
// The fixtures are not compiled: the audit only reads text.
//
// Exit code 1 when anything differs. Only dart:io.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import '../skills/flutter-store-ready/scripts/dart_scanner.dart' show listTree;

Future<void> main(List<String> args) async {
  final root = File.fromUri(Platform.script).parent.parent.path;
  final scripts = '$root/skills/flutter-store-ready/scripts';
  final fixtures =
      Directory('$root/tests/fixtures')
          .listSync()
          .whereType<Directory>()
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  var failed = 0;
  var checks = 0;
  for (final dir in fixtures) {
    final name = dir.path.split(RegExp(r'[\\/]')).last;
    if (args.isNotEmpty && !args.contains(name)) continue;
    final expected = jsonDecode(
      File('${dir.path}/expected.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final problems = <String>[];
    final out = Directory.systemTemp.createTempSync('fp_$name');
    try {
      final r = await Process.run(
        Platform.resolvedExecutable,
        [
          '$scripts/project_report.dart',
          dir.path,
          '--skip-gates',
          '--no-fail',
          '--out',
          out.path,
          ...((expected['args'] as List?) ?? const []).cast<String>(),
        ],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      final findings = File('${out.path}/findings.json');
      if (!findings.existsSync()) {
        problems.add(
          'project_report.dart wrote no findings.json:\n${r.stderr}',
        );
      } else {
        final items =
            ((jsonDecode(findings.readAsStringSync()) as Map)['items'] as List)
                .cast<Map<String, Object?>>();
        List<Map<String, Object?>> named(Map<String, Object?> e) => items
            .where(
              (i) =>
                  i['title'] == e['title'] &&
                  (e['section_contains'] == null ||
                      '${i['section']}'.contains('${e['section_contains']}')),
            )
            .toList();

        for (final e
            in ((expected['must'] as List?) ?? const [])
                .cast<Map<String, Object?>>()) {
          checks++;
          final label =
              '"${e['title']}"${e['section_contains'] == null ? '' : ' in ${e['section_contains']}'}';
          final found = named(e);
          if (found.isEmpty) {
            problems.add('missing: $label (expected ${e['level']})');
            continue;
          }
          final match = found
              .where((i) => i['level'] == e['level'])
              .firstOrNull;
          if (match == null) {
            problems.add(
              'wrong level: $label is ${found.map((i) => i['level']).join('/')}, expected ${e['level']}',
            );
            continue;
          }
          final detail = '${match['detail']}';
          if (e['detail_contains'] case final String want
              when !detail.contains(want)) {
            problems.add('$label does not mention "$want": $detail');
          }
          if (e['detail_not_contains'] case final String decoy
              when detail.contains(decoy)) {
            problems.add('false positive: $label mentions "$decoy": $detail');
          }
        }

        for (final e
            in ((expected['must_not'] as List?) ?? const [])
                .cast<Map<String, Object?>>()) {
          checks++;
          final levels = (e['levels'] as List?)?.cast<String>();
          final found = named(e)
              .where((i) => levels == null || levels.contains(i['level']));
          if (found.isNotEmpty) {
            problems.add(
              'false positive: "${e['title']}" reported as ${found.map((i) => i['level']).join('/')}: ${found.first['detail']}',
            );
          }
        }
      }

      if (expected['forbidden'] case final Map<String, Object?> want) {
        checks++;
        final f = await Process.run(Platform.resolvedExecutable, [
          '$scripts/check_forbidden.dart',
          dir.path,
        ], stdoutEncoding: utf8);
        final m = RegExp(r'(\d+) blocking, (\d+) warning')
            .firstMatch('${f.stdout}');
        final got = {
          'blocking': int.parse(m?.group(1) ?? '0'),
          'warnings': int.parse(m?.group(2) ?? '0'),
        };
        if (got['blocking'] != want['blocking'] ||
            got['warnings'] != want['warnings']) {
          problems.add(
            'check_forbidden: got $got, expected $want\n${f.stdout}'.trim(),
          );
        }
      }
    } finally {
      out.deleteSync(recursive: true);
    }

    if (problems.isEmpty) {
      print('PASS  $name');
    } else {
      failed++;
      print('FAIL  $name');
      for (final p in problems) {
        print('      - ${p.replaceAll('\n', '\n        ')}');
      }
    }
  }

  if (args.isEmpty || args.contains('skills')) {
    final problems = _checkSkillFiles('$root/skills');
    checks++;
    if (problems.isEmpty) {
      print('PASS  skills');
    } else {
      failed++;
      print('FAIL  skills');
      for (final p in problems) {
        print('      - $p');
      }
    }
  }

  if (args.isEmpty || args.contains('install')) {
    checks++;
    final problem = await _installMergesWindowsPubspec(scripts);
    if (problem == null) {
      print('PASS  install');
    } else {
      failed++;
      print('FAIL  install\n      - $problem');
    }
  }

  if (args.isEmpty || args.contains('deep-path')) {
    checks++;
    final problem = await _deepPathAudit(scripts);
    if (problem == null) {
      print('PASS  deep-path');
    } else {
      failed++;
      print('FAIL  deep-path\n      - $problem');
    }
  }

  if (args.isEmpty || args.contains('policy-dates')) {
    checks++;
    final problem = await _policyStalenessAndDeadline(scripts);
    if (problem == null) {
      print('PASS  policy-dates');
    } else {
      failed++;
      print('FAIL  policy-dates\n      - $problem');
    }
  }

  if (args.isEmpty || args.contains('sarif')) {
    checks++;
    final problem = await _sarifExport(scripts, root);
    if (problem == null) {
      print('PASS  sarif');
    } else {
      failed++;
      print('FAIL  sarif\n      - $problem');
    }
  }

  print(
    '\n$checks checks, ${failed == 0 ? 'everything passes' : '$failed test(s) failed'}.',
  );
  if (failed > 0) exitCode = 1;
}

/// `install.dart --starter` on a project whose pubspec.yaml has Windows line
/// endings (what `flutter create` writes on Windows) must replace the
/// dependency sections, not append a second copy.
Future<String?> _installMergesWindowsPubspec(String scripts) async {
  final dir = Directory.systemTemp.createTempSync('fp_install');
  try {
    File('${dir.path}/pubspec.yaml').writeAsStringSync(
      [
        'name: sample_app',
        'description: "A new Flutter project."',
        'version: 1.0.0+1',
        '',
        'environment:',
        '  sdk: ^3.8.0',
        '',
        'dependencies:',
        '  flutter:',
        '    sdk: flutter',
        '  cupertino_icons: ^1.0.8',
        '',
        'dev_dependencies:',
        '  flutter_test:',
        '    sdk: flutter',
        '',
        'flutter:',
        '  uses-material-design: true',
        '',
      ].join('\r\n'),
    );
    Directory('${dir.path}/lib').createSync();
    File('${dir.path}/lib/main.dart')
        .writeAsStringSync('void main() {} // _incrementCounter');
    // --force: the starter's Flutter version gate is not what is tested here.
    final r = await Process.run(
      Platform.resolvedExecutable,
      ['$scripts/install.dart', dir.path, '--starter', '--force'],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (r.exitCode != 0) return 'install.dart failed:\n${r.stderr}';
    final pubspec = File('${dir.path}/pubspec.yaml').readAsStringSync();
    for (final key in ['environment', 'dependencies', 'dev_dependencies']) {
      final n = RegExp('^$key:', multiLine: true).allMatches(pubspec).length;
      if (n != 1) return 'pubspec.yaml has $n "$key:" sections after install';
    }
    if (!pubspec.contains('name: sample_app')) return 'package name was lost';
    if (!pubspec.contains('go_router')) return 'starter dependencies missing';
    if (pubspec.contains('cupertino_icons')) return 'old dependencies kept';
    if (!File('${dir.path}/lib/bootstrap.dart').existsSync()) {
      return 'starter lib/ was not copied';
    }
    if (!File('${dir.path}/AGENTS.md').existsSync()) return 'AGENTS.md missing';
    for (final helper in [
      'dart_scanner.dart',
      'project_detector.dart',
      'sarif_export.dart',
      'store_policies.dart',
      'store_policies.json',
    ]) {
      if (!File('${dir.path}/tool/flutter_store_ready/$helper').existsSync()) {
        return 'tool/flutter_store_ready/$helper was not installed';
      }
    }
    return null;
  } finally {
    dir.deleteSync(recursive: true);
  }
}

/// `app_store_readiness.dart` must not crash when the project lives in a
/// Windows path longer than ~248 characters (`Directory.listSync` fails there).
Future<String?> _deepPathAudit(String scripts) async {
  final root = File.fromUri(Platform.script).parent.parent.path;
  final base = Directory.systemTemp.createTempSync('fp_deep');
  try {
    var nested = Directory(base.path);
    while (nested.path.length < 230) {
      nested = Directory('${nested.path}/deep_path_segment_0123456789')
        ..createSync(recursive: true);
    }
    final app = Directory('${nested.path}/app');
    _copyDir(Directory('$root/tests/fixtures/platform-bad'), app);
    final out = Directory('${base.path}/out');
    final r = await Process.run(
      Platform.resolvedExecutable,
      [
        '$scripts/app_store_readiness.dart',
        app.path,
        '--no-fail',
        '--report',
        '${out.path}/APP_STORE_READINESS.md',
        '--json',
        '${out.path}/findings.json',
      ],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if ('${r.stderr}'.contains('PathNotFoundException')) {
      return 'app_store_readiness.dart hit PathNotFoundException:\n${r.stderr}';
    }
    if ('${r.stderr}'.contains('Unhandled exception')) {
      return 'app_store_readiness.dart threw:\n${r.stderr}';
    }
    for (final file in [
      File('${out.path}/APP_STORE_READINESS.md'),
      File('${out.path}/findings.json'),
    ]) {
      if (file.existsSync() &&
          file.readAsStringSync().toLowerCase().contains('could not run')) {
        return '${file.path} says "could not run"';
      }
    }
    return null;
  } on Object catch (e) {
    return 'deep-path audit failed: $e';
  } finally {
    try {
      base.deleteSync(recursive: true);
    } on Object {
      // Long paths can also defeat recursive deletion; ignore cleanup errors.
    }
  }
}

/// Copies every file under [from] into [to]; the repository itself may sit in
/// a deep folder, so the source is listed with [listTree] too.
void _copyDir(Directory from, Directory to) {
  for (final file in listTree(from, recursive: true).whereType<File>()) {
    final rel = file.path.substring(from.path.length + 1);
    File('${to.path}/$rel')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(file.readAsBytesSync());
  }
}

/// Every skill folder: a SKILL.md whose front matter follows the Agent Skills
/// format (name = folder name, a description of at most 1024 characters), and
/// every file it points to exists — in its own folder, or in the
/// flutter-store-ready kit (`<kit>/…`) that the store skills share.
List<String> _checkSkillFiles(String skillsDir) {
  final problems = <String>[];
  final kit = '$skillsDir/flutter-store-ready';
  final policiesFile = File('$kit/scripts/store_policies.json');
  if (!policiesFile.existsSync()) {
    problems.add('flutter-store-ready/scripts/store_policies.json is missing');
  } else {
    try {
      final decoded =
          jsonDecode(policiesFile.readAsStringSync()) as Map<String, Object?>;
      for (final section in ['googlePlay', 'appStore', 'flutter']) {
        if (decoded[section] is! Map) {
          problems.add('store_policies.json missing "$section" object');
        }
      }
    } on Object catch (e) {
      problems.add('store_policies.json invalid JSON: $e');
    }
  }
  for (final dir in Directory(skillsDir).listSync().whereType<Directory>()) {
    final name = dir.path.split(RegExp(r'[\\/]')).last;
    final skill = File('${dir.path}/SKILL.md');
    if (!skill.existsSync()) {
      problems.add('$name: no SKILL.md');
      continue;
    }
    final text = skill.readAsStringSync().replaceAll('\r\n', '\n');
    final front = RegExp(r'^---\n([\s\S]*?)\n---\n').firstMatch(text)?.group(1);
    if (front == null) {
      problems.add('$name: SKILL.md has no front matter');
      continue;
    }
    final declared = RegExp(
      r'^name:\s*(.+)$',
      multiLine: true,
    ).firstMatch(front)?.group(1)?.trim();
    if (declared != name) {
      problems.add('$name: front matter name is "$declared"');
    }
    if (!RegExp(r'^[a-z0-9]+(-[a-z0-9]+)*$').hasMatch(name) ||
        name.length > 64) {
      problems.add('$name: name must be lowercase letters, digits, hyphens');
    }
    final description = RegExp(
      r'^description:\s*(.+)$',
      multiLine: true,
    ).firstMatch(front)?.group(1)?.trim();
    if (description == null || description.isEmpty) {
      problems.add('$name: no description');
    } else if (description.length > 1024) {
      problems.add(
        '$name: description is ${description.length} chars (max 1024)',
      );
    }

    // File references in every Markdown file of the skill.
    for (final md in dir.listSync().whereType<File>().where(
      (f) => f.path.endsWith('.md'),
    )) {
      final mdName = md.path.split(RegExp(r'[\\/]')).last;
      final body = md.readAsStringSync();
      for (final m in RegExp(r'<kit>/([\w./-]+)').allMatches(body)) {
        final target = m.group(1)!.replaceAll(RegExp(r'[.,;:]+$'), '');
        if (!File('$kit/$target').existsSync() &&
            !Directory('$kit/$target').existsSync()) {
          problems.add('$name/$mdName: <kit>/$target does not exist');
        }
      }
      for (final m in RegExp(r'`([A-Z][A-Z0-9-]+\.md)`').allMatches(body)) {
        final target = m.group(1)!;
        if (!File('${dir.path}/$target').existsSync() &&
            !File('$kit/$target').existsSync() &&
            !const {
              'PROJECT_REPORT.md',
              'PLAY_READINESS.md',
              'APP_STORE_READINESS.md',
              'STORE_FORMS.md',
              'REJECTION_RESPONSE.md',
              'SKILL.md',
              'CHANGELOG.md',
              'AGENTS.md',
              'CLAUDE.md',
            }.contains(target)) {
          problems.add('$name/$mdName: `$target` does not exist');
        }
      }
    }
  }
  return problems;
}

/// Same fixture run with two `--today` dates:
/// - fresh & before nextDeadlineDate → Deployment target is warn, no freshness warn
/// - stale (>120 days) & after nextDeadlineDate → Deployment target is fail, freshness warn
Future<String?> _policyStalenessAndDeadline(String scripts) async {
  final dir = Directory.systemTemp.createTempSync('fp_policy_dates');
  try {
    File('${dir.path}/pubspec.yaml').writeAsStringSync(
      'name: policy_fixture\n'
      'version: 1.0.0+1\n'
      'environment:\n  sdk: ^3.8.0\n'
      'dependencies:\n  flutter:\n    sdk: flutter\n',
    );
    Directory('${dir.path}/lib').createSync();
    File('${dir.path}/lib/main.dart').writeAsStringSync('void main() {}\n');
    Directory('${dir.path}/ios/Runner.xcodeproj').createSync(recursive: true);
    File('${dir.path}/ios/Runner.xcodeproj/project.pbxproj').writeAsStringSync(
      'PRODUCT_BUNDLE_IDENTIFIER = com.acme.policy;\n'
      'DEVELOPMENT_TEAM = ABCDE12345;\n'
      'IPHONEOS_DEPLOYMENT_TARGET = 14.0;\n',
    );
    Directory('${dir.path}/ios/Runner').createSync(recursive: true);
    File('${dir.path}/ios/Runner/Info.plist').writeAsStringSync(
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<plist version="1.0"><dict>\n'
      '  <key>CFBundleDisplayName</key><string>PolicyApp</string>\n'
      '  <key>CFBundleShortVersionString</key><string>1.0.0</string>\n'
      '  <key>CFBundleVersion</key><string>1</string>\n'
      '</dict></plist>\n',
    );

    Future<List<Map<String, Object?>>?> runFor(String today) async {
      final out = Directory.systemTemp.createTempSync('fp_policy_out_$today');
      try {
        final r = await Process.run(
          Platform.resolvedExecutable,
          [
            '$scripts/project_report.dart',
            dir.path,
            '--skip-gates',
            '--skip-play',
            '--no-fail',
            '--today',
            today,
            '--out',
            out.path,
          ],
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        final f = File('${out.path}/findings.json');
        if (r.exitCode != 0 || !f.existsSync()) return null;
        return ((jsonDecode(f.readAsStringSync()) as Map)['items'] as List)
            .cast<Map<String, Object?>>();
      } finally {
        out.deleteSync(recursive: true);
      }
    }

    final before = await runFor('2026-12-15');
    if (before == null) return 'project_report.dart failed for 2026-12-15';
    final depBefore = before
        .where((i) => i['title'] == 'Deployment target')
        .firstOrNull;
    if (depBefore == null || depBefore['level'] != 'warn') {
      return 'expected Deployment target warn on 2026-12-15, got ${depBefore?['level']}';
    }
    if (before.any((i) => i['title'] == 'Store policy freshness')) {
      return 'false positive: Store policy freshness warned on 2026-12-15';
    }

    final dayBefore = await runFor('2027-04-30');
    if (dayBefore == null) return 'project_report.dart failed for 2027-04-30';
    final depDayBefore = dayBefore
        .where((i) => i['title'] == 'Deployment target')
        .firstOrNull;
    if (depDayBefore == null || depDayBefore['level'] != 'warn') {
      return 'expected Deployment target warn on 2027-04-30, got ${depDayBefore?['level']}';
    }
    if (!dayBefore.any(
      (i) => i['title'] == 'Store policy freshness' && i['level'] == 'warn',
    )) {
      return 'expected Store policy freshness warn on 2027-04-30';
    }

    final after = await runFor('2027-05-01');
    if (after == null) return 'project_report.dart failed for 2027-05-01';
    final depAfter = after
        .where((i) => i['title'] == 'Deployment target')
        .firstOrNull;
    if (depAfter == null || depAfter['level'] != 'fail') {
      return 'expected Deployment target fail on 2027-05-01, got ${depAfter?['level']}';
    }
    final depDetail = '${depAfter['detail']}';
    if (!depDetail.contains('2027-05-01') || !depDetail.contains('15.0')) {
      return 'Deployment target detail missing deadline/version: $depDetail';
    }
    final stale = after
        .where((i) => i['title'] == 'Store policy freshness')
        .firstOrNull;
    if (stale == null || stale['level'] != 'warn') {
      return 'expected Store policy freshness warn on 2027-05-01, got ${stale?['level']}';
    }
    if (!'${stale['detail']}'.contains('2026-11-27')) {
      return 'Store policy freshness detail missing checkedDate: ${stale['detail']}';
    }

    for (final badArgs in [
      ['--today', 'not-a-date'],
      ['--today'],
    ]) {
      final bad = await Process.run(
        Platform.resolvedExecutable,
        [
          '$scripts/project_report.dart',
          dir.path,
          '--skip-gates',
          '--skip-play',
          '--skip-ios',
          ...badArgs,
        ],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      if (bad.exitCode != 2) {
        return 'expected exit code 2 for $badArgs, got ${bad.exitCode}';
      }
    }
    return null;
  } finally {
    dir.deleteSync(recursive: true);
  }
}

/// Validates SARIF 2.1.0 output from `project_report.dart --sarif <path>` and
/// verifies invalid `--sarif` invocations exit with code 2.
Future<String?> _sarifExport(String scripts, String root) async {
  final out = Directory.systemTemp.createTempSync('fp_sarif');
  try {
    final sarifPath = '${out.path}/results.sarif';
    final fixture = '$root/tests/fixtures/android-edge';
    final r = await Process.run(
      Platform.resolvedExecutable,
      [
        '$scripts/project_report.dart',
        fixture,
        '--skip-gates',
        '--no-fail',
        '--out',
        out.path,
        '--sarif',
        sarifPath,
      ],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (r.exitCode != 0) {
      return 'project_report.dart --sarif failed (${r.exitCode}):\n${r.stderr}';
    }
    final sarifFile = File(sarifPath);
    if (!sarifFile.existsSync()) {
      return 'SARIF file was not created at $sarifPath';
    }
    final decoded =
        jsonDecode(sarifFile.readAsStringSync()) as Map<String, Object?>;
    if (decoded[r'$schema'] !=
        'https://json.schemastore.org/sarif-2.1.0.json') {
      return 'unexpected SARIF \$schema: ${decoded[r'$schema']}';
    }
    if (decoded['version'] != '2.1.0') {
      return 'unexpected SARIF version: ${decoded['version']}';
    }
    final runs = (decoded['runs'] as List?)?.cast<Map<String, Object?>>();
    if (runs == null || runs.isEmpty) return 'SARIF runs is empty';

    final run = runs.first;
    final driver = ((run['tool'] as Map?)?['driver'] as Map?)
        ?.cast<String, Object?>();
    if (driver == null) return 'SARIF tool.driver is missing';
    if (driver['name'] != 'flutter-store-ready') {
      return 'unexpected driver.name: ${driver['name']}';
    }
    if ('${driver['informationUri'] ?? ''}'.isEmpty) {
      return 'driver.informationUri is missing';
    }
    final rules = (driver['rules'] as List?)?.cast<Map<String, Object?>>();
    if (rules == null || rules.isEmpty) return 'driver.rules is empty';
    final ruleIds = <String>{};
    for (final rule in rules) {
      final id = '${rule['id'] ?? ''}';
      if (id.isEmpty) return 'rule with empty id';
      if (!ruleIds.add(id)) return 'duplicate rule id: $id';
    }

    final results = (run['results'] as List?)?.cast<Map<String, Object?>>();
    if (results == null || results.isEmpty) return 'SARIF results is empty';

    final findings = jsonDecode(
      File('${out.path}/findings.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final counts = (findings['counts'] as Map).cast<String, Object?>();
    final hasFail = (counts['fail'] as int? ?? 0) > 0;
    final hasWarn = (counts['warn'] as int? ?? 0) > 0;
    final hasManual = (counts['manual'] as int? ?? 0) > 0;

    final seenLevels = <String>{};
    var hasFileLineLocation = false;
    for (final res in results) {
      final ruleId = '${res['ruleId'] ?? ''}';
      if (!ruleIds.contains(ruleId)) {
        return 'result references unknown ruleId "$ruleId"';
      }
      final level = '${res['level'] ?? ''}';
      if (!const {'error', 'warning', 'note'}.contains(level)) {
        return 'invalid SARIF result level "$level"';
      }
      seenLevels.add(level);
      final msg = '${(res['message'] as Map?)?['text'] ?? ''}';
      if (msg.isEmpty) return 'result for $ruleId has empty message.text';

      final locs = (res['locations'] as List?)?.cast<Map<String, Object?>>();
      if (locs == null || locs.isEmpty) {
        return 'result for $ruleId has no locations';
      }
      final phys = (locs.first['physicalLocation'] as Map?)
          ?.cast<String, Object?>();
      final uri = '${(phys?['artifactLocation'] as Map?)?['uri'] ?? ''}';
      if (uri.isEmpty || uri.contains('\\') || uri.contains('://')) {
        return 'invalid artifactLocation.uri "$uri" for $ruleId';
      }
      final region = (phys?['region'] as Map?)?.cast<String, Object?>();
      if (region != null) {
        final startLine = region['startLine'];
        if (startLine is! int || startLine < 1) {
          return 'invalid startLine $startLine for $ruleId';
        }
        if (uri.endsWith('.dart') || uri.endsWith('.xml')) {
          hasFileLineLocation = true;
        }
      }
    }
    if (hasFail && !seenLevels.contains('error')) {
      return 'expected at least one SARIF error for fail findings';
    }
    if (hasWarn && !seenLevels.contains('warning')) {
      return 'expected at least one SARIF warning for warn findings';
    }
    if (hasManual && !seenLevels.contains('note')) {
      return 'expected at least one SARIF note for manual findings';
    }
    if (!hasFileLineLocation) {
      return 'expected at least one file:line physicalLocation with startLine';
    }

    for (final badArgs in [
      ['--sarif'],
      ['--sarif', '--no-fail'],
    ]) {
      final bad = await Process.run(
        Platform.resolvedExecutable,
        [
          '$scripts/project_report.dart',
          fixture,
          '--skip-gates',
          '--skip-play',
          '--skip-ios',
          ...badArgs,
        ],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      if (bad.exitCode != 2) {
        return 'expected exit code 2 for $badArgs, got ${bad.exitCode}';
      }
    }

    final actionFile = File('$root/action.yml');
    if (!actionFile.existsSync()) return 'action.yml is missing at repo root';
    final actionText = actionFile.readAsStringSync();
    for (final required in [
      'using: "composite"',
      'dart-lang/setup-dart@',
      'project_report.dart',
      'github/codeql-action/upload-sarif@',
    ]) {
      if (!actionText.contains(required)) {
        return 'action.yml missing required token "$required"';
      }
    }
    return null;
  } finally {
    out.deleteSync(recursive: true);
  }
}
