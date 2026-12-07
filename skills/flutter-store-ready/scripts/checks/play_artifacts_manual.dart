part of '../play_readiness.dart';

// ------------------------------------------------------------------- 16 KB

void _check16Kb(String gradle) {
  const area = '16 KB page size';
  final andRoot = _profile.androidRoot ?? 'android';
  final settingsPrefix = andRoot == '.' ? '' : '$andRoot/';
  final settings =
      _read('${settingsPrefix}settings.gradle.kts') ??
      _read('${settingsPrefix}settings.gradle') ??
      _read('${settingsPrefix}build.gradle.kts') ??
      _read('${settingsPrefix}build.gradle') ??
      '';
  final agp =
      RegExp(
        r'''com\.android\.application["']?\)?\s*version\s*["']([0-9.]+)''',
      ).firstMatch(settings)?.group(1) ??
      RegExp(
        r'''com\.android\.tools\.build:gradle:([0-9.]+)''',
      ).firstMatch(settings)?.group(1);
  if (agp == null) {
    _add(
      area,
      'Android Gradle Plugin',
      Status.warn,
      'AGP version not found in settings.gradle(.kts) or root build.gradle(.kts).',
    );
  } else {
    final minAgp = _policy.minAgpFor16Kb;
    final ok = _versionAtLeast(agp, minAgp);
    _add(
      area,
      'Android Gradle Plugin',
      ok ? Status.pass : Status.fail,
      'AGP $agp${ok ? '' : ' (needs >= ${minAgp.join('.')} to align native libraries for 16 KB devices)'}.',
      ok ? null : 'Upgrade AGP — required for apps targeting Android 15+.',
    );
  }
  final ndk = RegExp(
    r'ndkVersion\s*=?\s*["\x27](\d+)',
  ).firstMatch(gradle)?.group(1);
  if (ndk != null && (int.tryParse(ndk) ?? 0) < _policy.minNdkFor16Kb) {
    _add(
      area,
      'NDK',
      Status.warn,
      'NDK r$ndk: r${_policy.minNdkFor16Kb}+ builds 16 KB-aligned by default.',
      _profile.isFlutter
          ? 'Use ndkVersion = flutter.ndkVersion.'
          : 'Upgrade NDK to r${_policy.minNdkFor16Kb}+.',
    );
  }
  _add(
    area,
    'Plugin native libraries',
    Status.manual,
    'Every plugin with .so files must be 16 KB aligned.',
    'After uploading, open Play Console > App bundle explorer > "Memory page size" — it must say compliant.',
  );
}

// ------------------------------------------------------------------ bundle

Future<void> _checkBundle(String aabPath) async {
  const area = 'Release bundle';
  final aab = File(_abs(aabPath));
  if (!aab.existsSync()) {
    _add(
      area,
      'App bundle (.aab)',
      Status.warn,
      'Not built yet ($aabPath).',
      _profile.isFlutter
          ? 'flutter build appbundle --release --obfuscate --split-debug-info=build/symbols --dart-define-from-file=config/prod.json'
          : './gradlew bundleRelease',
    );
    return;
  }
  final mb = aab.lengthSync() / (1024 * 1024);
  final built = aab.lastModifiedSync();
  final appMain = '${_profile.androidAppDir ?? 'android/app'}/src/main';
  final newer = [
    for (final dir in ['lib', 'src', appMain])
      if (Directory('$_root/$dir').existsSync())
        ...listTree(
          Directory('$_root/$dir'),
          recursive: true,
        ).whereType<File>().where((f) => f.lastModifiedSync().isAfter(built)),
    for (final manifestFile in ['pubspec.yaml', 'package.json', 'app.json'])
      if (File('$_root/$manifestFile').existsSync() &&
          File('$_root/$manifestFile').lastModifiedSync().isAfter(built))
        File('$_root/$manifestFile'),
  ];
  final day = built.toIso8601String().substring(0, 10);
  _add(
    area,
    'App bundle (.aab)',
    newer.isEmpty ? Status.pass : Status.warn,
    newer.isEmpty
        ? '${_rel(aab.path)} (${mb.toStringAsFixed(1)} MB, built $day).'
        : '${_rel(aab.path)} was built $day; ${newer.length} source file(s) changed since (e.g. ${_rel(newer.first.path)}). It is not the current code.',
    newer.isEmpty
        ? null
        : 'Rebuild before uploading; the checks below (signature) describe the old bundle.',
  );
  final keytool = await _which('keytool');
  if (keytool == null) return;
  final r = await Process.run(keytool, ['-printcert', '-jarfile', aab.path]);
  final out = '${r.stdout}';
  if (out.trim().isEmpty || out.contains('Not a signed jar')) {
    _add(area, 'Bundle signature', Status.fail, 'The bundle is not signed.');
  } else if (out.contains('CN=Android Debug')) {
    _add(
      area,
      'Bundle signature',
      Status.fail,
      'Signed with the DEBUG certificate. Play Console will reject it.',
      'Create android/key.properties and rebuild.',
    );
  } else {
    _add(
      area,
      'Bundle signature',
      Status.pass,
      'Signed with a release (non-debug) certificate.',
    );
  }
  if (_profile.isFlutter && !Directory('$_root/build/symbols').existsSync()) {
    _add(
      area,
      'Obfuscation symbols',
      Status.warn,
      'build/symbols not found.',
      'Build with --obfuscate --split-debug-info=build/symbols and keep the symbols privately to decode crash stack traces.',
    );
  }
}

