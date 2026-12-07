part of '../project_report.dart';

// --------------------------------------------------------- production config

void _checkProductionConfig() {
  final configDir = Directory('$_root/config');
  final prod = File('$_root/config/prod.json');
  final template = File('$_root/config/prod.example.json');
  if (!configDir.existsSync()) {
    _add(
      _sConfig,
      'Environment config',
      Level.manual,
      'No config/ folder. Make sure release builds point to the production API over https and contain no secrets.',
    );
    return;
  }
  if (!prod.existsSync()) {
    _add(
      _sConfig,
      'config/prod.json',
      template.existsSync() && !_ci ? Level.fail : Level.warn,
      _ci
          ? 'No production configuration file (expected on CI: it is git-ignored).'
          : 'No production configuration file.',
      template.existsSync()
          ? 'Copy config/prod.example.json to config/prod.json and fill it in (git-ignored).'
          : 'Create config/prod.json and build with --dart-define-from-file=config/prod.json.',
    );
    return;
  }
  Map<String, Object?> json;
  try {
    json = (jsonDecode(prod.readAsStringSync()) as Map).cast<String, Object?>();
  } on FormatException catch (e) {
    _add(
      _sConfig,
      'config/prod.json',
      Level.fail,
      'Invalid JSON: ${e.message}',
    );
    return;
  }
  String str(String k) => '${json[k] ?? ''}'.trim();
  bool placeholder(String v) =>
      v.isEmpty ||
      v.contains('<') ||
      v.contains('yourdomain') ||
      v.contains('example.com');

  final httpValues = json.entries
      .where((e) => '${e.value}'.startsWith('http://'))
      .map((e) => e.key)
      .toList();
  _add(
    _sConfig,
    'HTTPS only',
    httpValues.isEmpty ? Level.pass : Level.fail,
    httpValues.isEmpty
        ? 'No http:// URLs in production config.'
        : 'Plain http:// in: ${httpValues.join(', ')}',
    httpValues.isEmpty ? null : 'Use https:// for every production URL.',
  );
  final placeholders = json.entries
      .where(
        (e) =>
            e.value is String &&
            placeholder('${e.value}') &&
            '${e.value}'.isNotEmpty,
      )
      .map((e) => e.key)
      .toList();
  _add(
    _sConfig,
    'No placeholder values',
    placeholders.isEmpty ? Level.pass : Level.fail,
    placeholders.isEmpty
        ? 'All values filled in.'
        : 'Placeholders left in: ${placeholders.join(', ')}',
    placeholders.isEmpty ? null : 'Fill in the real production values.',
  );
  if (json.containsKey('USE_MOCK_API')) {
    _add(
      _sConfig,
      'Real backend',
      json['USE_MOCK_API'] == false ? Level.pass : Level.fail,
      json['USE_MOCK_API'] == false
          ? 'USE_MOCK_API = false'
          : 'The release would use the fake demo backend.',
      json['USE_MOCK_API'] == false ? null : 'Set "USE_MOCK_API": false.',
    );
  }
  if (json.containsKey('CERT_PINS')) {
    final pins = str('CERT_PINS')
        .split(',')
        .where(
          (p) => RegExp(r'^(sha256/)?[A-Za-z0-9+/]{43}=$').hasMatch(p.trim()),
        )
        .length;
    _add(
      _sConfig,
      'Certificate pins',
      pins >= 2 ? Level.pass : Level.fail,
      '$pins valid pin(s); at least 2 required (current + backup key).',
      pins >= 2 ? null : 'Generate SPKI pins (SECURITY.md).',
    );
  }
  final git = Process.runSync('git', [
    'ls-files',
    'config/prod.json',
  ], workingDirectory: _root);
  if (git.exitCode == 0 && '${git.stdout}'.trim().isNotEmpty) {
    _add(
      _sConfig,
      'config/prod.json not committed',
      Level.warn,
      'Production config is tracked by git.',
      'Keep it out of git if it contains anything private (git rm --cached config/prod.json).',
    );
  }
}

// ------------------------------------------------------------------ leftovers

