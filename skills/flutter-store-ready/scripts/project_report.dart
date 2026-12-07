// Production-readiness report for mobile apps (full code + platform audit for
// Flutter workspaces; automated platform + policy + secret audits for Expo,
// React Native, Native Android and Native iOS): "what is done, what is
// missing".
//
//   dart run <skill>/scripts/project_report.dart [project_dir]
//        [--out <dir>] [--sarif <path>] [--sarif-path-prefix <rel>]
//        [--skip-gates] [--gates-passed] [--skip-play] [--skip-ios]
//        [--no-fail] [--last-version-code <n>] [--last-build-number <n>]
//        [--today YYYY-MM-DD]
//        [--ci]   signing material and config/prod.json cannot exist on CI:
//                 their absence is a warning instead of a blocker
//
// Writes:
//   <out>/PROJECT_REPORT.md   (default out: <project>/build/reports/flutter-store-ready)
//   <out>/findings.json       (machine-readable, same items)
//
// Exit code 1 when anything is blocking (unless --no-fail).
// Only dart:convert and dart:io: runs on Windows, macOS and Linux without `pub get`.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'dart_scanner.dart';
import 'project_detector.dart';
import 'sarif_export.dart';
import 'store_policies.dart';

part 'checks/project_config_health.dart';
part 'checks/project_errors.dart';
part 'checks/project_store.dart';
part 'checks/project_ui_security.dart';

enum Level { pass, warn, fail, manual }

final class Item {
  Item(this.section, this.title, this.level, this.detail, [this.fix]);

  final String section;
  final String title;
  final Level level;
  final String detail;
  final String? fix;

  Map<String, Object?> toJson() => {
    'section': section,
    'title': title,
    'level': level.name,
    'detail': detail,
    'fix': fix,
  };
}

final class GateResult {
  GateResult(this.name, this.level, this.summary, [this.output]);

  final String name;
  final Level level;
  final String summary;
  final String? output;
}

final _items = <Item>[];
final _gates = <GateResult>[];

void _add(
  String section,
  String title,
  Level level,
  String detail, [
  String? fix,
]) => _items.add(Item(section, title, level, detail, fix));

late final String _root;
late final String _scriptsDir;
late final ProjectProfile _profile;
late final StorePolicies _policies;
late final String _pubspec;
late final String _rootPubspec;
bool _ci = false;

/// Set by [_checkStoreRequirements]: account rules (deletion, reviewer
/// login, legal text) only apply to apps that have sign-in.
bool _hasAccounts = false;

const _sGates = 'Quality gates';
const _sErrors = 'Error handling';
const _sSecurity = 'Security';
const _sUi = 'Responsive & large text';
const _sStore = 'Store requirements';
const _sConfig = 'Production config';
const _sLeftovers = 'Template leftovers';
const _sCode = 'Code health';