// ----------------------------------------------------------------- secrets

void _checkSecretsInRepo() {
  const area = 'Secrets';
  final ProcessResult git;
  try {
    git = Process.runSync('git', ['ls-files'], workingDirectory: _root);
  } on ProcessException {
    return;
  }
  if (git.exitCode != 0) {
    _add(
      area,
      'Tracked secrets',
      Status.warn,
      'Not a git repository; could not check tracked files.',
    );
    return;
  }
  final tracked = const LineSplitter().convert('${git.stdout}');
  final leaked = tracked
      .where(
        (f) =>
            f.endsWith('key.properties') ||
            f.endsWith('keystore.properties') ||
            f.endsWith(_signingProps) ||
            f.endsWith('.jks') ||
            f.endsWith('.keystore') ||
            f.endsWith('.p12') ||
            f.endsWith('.pem') ||
            f.endsWith('google-services.json.secret') ||
            RegExp(r'(^|/)\.env(\.|$)').hasMatch(f) &&
                !f.endsWith('.env.example') ||
            f.endsWith('.local.json') ||
            f == 'config/prod.json',
      )
      .toList();
  _add(
    area,
    'Keystore / $_signingProps not in git',
    leaked.isEmpty ? Status.pass : Status.fail,
    leaked.isEmpty
        ? 'No signing secrets are tracked.'
        : 'Tracked secret files: ${leaked.join(', ')}',
    leaked.isEmpty
        ? null
        : 'git rm --cached <file>, add to .gitignore, and ROTATE the key/passwords (history keeps them).',
  );
  final andRoot = _profile.androidRoot ?? 'android';
  final prefix = andRoot == '.' ? '' : '$andRoot/';
  final notIgnored = [
    for (final path in ['$prefix$_signingProps', '${prefix}upload.jks'])
      if (Process.runSync('git', [
            'check-ignore',
            '-q',
            path,
          ], workingDirectory: _root).exitCode !=
          0)
        path,
  ];
  if (notIgnored.isNotEmpty) {
    _add(
      area,
      '.gitignore',
      Status.warn,
      'Not git-ignored: ${notIgnored.join(', ')} (a keystore placed there would be committed by `git add .`).',
      'Run `harden_platforms.dart` from the flutter-store-ready skill (`tool/flutter_store_ready/` once installed).',
    );
  }
}

// ------------------------------------------------------------------ manual

void _manualChecks(String manifest) {
  const area = 'Play Console (manual)';
  void m(String title, String detail) =>
      _add(area, title, Status.manual, detail);
  m(
    'Play App Signing',
    'Enrolled (default for new apps). Upload key ≠ app signing key; keep the upload key backed up.',
  );
  m(
    'Privacy policy',
    'Public HTTPS URL in Store listing and inside the app (Settings/About).',
  );
  m(
    'Data safety form',
    'Declare every data type collected by you AND SDKs (e.g. Sentry crash data, device ids).',
  );
  m(
    'Account deletion',
    'If users can create accounts: in-app deletion path + public web deletion URL in the Data safety form.',
  );
  m(
    'Content rating & target audience',
    'Complete the questionnaire; children in audience triggers the Families policy.',
  );
  m('Ads declaration', 'Declare whether the app contains ads.');
  m(
    'Closed testing (new personal accounts)',
    'Personal accounts created after ${_policy.closedTestingSince}: closed test with >= ${_policy.closedTestingMinTesters} testers opted in for ${_policy.closedTestingMinDays} continuous days before production access.',
  );
  m(
    'Store listing assets',
    '512x512 icon, 1024x500 feature graphic, >= 2 phone screenshots (+ 7"/10" tablet screenshots for tablet visibility).',
  );
  m(
    'Pre-launch report',
    'Upload to internal testing first; fix crashes/accessibility/security issues it reports.',
  );
}