void _checkLeftovers() {
  final main = _read('lib/main.dart') ?? '';
  final counter =
      main.contains('_incrementCounter') ||
      main.contains('Flutter Demo Home Page');
  if (counter) {
    _add(
      _sLeftovers,
      'Default counter app',
      Level.fail,
      'lib/main.dart is still the `flutter create` counter demo.',
      'Replace it with the real app (or install the starter: scripts/install.dart --starter).',
    );
  }
  final all = _libSources().values.join('\n');
  if (RegExp(r"title:\s*'Flutter Demo'").hasMatch(all)) {
    _add(
      _sLeftovers,
      'App title',
      Level.warn,
      'MaterialApp title is still "Flutter Demo" (shown in the task switcher).',
      'Set the real app name.',
    );
  }
  if (_rootPubspec.contains('description: "A new Flutter project."') ||
      _rootPubspec.contains(
        'Production-ready, security-hardened Flutter starter',
      )) {
    _add(
      _sLeftovers,
      'pubspec description',
      Level.warn,
      'Still the template description.',
      'Describe your app in pubspec.yaml.',
    );
  }
  // Starter template markers.
  if (RegExp(r"appTitle => 'Starter'").hasMatch(all)) {
    _add(
      _sLeftovers,
      'App title (starter)',
      Level.warn,
      'The app is still called "Starter".',
      'Change appTitle in lib/core/l10n/app_localizations.dart.',
    );
  }
  if (all.contains('seed = Color(0xFF3F51B5)')) {
    _add(
      _sLeftovers,
      'Brand color (starter)',
      Level.warn,
      'Still the starter\'s default seed color.',
      'Set AppTheme.seed to the brand color.',
    );
  }
  if (Directory('$_root/lib/features/items').existsSync() &&
      all.contains('FakeItemsRepository')) {
    _add(
      _sLeftovers,
      'Sample "Items" feature (starter)',
      Level.warn,
      'The demo feature from the starter is still in the app.',
      'Replace it with real features (keep: repository + AsyncValueView + tests).',
    );
  }
}

// ---------------------------------------------------------------- code health

void _checkCodeHealth() {
  final todos = <String>[];
  for (final MapEntry(key: path, value: src) in _libSources().entries) {
    final lines = src.split('\n');
    for (var i = 0; i < lines.length; i++) {
      if (RegExp(r'\b(TODO|FIXME|HACK)\b').hasMatch(lines[i])) {
        todos.add('$path:${i + 1}');
      }
    }
  }
  _add(
    _sCode,
    'TODO / FIXME',
    todos.isEmpty ? Level.pass : Level.warn,
    todos.isEmpty ? 'None in lib/.' : '${todos.length}: ${_list(todos)}',
    todos.isEmpty ? null : 'Resolve them or move them to tracked issues.',
  );

  final matSince = _policies.flutter.materialUiStandaloneSince;
  final oldMaterial = _libSources().entries
      .where((e) => e.value.contains('package:flutter/material.dart'))
      .map((e) => e.key)
      .toList();
  if (oldMaterial.isNotEmpty &&
      matSince.length >= 2 &&
      _flutterAtLeast(matSince[0], matSince[1])) {
    _add(
      _sCode,
      'Deprecated Material import',
      Level.warn,
      'package:flutter/material.dart is deprecated since Flutter ${matSince[0]}.${matSince[1]} (${oldMaterial.length} file(s)).',
      'Optional for existing apps: run `flutter pub add material_ui` and `dart fix --apply` when ready (see EXISTING-PROJECTS.md).',
    );
  }

  final options = _read('analysis_options.yaml') ?? '';
  final strict =
      options.contains('strict-casts') ||
      options.contains('very_good_analysis');
  _add(
    _sCode,
    'Strict static analysis',
    strict ? Level.pass : Level.warn,
    strict
        ? 'Strict analyzer settings enabled.'
        : 'Only default lints: many crash-prone patterns (dynamic calls, unawaited futures) go unnoticed.',
    strict
        ? null
        : 'Use templates/starter_app/analysis_options.yaml (strict-casts, unawaited_futures as error...).',
  );

  final testCount = _testSources().length;
  _add(
    _sCode,
    'Tests',
    testCount > 1 ? Level.pass : Level.fail,
    '$testCount test file(s).',
    testCount > 1 ? null : 'Add unit, widget and responsive tests.',
  );

  final git = Process.runSync('git', [
    'ls-files',
    'pubspec.lock',
  ], workingDirectory: _root);
  final isGit = Directory('$_root/.git').existsSync();
  final lockTracked = git.exitCode == 0 && '${git.stdout}'.trim().isNotEmpty;
  if (isGit) {
    _add(
      _sCode,
      'pubspec.lock committed',
      lockTracked ? Level.pass : Level.warn,
      lockTracked
          ? 'Dependency versions are locked.'
          : 'pubspec.lock is not committed: builds are not reproducible.',
      lockTracked ? null : 'Commit pubspec.lock (apps should).',
    );
  }
  final ci =
      Directory('$_root/.github/workflows').existsSync() ||
      File('$_root/codemagic.yaml').existsSync() ||
      File('$_root/bitbucket-pipelines.yml').existsSync() ||
      File('$_root/.gitlab-ci.yml').existsSync();
  _add(
    _sCode,
    'CI pipeline',
    ci ? Level.pass : Level.warn,
    ci
        ? 'CI configuration found.'
        : 'No CI: nothing stops a broken build from shipping.',
    ci ? null : 'Copy templates/starter_app/.github/workflows/ci.yml.',
  );
}

