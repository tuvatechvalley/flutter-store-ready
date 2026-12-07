part of '../app_store_readiness.dart';

// ------------------------------------------------------------ Expo managed

void _checkExpoIos(int? lastBuild, {required bool ipad}) {
  final ios = _profile.expoIos ?? const <String, Object?>{};
  final infoPlist = ios['infoPlist'] is Map
      ? (ios['infoPlist']! as Map).cast<String, Object?>()
      : const <String, Object?>{};
  final config = ios['config'] is Map
      ? (ios['config']! as Map).cast<String, Object?>()
      : const <String, Object?>{};
  final eas = _readJsonMap('$_root/eas.json');
  final hasEasProd =
      eas['build'] is Map && (eas['build']! as Map).containsKey('production');

  final bundleId = '${ios['bundleIdentifier'] ?? ''}'.trim();
  if (bundleId.isEmpty) {
    _add(
      'App identity',
      'Bundle identifier',
      Status.fail,
      '`expo.ios.bundleIdentifier` is missing in app.json.',
      'Set a permanent reverse-domain id in app.json -> expo.ios.bundleIdentifier.',
    );
  } else if (bundleId.startsWith('com.example') ||
      bundleId.startsWith('com.anonymous')) {
    _add(
      'App identity',
      'Bundle identifier',
      Status.fail,
      '"$bundleId" — placeholder bundle ids cannot be registered and can never be changed after the first upload.',
      'Set a permanent reverse-domain id you own in app.json -> expo.ios.bundleIdentifier.',
    );
  } else {
    _add(
      'App identity',
      'Bundle identifier',
      Status.pass,
      '"$bundleId" (from app.json).',
    );
  }

  final appName = '${_profile.expoConfig['name'] ?? ''}'.trim();
  if (RegExp(
    r'\b(beta|demo|test|dev|staging)\b',
    caseSensitive: false,
  ).hasMatch(appName)) {
    _add(
      'App identity',
      'App name is a release name',
      Status.warn,
      '"$appName" contains a word that marks an unfinished build. App Review rejects "beta" / "demo" / "test" apps (guideline 2.2).',
      'Use the final name in app.json -> expo.name.',
    );
  }

  final ver = '${_profile.expoConfig['version'] ?? ''}'.trim();
  final buildStr = '${ios['buildNumber'] ?? ''}'.trim();
  final build = int.tryParse(buildStr);
  if (ver.isEmpty || !RegExp(r'^[0-9]+(?:\.[0-9]+){0,2}$').hasMatch(ver)) {
    _add(
      'App identity',
      'Version',
      Status.fail,
      'app.json `expo.version` is missing or invalid ("$ver"; App Store allows at most three numeric parts).',
    );
  } else if (build == null || build < 1) {
    // Expo falls back to build "1" when ios.buildNumber is missing: the first
    // upload works, the second one is rejected for reusing the build number.
    _add(
      'App identity',
      'Build number',
      Status.warn,
      'No numeric `expo.ios.buildNumber` in app.json: Expo uses "1", so only the first upload of a version is accepted${hasEasProd ? ', unless remote autoIncrement is enabled in eas.json' : ''}.',
      'Set `expo.ios.buildNumber` and raise it for every upload, or enable `"autoIncrement": true` with `"appVersionSource": "remote"` in eas.json.',
    );
  } else if (lastBuild != null && build <= lastBuild) {
    _add(
      'App identity',
      'Build number',
      Status.fail,
      'Build $build is not greater than the last upload ($lastBuild).',
      'Bump `expo.ios.buildNumber` in app.json.',
    );
  } else {
    _add(
      'App identity',
      'Build number',
      lastBuild == null ? Status.warn : Status.pass,
      'Version $ver, build $build.',
    );
  }

  // Icon alpha check if icon path is configured.
  final iconRel = '${ios['icon'] ?? _profile.expoConfig['icon'] ?? ''}'.trim();
  if (iconRel.isNotEmpty && File('$_root/$iconRel').existsSync()) {
    final iconFile = File('$_root/$iconRel');
    if (_pngHasAlpha(iconFile)) {
      _add(
        'App identity',
        'App icon (1024 px)',
        Status.fail,
        'The iOS icon ($iconRel) has an alpha channel. App Store Connect rejects transparent icons.',
        'Export the 1024x1024 icon as an opaque PNG without transparency.',
      );
    } else {
      _add('App identity', 'App icon (1024 px)', Status.pass, 'Opaque icon.');
    }
  }

  _add(
    'Signing',
    'EAS / Apple credentials',
    hasEasProd ? Status.pass : (_ci ? Status.warn : Status.manual),
    hasEasProd
        ? 'eas.json defines a production profile (EAS manages signing certificates and provisioning profiles).'
        : 'Managed Expo project with no eas.json production profile.',
    hasEasProd
        ? null
        : 'Configure `eas.json` and Apple Developer credentials (`eas credentials`).',
  );

  // ATS & Export compliance from expo.ios.infoPlist / expo.ios.config
  final ats = infoPlist['NSAppTransportSecurity'];
  final arbitrary = ats is Map && ats['NSAllowsArbitraryLoads'] == true;
  _add(
    'Network & export compliance',
    'App Transport Security',
    arbitrary ? Status.fail : Status.pass,
    arbitrary
        ? 'NSAllowsArbitraryLoads = true in expo.ios.infoPlist allows plain HTTP everywhere.'
        : 'HTTPS only.',
    arbitrary ? 'Remove NSAllowsArbitraryLoads from expo.ios.infoPlist.' : null,
  );

  final hasExportCompliance =
      config.containsKey('usesNonExemptEncryption') ||
      infoPlist.containsKey('ITSAppUsesNonExemptEncryption');
  _add(
    'Network & export compliance',
    'Export compliance key',
    hasExportCompliance ? Status.pass : Status.warn,
    hasExportCompliance
        ? 'Export compliance key is set in app.json.'
        : 'Missing `expo.ios.config.usesNonExemptEncryption` (or `ITSAppUsesNonExemptEncryption`): App Store Connect asks on every upload.',
    hasExportCompliance
        ? null
        : 'Set `expo.ios.config.usesNonExemptEncryption: false` in app.json when the app only uses HTTPS and OS crypto (decide this legal declaration yourself).',
  );

  // Build synthetic plist XML from expo.ios.infoPlist + plugin permission props
  // so _checkPermissionTexts and _checkPrivacy reuse the exact same rules.
  final syntheticPlist = _syntheticPlistFromExpo(infoPlist);
  _checkPermissionTexts(syntheticPlist);

  final hasPrivacyManifest = ios['privacyManifests'] is Map;
  _add(
    'Privacy',
    'Privacy manifest',
    hasPrivacyManifest ? Status.pass : Status.warn,
    hasPrivacyManifest
        ? '`expo.ios.privacyManifests` is configured in app.json.'
        : 'No `expo.ios.privacyManifests` in app.json. Required when your app or SDKs use required-reason APIs or collect data.',
    hasPrivacyManifest
        ? null
        : 'Declare `expo.ios.privacyManifests` (NSPrivacyAccessedAPITypes / NSPrivacyCollectedDataTypes) in app.json.',
  );
  _checkTrackingAndAds(syntheticPlist);

  final entitlementsMap = ios['entitlements'] is Map
      ? (ios['entitlements']! as Map).cast<String, Object?>()
      : const <String, Object?>{};
  final usesAppleSignIn =
      ios['usesAppleSignIn'] == true ||
      entitlementsMap.containsKey('com.apple.developer.applesignin');
  final syntheticEntitlements = [
    if (usesAppleSignIn) 'com.apple.developer.applesignin',
    if (entitlementsMap.containsKey('aps-environment') ||
        _profile.hasPackage('firebase_messaging'))
      'aps-environment',
  ].join('\n');
  _checkCapabilities(syntheticPlist, syntheticEntitlements);
}