Future<void> main(List<String> args) async {
  String? opt(String name) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  final valueFlags = {
    '--out',
    '--sarif',
    '--sarif-path-prefix',
    '--last-version-code',
    '--last-build-number',
    '--today',
  };
  final positional = <String>[];
  for (var i = 0; i < args.length; i++) {
    if (valueFlags.contains(args[i])) {
      i++;
    } else if (!args[i].startsWith('--')) {
      positional.add(args[i]);
    }
  }
  final hasTodayFlag = args.contains('--today');
  final todayArg = opt('--today');
  if (hasTodayFlag &&
      (todayArg == null ||
          todayArg.startsWith('--') ||
          StorePolicies.parseIsoDate(todayArg) == null)) {
    stderr.writeln(
      'Invalid --today date "${todayArg ?? ''}": expected YYYY-MM-DD.',
    );
    exitCode = 2;
    return;
  }
  final hasSarifFlag = args.contains('--sarif');
  final sarifArg = opt('--sarif');
  if (hasSarifFlag &&
      (sarifArg == null ||
          sarifArg.trim().isEmpty ||
          sarifArg.startsWith('--') ||
          Directory(sarifArg).existsSync())) {
    stderr.writeln(
      'Invalid --sarif path "${sarifArg ?? ''}": expected a non-empty file path (not a directory).',
    );
    exitCode = 2;
    return;
  }
  final hasSarifPrefixFlag = args.contains('--sarif-path-prefix');
  final sarifPrefixArg = opt('--sarif-path-prefix');
  if (hasSarifPrefixFlag &&
      (sarifPrefixArg == null ||
          sarifPrefixArg.trim().isEmpty ||
          sarifPrefixArg.startsWith('--'))) {
    stderr.writeln(
      'Invalid --sarif-path-prefix value "${sarifPrefixArg ?? ''}": expected a relative path prefix.',
    );
    exitCode = 2;
    return;
  }
  final today = StorePolicies.resolveToday(todayArg);
  final resolvedTodayArg = StorePolicies.formatIsoDate(today);

  _root = Directory(
    positional.isEmpty ? Directory.current.path : positional.first,
  ).resolveSymbolicLinksSync();
  _scriptsDir = File.fromUri(Platform.script).parent.path;
  _policies = StorePolicies.load(_scriptsDir);
  _profile = ProjectProfile.detect(_root);

  if (_profile.kind == ProjectKind.unknown) {
    stderr.writeln(
      'No mobile project (pubspec.yaml, app.json, package.json, Android or Xcode project) found in $_root.',
    );
    exitCode = 2;
    return;
  }

  final pubspecFile = File('$_root/pubspec.yaml');
  _rootPubspec = pubspecFile.existsSync() ? pubspecFile.readAsStringSync() : '';
  _pubspec = _profile.pubspec;
  final outDir = opt('--out') ?? '$_root/build/reports/flutter-store-ready';
  _ci = args.contains('--ci');

  if (_profile.isFlutter) {
    if (args.contains('--gates-passed')) {
      for (final name in [
        'Formatting',
        'Static analysis',
        'Forbidden patterns',
        'Tests',
      ]) {
        _gates.add(GateResult(name, Level.pass, 'Passed (verify.dart)'));
        _add(_sGates, name, Level.pass, 'Passed (verify.dart)');
      }
    } else if (!args.contains('--skip-gates')) {
      await _runGates();
    }

    _checkErrorHandling();
    _checkUserFacingErrors();
    _checkSecurity();
    _checkResponsive();
    _checkStoreRequirements();
    _checkStorePolicies();
    _checkNavigationAndPermissions();
    _checkProductionConfig();
    _checkLeftovers();
    _checkCodeHealth();
  } else {
    if (!args.contains('--skip-gates')) {
      await _runNonFlutterGates();
    }
    _checkNonFlutterApp();
  }

  _checkPolicyFreshness(today);

  if (!args.contains('--skip-play')) {
    await _runPlayAudit(outDir, opt('--last-version-code'));
  }
  if (!args.contains('--skip-ios')) {
    await _runAppStoreAudit(
      outDir,
      opt('--last-build-number'),
      resolvedTodayArg,
    );
  }

  _write(
    outDir,
    args.contains('--no-fail'),
    sarifPath: sarifArg,
    sarifPathPrefix: sarifPrefixArg,
  );
}

// --------------------------------------------------------------------- gates

