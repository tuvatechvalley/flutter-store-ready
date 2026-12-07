part of '../app_store_readiness.dart';

// ------------------------------------------------------------------ bundle

void _checkBundle(String? ipaPath) {
  const area = 'Release build';
  File? ipa;
  if (ipaPath != null) {
    ipa = File(_abs(ipaPath));
  } else {
    final dir = Directory('$_root/build/ios/ipa');
    if (dir.existsSync()) {
      ipa = listTree(
        dir,
      ).whereType<File>().where((f) => f.path.endsWith('.ipa')).firstOrNull;
    }
  }
  if (ipa == null || !ipa.existsSync()) {
    _add(
      area,
      'App archive (.ipa)',
      Status.warn,
      Platform.isMacOS
          ? 'Not built yet.'
          : 'Not built. iOS builds need a Mac with Xcode (or a macOS CI runner such as Codemagic, EAS Build or GitHub Actions macos-latest).',
      _profile.isFlutter
          ? 'flutter build ipa --release --obfuscate --split-debug-info=build/symbols-ios --dart-define-from-file=config/prod.json'
          : 'Archive in Xcode (Product > Archive) or build on macOS CI.',
    );
    return;
  }
  final mb = ipa.lengthSync() / (1024 * 1024);
  _add(
    area,
    'App archive (.ipa)',
    Status.pass,
    '${_rel(ipa.path)} (${mb.toStringAsFixed(1)} MB). Upload with Transporter or `xcrun altool`, then test it in TestFlight.',
  );
  if (_profile.isFlutter &&
      !Directory('$_root/build/symbols-ios').existsSync() &&
      !Directory('$_root/build/symbols').existsSync()) {
    _add(
      area,
      'Obfuscation symbols',
      Status.warn,
      'No split-debug-info folder found.',
      'Build with --obfuscate --split-debug-info=build/symbols-ios and keep the symbols privately to decode crash stack traces.',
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
  final leaked = const LineSplitter()
      .convert('${git.stdout}')
      .where(
        (f) =>
            f.endsWith('.p12') ||
            f.endsWith('.p8') ||
            f.endsWith('.mobileprovision') ||
            f.endsWith('.cer') && f.contains('ios'),
      )
      .toList();
  _add(
    area,
    'Certificates / API keys not in git',
    leaked.isEmpty ? Status.pass : Status.fail,
    leaked.isEmpty
        ? 'No signing certificates, provisioning profiles or App Store Connect keys are tracked.'
        : 'Tracked secret files: ${leaked.join(', ')}',
    leaked.isEmpty
        ? null
        : 'git rm --cached <file>, add to .gitignore, and REVOKE the certificate / API key (history keeps it).',
  );
}

// ------------------------------------------------------------------ manual

void _manualChecks({required bool ipad}) {
  const area = 'App Store Connect (manual)';
  void m(String title, String detail) =>
      _add(area, title, Status.manual, detail);
  m(
    'Apple Developer Program',
    'Paid membership (99 USD / year). Companies need a D-U-N-S number; enrollment can take days.',
  );
  m(
    'App record',
    'Register the bundle id and create the app in App Store Connect (name, primary language, SKU). The app name must be unique on the store.',
  );
  m(
    'Build toolchain',
    'Uploads must be built with ${_policy.requiredXcode} or later. ${_policy.nextRequirement}. Apple raises this every spring: check developer.apple.com/news/upcoming-requirements.',
  );
  m(
    'App Privacy ("nutrition labels")',
    'Declare every data type you and your SDKs collect (crash data, analytics, identifiers) and whether it is linked to the user or used for tracking.',
  );
  m(
    'Privacy policy & support URL',
    'Public HTTPS privacy policy URL in App Store Connect and inside the app; a working support URL.',
  );
  m(
    'Account deletion',
    'If users can create an account, they must be able to delete it inside the app (guideline 5.1.1(v)) — not only deactivate it.',
  );
  m(
    'Review information',
    'Contact details and notes explaining anything not obvious (special hardware, region locks, why a permission is needed). If the app has sign-in: a demo account that works (user + password) — a missing or broken one is the most common avoidable rejection.',
  );
  m(
    'Screenshots',
    'iPhone screenshots for the largest display size are required${ipad ? '; the app supports iPad, so iPad screenshots are required too' : ''}. App Store Connect shows the exact sizes it currently accepts. They must show the real app.',
  );
  m(
    'Age rating & content rights',
    'Complete the age-rating questionnaire; confirm you have the rights to third-party content.',
  );
  m(
    'EU trader status',
    'To distribute in the EU, declare trader / non-trader status (Digital Services Act); traders publish contact details.',
  );
  m(
    'TestFlight first',
    'Upload, wait for processing, test the exact build on a real device (fresh install, largest text size, no network) before submitting for review.',
  );
  if (ipad) {
    m(
      'iPad',
      'The app declares iPad support: App Review tests it on iPad. Check every screen there, or make the app iPhone-only.',
    );
  }
}