String _syntheticPlistFromExpo(Map<String, Object?> infoPlist) {
  final merged = <String, String>{};
  for (final MapEntry(:key, :value) in infoPlist.entries) {
    if (value is String) merged[key] = value;
  }
  // Expo config plugins also accept permission strings directly (e.g.
  // ["expo-camera", {"cameraPermission": "..."}]).
  final plugins = _profile.expoConfig['plugins'];
  if (plugins is List) {
    const pluginKeyToPlist = <String, String>{
      'cameraPermission': 'NSCameraUsageDescription',
      'microphonePermission': 'NSMicrophoneUsageDescription',
      'photosPermission': 'NSPhotoLibraryUsageDescription',
      'savePhotosPermission': 'NSPhotoLibraryAddUsageDescription',
      'locationWhenInUsePermission': 'NSLocationWhenInUseUsageDescription',
      'locationAlwaysAndWhenInUsePermission':
          'NSLocationAlwaysAndWhenInUseUsageDescription',
      'faceIDPermission': 'NSFaceIDUsageDescription',
      'contactsPermission': 'NSContactsUsageDescription',
      'userTrackingPermission': 'NSUserTrackingUsageDescription',
      'calendarsPermission': 'NSCalendarsFullAccessUsageDescription',
    };
    for (final p in plugins) {
      if (p is List && p.length >= 2 && p[1] is Map) {
        final cfg = (p[1]! as Map).cast<String, Object?>();
        for (final MapEntry(:key, :value) in cfg.entries) {
          final plistKey = pluginKeyToPlist[key];
          if (plistKey != null && value is String) {
            merged.putIfAbsent(plistKey, () => value);
          }
        }
        if (p.first == 'react-native-google-mobile-ads' &&
            cfg['iosAppId'] is String) {
          merged['GADApplicationIdentifier'] = cfg['iosAppId']! as String;
        }
      }
    }
  }
  final buf = StringBuffer('<plist><dict>\n');
  for (final MapEntry(:key, :value) in merged.entries) {
    buf.writeln('<key>$key</key><string>$value</string>');
  }
  buf.writeln('</dict></plist>');
  return buf.toString();
}