Future<void> _runGates() async {
  final flutter = _which('flutter');
  final dart = Platform.resolvedExecutable;

  Future<void> gate(
    String name,
    String exe,
    List<String> args, {
    // Turns a failure into a different result (e.g. errors only in a
    // vendored package). Returns null to keep the normal failure.
    (Level, String)? Function(String out)? onFailure,
    String Function(String out, bool ok)? summarize,
    // Level for a failing exit code (style gates only warn).
    Level failLevel = Level.fail,
    // Overrides the level from the output (e.g. warnings with exit code 0).
    Level? Function(String out, bool ok)? levelOf,
  }) async {
    final r = await Process.run(
      exe,
      args,
      workingDirectory: _root,
      runInShell: Platform.isWindows,
      // Dart and Flutter tools write UTF-8; the default (system code page)
      // garbles non-ASCII source lines on Windows.
      stdoutEncoding: const Utf8Codec(allowMalformed: true),
      stderrEncoding: const Utf8Codec(allowMalformed: true),
    );
    final out = '${r.stdout}\n${r.stderr}'.trim();
    final ok = r.exitCode == 0;
    final override = ok ? null : onFailure?.call(out);
    final level =
        override?.$1 ?? levelOf?.call(out, ok) ?? (ok ? Level.pass : failLevel);
    _gates.add(
      GateResult(
        name,
        level,
        override?.$2 ??
            summarize?.call(out, ok) ??
            (ok ? 'Passed' : 'Failed (exit code ${r.exitCode})'),
        level == Level.pass ? null : _tail(out, 40),
      ),
    );
  }

  final dirs = [
    'lib',
    'test',
  ].where((d) => Directory('$_root/$d').existsSync());
  await gate(
    'Formatting',
    dart,
    ['format', '--output=none', '--set-exit-if-changed', ...dirs],
    // Style, not a release risk: listed as a recommendation.
    failLevel: Level.warn,
    summarize: (out, ok) {
      if (ok) return 'All files formatted';
      final n = RegExp(r'\((\d+) changed\)').firstMatch(out)?.group(1);
      return '${n ?? 'Some'} file(s) do not follow `dart format`: run `dart format .`';
    },
  );

  if (flutter == null) {
    _gates
      ..add(
        GateResult(
          'Static analysis',
          Level.warn,
          '`flutter` not in PATH, skipped',
        ),
      )
      ..add(GateResult('Tests', Level.warn, '`flutter` not in PATH, skipped'));
  } else {
    await gate(
      'Static analysis',
      flutter,
      ['analyze', '--no-fatal-infos'],
      onFailure: _analyzerErrorsOnlyInNestedPackages,
      summarize: (out, ok) {
        if (ok) return 'No errors or warnings';
        final n = RegExp(r'(\d+) issues? found').firstMatch(out)?.group(1);
        return n == null ? 'Failed' : '$n issue(s) found';
      },
    );
  }

  await gate(
    'Forbidden patterns',
    dart,
    ['$_scriptsDir/check_forbidden.dart', _root],
    // Exit code 1 only for security patterns; print / debugPrint / empty
    // catch are reported as warnings with exit code 0.
    levelOf: (out, ok) {
      if (!ok) return Level.fail;
      return RegExp(r'\b[1-9]\d* warning').hasMatch(out) ? Level.warn : null;
    },
    summarize: (out, ok) {
      final m = RegExp(r'(\d+) blocking, (\d+) warning').firstMatch(out);
      if (m == null) return ok ? 'None found' : 'Some found';
      final blocking = int.parse(m.group(1)!);
      final warnings = int.parse(m.group(2)!);
      return [
        if (blocking > 0)
          '$blocking security pattern(s) (disabled TLS check, http://, secret in code)',
        if (warnings > 0) '$warnings print / debugPrint / empty catch',
      ].join('; ');
    },
  );

  if (flutter != null) {
    if (!Directory('$_root/test').existsSync()) {
      _gates.add(GateResult('Tests', Level.fail, 'No test/ folder'));
    } else {
      await gate(
        'Tests',
        flutter,
        ['test'],
        summarize: (out, ok) {
          final m = RegExp(
            r'\+(\d+)(?: ~(\d+))?(?: -(\d+))?:',
          ).allMatches(out).toList();
          if (m.isEmpty) return ok ? 'Passed' : 'Failed';
          final last = m.last;
          return '${last.group(1)} passed'
              '${last.group(3) != null ? ', ${last.group(3)} FAILED' : ''}'
              '${last.group(2) != null ? ', ${last.group(2)} skipped' : ''}';
        },
      );
    }
  }

  for (final g in _gates) {
    _add(
      _sGates,
      g.name,
      g.level,
      g.summary,
      g.level == Level.fail || g.output != null
          ? 'See "Quality gates" output below.'
          : null,
    );
  }
}