// ------------------------------------------------ non-Flutter mobile projects

Future<void> _runNonFlutterGates() async {
  final r = await Process.run(
    Platform.resolvedExecutable,
    ['$_scriptsDir/check_forbidden.dart', _root],
    stdoutEncoding: const Utf8Codec(allowMalformed: true),
    stderrEncoding: const Utf8Codec(allowMalformed: true),
  );
  final out = '${r.stdout}\n${r.stderr}'.trim();
  final m = RegExp(r'(\d+) blocking, (\d+) warning').firstMatch(out);
  final blocking = int.parse(m?.group(1) ?? '0');
  final warnings = int.parse(m?.group(2) ?? '0');
  final level = r.exitCode != 0
      ? Level.fail
      : (warnings > 0 ? Level.warn : Level.pass);
  final summary = m == null
      ? (r.exitCode == 0 ? 'None found' : 'Some found')
      : [
          if (blocking > 0)
            '$blocking security pattern(s) (http://, secret in code or plain storage)',
          if (warnings > 0) '$warnings warning(s)',
        ].join('; ');
  _gates.add(
    GateResult(
      'Forbidden patterns',
      level,
      summary,
      level == Level.pass ? null : _tail(out, 40),
    ),
  );
  _add(_sGates, 'Forbidden patterns', level, summary);
}

void _checkNonFlutterApp() {
  final files = <String, String>{};
  for (final dir in [
    'src',
    'app',
    if (_profile.iosAppDir != null) _profile.iosAppDir!,
  ]) {
    final d = Directory('$_root/$dir');
    if (!d.existsSync()) continue;
    for (final f in listTree(d, recursive: true).whereType<File>()) {
      final rel = f.path.substring(_root.length + 1).replaceAll(r'\', '/');
      if (rel.contains('/node_modules/') ||
          rel.contains('/Pods/') ||
          rel.contains('/build/')) {
        continue;
      }
      if (!RegExp(r'\.(tsx?|jsx?|kt|java|swift|m)$').hasMatch(rel)) continue;
      files[rel] = f.readAsStringSync();
    }
  }
  final all = files.values.join('\n');
  _hasAccounts = RegExp(
    r'signIn|logIn\(|login\(|signUp|register\(|FirebaseAuth|createUserWithEmailAndPassword|useAuth',
  ).hasMatch(all);
  if (!_hasAccounts) {
    _add(
      _sStore,
      'Account rules',
      Level.pass,
      'No sign-in or sign-up found in the code, so account-deletion and reviewer-login rules were not applied.',
    );
  } else {
    final deletion = RegExp(
      r'deleteAccount|delete_account|deleteUser|removeAccount',
    ).hasMatch(all);
    _add(
      _sStore,
      'In-app account deletion',
      deletion ? Level.pass : Level.fail,
      deletion
          ? 'Account deletion call found in app code.'
          : 'The app has accounts but no in-app account deletion found (required by Google Play and the App Store).',
      deletion
          ? null
          : 'Add in-app account deletion that deletes server data + publish a web deletion URL.',
    );
    _add(
      _sStore,
      'Test account for store review (the app has sign-in)',
      Level.manual,
      'Create a dedicated, non-expiring reviewer account with sample data and no OTP, and enter it in Google Play Console (App access) and App Store Connect (App Review Information).',
    );
  }

  final privacy = RegExp(
    r'privacy[ _-]?(?:policy|notice|url)|privacyPolicy|gizlilik|kvkk|datenschutz',
    caseSensitive: false,
  ).hasMatch(all);
  _add(
    _sStore,
    'Privacy policy link in the app',
    privacy ? Level.pass : Level.warn,
    privacy ? 'Found.' : 'No privacy policy link found inside the app.',
    privacy ? null : 'Add a "Privacy policy" link in settings/profile.',
  );

  // SDK data collection summary across npm / Gradle / CocoaPods.
  final collected = [
    if (_hasAccounts)
      'your own sign-in → e-mail address, user IDs (plus every profile field you store)',
    for (final MapEntry(key: pkg, value: data) in _sdkData.entries)
      if (_profile.matchedPackage(pkg) case final actual?) '$actual → $data',
  ];
  if (collected.isNotEmpty) {
    _add(
      'Store policy',
      'Data your SDKs collect (declare it in both stores)',
      Level.manual,
      'Detected SDKs: ${collected.join('; ')}. '
          'Ensure Google Play Data safety, Apple App Privacy labels and your privacy policy match.',
    );
  }
}