// ----------------------------------------------------------------- identity

void _checkIdentity(String plist, String pbx, int? lastBuild) {
  const area = 'App identity';
  final ids = _setting(pbx, 'PRODUCT_BUNDLE_IDENTIFIER')
      .where((id) => !id.endsWith('.RunnerTests') && !id.endsWith('Tests'))
      .toSet();
  if (ids.isEmpty) {
    _add(
      area,
      'Bundle identifier',
      Status.fail,
      'PRODUCT_BUNDLE_IDENTIFIER not found in project.pbxproj.',
    );
  } else if (ids.any(
    (id) =>
        id.startsWith('com.example') ||
        id.startsWith('org.reactjs.native.example'),
  )) {
    _add(
      area,
      'Bundle identifier',
      Status.fail,
      '"${ids.join('", "')}" — com.example.* cannot be registered and the bundle id can never be changed after the first upload.',
      'Set a permanent reverse-domain id you own in Xcode (Signing & Capabilities) for Debug, Profile and Release.',
    );
  } else if (ids.length > 1) {
    _add(
      area,
      'Bundle identifier',
      Status.warn,
      'Different ids per build configuration: ${ids.join(', ')}. Fine for flavors; make sure Release is the one registered in App Store Connect.',
    );
  } else {
    _add(
      area,
      'Bundle identifier',
      Status.pass,
      '"${ids.first}" (permanent after first upload).',
    );
  }

  final name =
      _plistString(plist, 'CFBundleDisplayName') ??
      _plistString(plist, 'CFBundleName') ??
      '';
  final resolvedName = name == r'$(PRODUCT_NAME)' ? _profile.name : name;
  final looksDefault =
      resolvedName.isEmpty || RegExp(r'^[a-z0-9_]+$').hasMatch(resolvedName);
  _add(
    area,
    'App name (CFBundleDisplayName)',
    looksDefault ? Status.warn : Status.pass,
    looksDefault
        ? '"$resolvedName" looks like the package name, not a user-facing name.'
        : '"$resolvedName" (shown under the icon; keep it short, about 12 characters, or it is cut off).',
    looksDefault
        ? 'Set CFBundleDisplayName in ${_profile.infoPlistPath ?? 'ios/Runner/Info.plist'}.'
        : null,
  );
  if (RegExp(
    r'\b(beta|demo|test|dev|staging)\b',
    caseSensitive: false,
  ).hasMatch(resolvedName)) {
    _add(
      area,
      'App name is a release name',
      Status.warn,
      '"$resolvedName" contains a word that marks an unfinished build. App Review rejects "beta" / "demo" / "test" apps (guideline 2.2).',
      'Use the final name.',
    );
  }

  _checkIosVersioning(plist, pbx, lastBuild);

  final appDir = _profile.iosAppDir ?? 'ios/Runner';
  final icon = _find1024Icon(appDir);
  if (icon == null || !icon.existsSync()) {
    _add(
      area,
      'App icon (1024 px)',
      Status.warn,
      '1024×1024 icon not found in $appDir/Assets.xcassets/AppIcon.appiconset. Check that AppIcon has a 1024×1024 image.',
    );
  } else if (_policy.defaultIconMd5.contains(_md5(icon))) {
    _add(
      area,
      'App icon (1024 px)',
      Status.fail,
      'Still the default Flutter icon.',
      'Generate icons (e.g. flutter_launcher_icons with `remove_alpha_ios: true`).',
    );
  } else if (_pngHasAlpha(icon)) {
    _add(
      area,
      'App icon (1024 px)',
      Status.fail,
      'The 1024 px icon has an alpha channel. App Store Connect rejects the upload (the icon must be opaque).',
      'Export it without transparency (flutter_launcher_icons: `remove_alpha_ios: true`).',
    );
  } else {
    _add(area, 'App icon (1024 px)', Status.pass, 'Custom, opaque icon.');
  }
}