/// When every analyzer error or warning is inside a nested package (a
/// folder with its own pubspec.yaml, such as a vendored `third_party/hive`),
/// the app itself is fine: report a warning that says where they are.
(Level, String)? _analyzerErrorsOnlyInNestedPackages(String out) {
  final files = [
    for (final m in RegExp(
      r'^\s*(?:error|warning) - .* - ([^:\s]+\.dart):\d+:\d+',
      multiLine: true,
    ).allMatches(out))
      m.group(1)!.replaceAll(r'\', '/'),
  ];
  if (files.isEmpty) return null;
  String? nestedRoot(String file) {
    final parts = file.split('/');
    for (var i = parts.length - 1; i > 0; i--) {
      final dir = parts.sublist(0, i).join('/');
      if (File('$_root/$dir/pubspec.yaml').existsSync()) return dir;
    }
    return null;
  }

  final roots = files.map(nestedRoot).toSet();
  if (roots.contains(null)) return null; // at least one error is in the app
  return (
    Level.warn,
    '${files.length} error(s), all inside nested package(s) ${roots.join(', ')} — none in the app. '
        '`flutter analyze` still fails for anyone who runs it: exclude the folder in analysis_options.yaml '
        '(analyzer: exclude: [${roots.map((r) => '"$r/**"').join(', ')}]).',
  );
}

// ----------------------------------------------------------------- play audit

Future<void> _runPlayAudit(String outDir, String? lastVersionCode) async {
  if (!_profile.isFlutter && !_profile.hasAndroid) {
    _add(
      'Google Play',
      'Android project',
      Level.manual,
      'No Android target in this ${_profile.kind.label} project: the Google Play audit was skipped.',
    );
    return;
  }
  final hasAndroid = _profile.hasAndroid;
  final jsonPath = '$outDir/play_readiness.json';
  final r = await Process.run(Platform.resolvedExecutable, [
    '$_scriptsDir/play_readiness.dart',
    _root,
    '--no-fail',
    '--json',
    jsonPath,
    '--report',
    '$outDir/PLAY_READINESS.md',
    if (!hasAndroid) '--manual-only',
    if (_ci) '--ci',
    if (lastVersionCode != null) ...['--last-version-code', lastVersionCode],
  ]);
  final file = File(jsonPath);
  if (r.exitCode != 0 || !file.existsSync()) {
    _add(
      'Google Play',
      'Play audit',
      Level.fail,
      'The Google Play audit could not run, so nothing about Android release was checked: ${_tail('${r.stderr}', 3)}',
      'Run `dart run <skill>/scripts/play_readiness.dart .` and fix the error.',
    );
    return;
  }
  if (!hasAndroid) {
    _add(
      'Google Play',
      'Android project',
      Level.fail,
      'android/ does not exist.',
      'Run `flutter create --platforms=android,ios .`, then `harden_platforms.dart` from the flutter-store-ready skill.',
    );
  }
  final list = (jsonDecode(file.readAsStringSync()) as List)
      .cast<Map<String, Object?>>();
  for (final c in list) {
    if (!_hasAccounts && c['title'] == 'Account deletion') continue;
    if (c['title'] == 'Store policy freshness') continue;
    _add(
      'Google Play · ${c['area']}',
      c['title']! as String,
      Level.values.byName(c['status']! as String),
      c['detail']! as String,
      c['fix'] as String?,
    );
  }
}

void _checkPolicyFreshness(DateTime today) {
  if (!_policies.isStale(today)) return;
  final age = _policies.ageInDays(today);
  final detail = age == null
      ? 'Invalid checkedDate "${_policies.checkedDate}" in store_policies.json: cannot verify whether store deadlines are still current.'
      : 'Store policy dates in store_policies.json were last verified on ${_policies.checkedDate} ($age days ago; older than ${StorePolicies.staleAfterDays} days). Annual Google Play and App Store SDK deadlines may have changed.';
  _add(
    _sStore,
    'Store policy freshness',
    Level.warn,
    detail,
    'Update the flutter-store-ready skill or refresh scripts/store_policies.json against developer.apple.com/news/upcoming-requirements and developer.android.com/google/play/requirements/target-sdk.',
  );
}

// ------------------------------------------------------------ app store audit

Future<void> _runAppStoreAudit(
  String outDir,
  String? lastBuildNumber,
  String? todayArg,
) async {
  const section = 'App Store';
  if (!_profile.hasIos && !Directory('$_root/ios').existsSync()) {
    _add(
      section,
      'iOS project',
      Level.manual,
      'No iOS target: the App Store audit was skipped.${_profile.isFlutter ? ' Run `flutter create --platforms=ios .` if the app should ship on iPhone.' : ''}',
    );
    return;
  }
  final jsonPath = '$outDir/app_store_readiness.json';
  final r = await Process.run(Platform.resolvedExecutable, [
    '$_scriptsDir/app_store_readiness.dart',
    _root,
    '--no-fail',
    '--json',
    jsonPath,
    '--report',
    '$outDir/APP_STORE_READINESS.md',
    if (_ci) '--ci',
    if (lastBuildNumber != null) ...['--last-build-number', lastBuildNumber],
    if (todayArg != null) ...['--today', todayArg],
  ]);
  final file = File(jsonPath);
  if (r.exitCode != 0 || !file.existsSync()) {
    _add(
      section,
      'App Store audit',
      Level.fail,
      'The App Store audit could not run, so nothing about iOS was checked: ${_tail('${r.stderr}', 3)}',
      'Run `dart run <skill>/scripts/app_store_readiness.dart .` and fix the error.',
    );
    return;
  }
  final list = (jsonDecode(file.readAsStringSync()) as List)
      .cast<Map<String, Object?>>();
  for (final c in list) {
    if (!_hasAccounts && c['title'] == 'Account deletion') continue;
    if (c['title'] == 'Store policy freshness') continue;
    _add(
      '$section · ${c['area']}',
      c['title']! as String,
      Level.values.byName(c['status']! as String),
      c['detail']! as String,
      c['fix'] as String?,
    );
  }
}

// --------------------------------------------------------------------- report

void _write(
  String outDir,
  bool noFail, {
  String? sarifPath,
  String? sarifPathPrefix,
}) {
  int count(Level l) => _items.where((i) => i.level == l).length;
  final fails = count(Level.fail);
  final warns = count(Level.warn);
  final verdict = fails > 0
      ? '❌ NOT READY — $fails blocking item(s) must be fixed before release.'
      : warns > 0
      ? '⚠️ ALMOST READY — no blockers, $warns recommendation(s) left.'
      : '✅ READY — finish the manual store tasks listed below.';
  final name = _profile.name;
  String clean(String? s) => (s ?? '').replaceAll('\n', ' ');

  final b = StringBuffer()
    ..writeln(
      '# Production readiness report — `$name`${_profile.isFlutter ? '' : ' (${_profile.kind.label})'}',
    )
    ..writeln()
    ..writeln(
      'Generated: ${DateTime.now().toIso8601String().substring(0, 16).replaceAll('T', ' ')} · by the flutter-store-ready skill',
    )
    ..writeln()
    ..writeln('## $verdict')
    ..writeln()
    ..writeln(
      '| ❌ Missing (blocking) | ⚠️ Recommended | 📝 Your manual tasks | ✅ Done |',
    )
    ..writeln('|:-:|:-:|:-:|:-:|')
    ..writeln(
      '| **$fails** | **$warns** | **${count(Level.manual)}** | **${count(Level.pass)}** |',
    )
    ..writeln();

  void list(String heading, Level level) {
    final items = _items.where((i) => i.level == level).toList();
    b.writeln('## $heading\n');
    if (items.isEmpty) {
      b.writeln('_Nothing here._\n');
      return;
    }
    for (final (n, i) in items.indexed) {
      b
        ..writeln('${n + 1}. **${i.title}** _(${i.section})_  ')
        ..writeln('   ${clean(i.detail)}');
      if (i.fix != null) b.writeln('   → **Fix:** ${clean(i.fix)}');
    }
    b.writeln();
  }

  list('❌ Missing — must fix before release', Level.fail);
  list('⚠️ Recommended', Level.warn);
  list('📝 Your manual tasks (outside the code)', Level.manual);

  b.writeln('## ✅ Done\n');
  final done = _items.where((i) => i.level == Level.pass).toList();
  if (done.isEmpty) {
    b.writeln('_Nothing yet._');
  }
  for (final i in done) {
    b.writeln('- **${i.title}** _(${i.section})_ — ${clean(i.detail)}');
  }
  b.writeln();

  if (_gates.isNotEmpty) {
    b
      ..writeln('## Quality gates\n')
      ..writeln('| Gate | Result | Summary |')
      ..writeln('|---|---|---|');
    for (final g in _gates) {
      b.writeln('| ${g.name} | ${_label(g.level)} | ${g.summary} |');
    }
    for (final g in _gates.where((g) => g.output != null)) {
      b
        ..writeln(
          '\n<details><summary>${g.name} output (last lines)</summary>\n',
        )
        ..writeln('```')
        ..writeln(g.output)
        ..writeln('```\n</details>');
    }
    b.writeln();
  } else {
    b.writeln('> Quality gates skipped (`--skip-gates`).\n');
  }
  b.writeln(
    '---\nStore details (same folder): `PLAY_READINESS.md` (Google Play), '
    '`APP_STORE_READINESS.md` (App Store).',
  );

  Directory(outDir).createSync(recursive: true);
  final report = File('$outDir/PROJECT_REPORT.md')
    ..writeAsStringSync(b.toString());
  final serializedItems = [for (final i in _items) i.toJson()];
  File('$outDir/findings.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      'project': name,
      'projectKind': _profile.kind.name,
      'verdict': fails > 0
          ? 'not_ready'
          : (warns > 0 ? 'almost_ready' : 'ready'),
      'counts': {for (final l in Level.values) l.name: count(l)},
      'items': serializedItems,
    }),
  );
  File? sarifFile;
  if (sarifPath != null) {
    sarifFile = writeSarifReport(
      serializedItems,
      sarifPath,
      projectRoot: _root,
      pathPrefix: sarifPathPrefix,
    );
  }

  print('\n$verdict');
  for (final i in _items.where((i) => i.level == Level.fail)) {
    print('  MISSING  ${i.title} (${i.section}): ${clean(i.detail)}');
  }
  print('\nReport: ${report.path}');
  if (sarifFile != null) {
    print('SARIF:  ${sarifFile.path}');
  }
  if (fails > 0 && !noFail) exitCode = 1;
}