File? _find1024Icon(String appDir) {
  final standard = File(
    '$_root/$appDir/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png',
  );
  if (standard.existsSync()) return standard;
  final dir = Directory('$_root/$appDir');
  if (!dir.existsSync()) return null;
  for (final f in listTree(dir, recursive: true).whereType<File>()) {
    if (f.path.contains('AppIcon.appiconset') &&
        f.path.endsWith('.png') &&
        f.path.contains('1024')) {
      return f;
    }
  }
  return null;
}

void _checkIosVersioning(String plist, String pbx, int? lastBuild) {
  const area = 'App identity';
  if (_profile.isFlutter) {
    final pubspec = _read('pubspec.yaml') ?? '';
    final version = RegExp(
      r'^version:\s*([0-9]+(?:\.[0-9]+){0,2})(?:\+([0-9]+))?\s*$',
      multiLine: true,
    ).firstMatch(pubspec);
    if (version == null) {
      _add(
        area,
        'Version',
        Status.fail,
        'pubspec.yaml has no valid `version: x.y.z+build` (App Store allows at most three numeric parts).',
      );
    } else {
      final build = int.tryParse(version.group(2) ?? '');
      if (build == null || build < 1) {
        _add(
          area,
          'Build number',
          Status.fail,
          'Missing build number (+N) in pubspec version.',
        );
      } else if (lastBuild != null && build <= lastBuild) {
        _add(
          area,
          'Build number',
          Status.fail,
          'Build $build is not greater than the last upload ($lastBuild).',
          'Bump the +N part of `version:` in pubspec.yaml.',
        );
      } else {
        _add(
          area,
          'Build number',
          lastBuild == null ? Status.warn : Status.pass,
          'Version ${version.group(1)}, build $build.'
              '${lastBuild == null ? ' Each upload of the same version needs a higher build; a released version number can never be reused (pass --last-build-number to verify).' : ''}',
        );
      }
    }
    for (final key in ['CFBundleShortVersionString', 'CFBundleVersion']) {
      final value = _plistString(plist, key) ?? '';
      if (!value.contains('FLUTTER_BUILD') &&
          !value.contains('MARKETING_VERSION') &&
          !value.contains('CURRENT_PROJECT_VERSION')) {
        _add(
          area,
          key,
          Status.warn,
          'Hard-coded to "$value": the version in pubspec.yaml is ignored on iOS.',
          'Use \$(FLUTTER_BUILD_NAME) / \$(FLUTTER_BUILD_NUMBER).',
        );
      }
    }
    return;
  }

  // Non-Flutter (React Native, Expo prebuild, Native iOS).
  var ver = _plistString(plist, 'CFBundleShortVersionString') ?? '';
  if (ver.contains('MARKETING_VERSION')) {
    ver = _setting(pbx, 'MARKETING_VERSION').firstOrNull ?? '';
  }
  var buildRaw = _plistString(plist, 'CFBundleVersion') ?? '';
  if (buildRaw.contains('CURRENT_PROJECT_VERSION')) {
    buildRaw = _setting(pbx, 'CURRENT_PROJECT_VERSION').firstOrNull ?? '';
  }
  final build = int.tryParse(buildRaw);
  if (!RegExp(r'^[0-9]+(?:\.[0-9]+){0,2}$').hasMatch(ver)) {
    _add(
      area,
      'Version',
      Status.fail,
      'Invalid or missing iOS version "$ver" (App Store allows at most three numeric parts).',
    );
  } else if (build == null || build < 1) {
    _add(
      area,
      'Build number',
      Status.fail,
      'Missing or non-numeric iOS build number ("$buildRaw").',
    );
  } else if (lastBuild != null && build <= lastBuild) {
    _add(
      area,
      'Build number',
      Status.fail,
      'Build $build is not greater than the last upload ($lastBuild).',
      'Bump CURRENT_PROJECT_VERSION / CFBundleVersion.',
    );
  } else {
    _add(
      area,
      'Build number',
      lastBuild == null ? Status.warn : Status.pass,
      'Version $ver, build $build.',
    );
  }
}

// ------------------------------------------------------------------ signing

void _checkSigning(String pbx) {
  const area = 'Signing';
  final teams = _setting(
    pbx,
    'DEVELOPMENT_TEAM',
  ).where((t) => t.isNotEmpty).toSet();
  if (teams.isEmpty) {
    _add(
      area,
      'Development team',
      _ci ? Status.warn : Status.fail,
      _ci
          ? 'No DEVELOPMENT_TEAM in the project (expected when CI injects signing).'
          : 'No DEVELOPMENT_TEAM in the project: Xcode cannot sign the archive.',
      'Open the iOS workspace in Xcode > Signing & Capabilities and pick your team (needs a paid Apple Developer Program membership). See $_guide.',
    );
  } else {
    _add(
      area,
      'Development team',
      teams.length == 1 ? Status.pass : Status.warn,
      teams.length == 1
          ? 'Team ${teams.first}.'
          : 'Several teams in one project: ${teams.join(', ')}.',
    );
  }
  final styles = _setting(pbx, 'CODE_SIGN_STYLE').toSet();
  final manual = styles.contains('Manual');
  _add(
    area,
    'Signing style',
    Status.pass,
    manual
        ? 'Manual signing: you maintain the distribution certificate and App Store provisioning profile (they expire after 1 year).'
        : 'Automatic signing: Xcode creates the distribution certificate and profile.',
  );
}

// ----------------------------------------------------------- build settings