String _label(Level l) => switch (l) {
  Level.pass => '✅ Pass',
  Level.warn => '⚠️ Warning',
  Level.fail => '❌ Fail',
  Level.manual => '📝 Manual',
};

// ---------------------------------------------------------------------- utils

Map<String, String>? _libCache;
Map<String, String> _libSources() =>
    _libCache ??= collectWorkspaceDartFiles(_root, 'lib');

Map<String, DartSource>? _parsedLibCache;
Map<String, DartSource> _parsedLib() => _parsedLibCache ??= {
  for (final MapEntry(:key, :value) in _libSources().entries)
    key: DartSource.parse(value),
};

ProjectSemantics? _semanticsCache;
ProjectSemantics _semantics() =>
    _semanticsCache ??= ProjectSemantics.analyze(_parsedLib());

String _allCodeOnly() => _parsedLib().values.map((p) => p.codeOnly).join('\n');

Map<String, String>? _testCache;
Map<String, String> _testSources() =>
    _testCache ??= collectWorkspaceDartFiles(_root, 'test');

/// False when the installed Flutter is older or its version is unknown.
bool _flutterAtLeast(int major, int minor) {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null) return false;
  final file = File('$root/bin/cache/flutter.version.json');
  if (!file.existsSync()) return false;
  final v = RegExp(
    r'"frameworkVersion":\s*"(\d+)\.(\d+)',
  ).firstMatch(file.readAsStringSync());
  if (v == null) return false;
  final a = int.parse(v.group(1)!);
  final b = int.parse(v.group(2)!);
  return a > major || (a == major && b >= minor);
}

String? _read(String rel) {
  final f = File('$_root/$rel');
  return f.existsSync() ? f.readAsStringSync() : null;
}

String _list(List<String> items, [int max = 8]) =>
    items.take(max).join(', ') +
    (items.length > max ? ' … (+${items.length - max})' : '');

String? _which(String cmd) {
  final r = Process.runSync(Platform.isWindows ? 'where' : 'which', [cmd]);
  if (r.exitCode != 0) return null;
  final p = '${r.stdout}'.trim().split(RegExp(r'\r?\n')).first.trim();
  return p.isEmpty ? null : p;
}

String _tail(String text, int lines) {
  final all = const LineSplitter().convert(text);
  return all.skip(all.length > lines ? all.length - lines : 0).join('\n');
}