void _checkBuildSettings(String plist, String pbx, bool ipad) {
  const area = 'Build settings';
  final targets = _setting(pbx, 'IPHONEOS_DEPLOYMENT_TARGET').toSet();
  final iosRoot = _profile.iosRoot ?? 'ios';
  final podfilePath = iosRoot == '.' ? 'Podfile' : '$iosRoot/Podfile';
  final podfile = _read(podfilePath) ?? '';
  final podTarget = RegExp(
    r'''^\s*platform\s+:ios\s*,\s*['"]([0-9.]+)['"]''',
    multiLine: true,
  ).firstMatch(podfile)?.group(1);
  if (targets.isEmpty) {
    _add(
      area,
      'Deployment target',
      Status.warn,
      'IPHONEOS_DEPLOYMENT_TARGET not found.',
    );
  } else {
    final minDep = _policy.minDeploymentTarget;
    final nextDep = _policy.nextDeploymentTarget;
    final deadlinePassed = _policy.isNextDeadlinePassed(_today);
    final effectiveMin = deadlinePassed ? nextDep : minDep;
    final lowest = targets.reduce((a, b) => _versionAtLeast(a, b) ? b : a);
    final ok = _versionAtLeast(lowest, effectiveMin);
    final futureProof = deadlinePassed ? ok : _versionAtLeast(lowest, nextDep);
    _add(
      area,
      'Deployment target',
      !ok ? Status.fail : (futureProof ? Status.pass : Status.warn),
      !ok
          ? (deadlinePassed
                ? 'iOS $lowest: after ${_policy.nextDeadline} (enforced from ${_policy.nextDeadlineDate}), App Store Connect requires iOS $nextDep or later (${_policy.nextRequirement}).'
                : 'iOS $lowest: App Store Connect only accepts apps targeting iOS $minDep or later.')
          : futureProof
          ? 'iOS $lowest.'
          : 'iOS $lowest is accepted today. ${_policy.nextRequirement}.',
      !ok
          ? 'Set the iOS deployment target to $effectiveMin+ in Xcode.'
          : futureProof
          ? null
          : 'Plan to raise the deployment target to $nextDep before ${_policy.nextDeadline} (check which of your users are still on older iOS versions).',
    );
    if (podTarget != null &&
        targets.any((t) => !_versionAtLeast(podTarget, t))) {
      _add(
        area,
        'Podfile platform',
        Status.warn,
        'Podfile says iOS $podTarget but the Xcode project targets iOS ${targets.join(' / ')}.',
        'Use the same version in $podfilePath (`platform :ios, \'…\'`).',
      );
    }
  }

  if (ipad) {
    final orientations = _plistArray(
      plist,
      'UISupportedInterfaceOrientations~ipad',
    );
    final fullScreen = RegExp(
      r'<key>UIRequiresFullScreen</key>\s*<true\s*/>',
    ).hasMatch(plist);
    final allFour = orientations.toSet().length >= 4;
    _add(
      area,
      'iPad orientations',
      allFour || fullScreen ? Status.pass : Status.fail,
      allFour || fullScreen
          ? 'iPad is supported; multitasking requirements are met.'
          : 'iPad is supported but only ${orientations.length} orientation(s) are declared. App Store validation rejects iPad apps that do not support all four orientations unless they opt out of multitasking.',
      allFour || fullScreen
          ? null
          : 'Declare all four in UISupportedInterfaceOrientations~ipad, or set UIRequiresFullScreen = true, or remove iPad (TARGETED_DEVICE_FAMILY = 1).',
    );
  } else {
    _add(
      area,
      'Devices',
      Status.pass,
      'iPhone only (it still runs on iPad in compatibility mode, and App Review may test it there).',
    );
  }
  final launch = _plistString(plist, 'UILaunchStoryboardName');
  if (launch == null) {
    _add(
      area,
      'Launch screen',
      Status.fail,
      'UILaunchStoryboardName is missing: the app is letter-boxed and App Store validation rejects it.',
      'Restore LaunchScreen.storyboard and the Info.plist key.',
    );
  }
}
