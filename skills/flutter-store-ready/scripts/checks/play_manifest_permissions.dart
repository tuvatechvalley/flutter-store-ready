part of '../play_readiness.dart';

// ---------------------------------------------------------------- SDK level

int? _checkSdkLevels(String gradle) {
  const area = 'SDK levels';
  final flutterDefaults = _profile.isFlutter
      ? _flutterGradleDefaults()
      : const <String, int>{};
  final rootGradle = _profile.androidRoot != null
      ? (_read('${_profile.androidRoot}/build.gradle.kts') ??
            _read('${_profile.androidRoot}/build.gradle') ??
            '')
      : '';
  int? resolve(String key, String flutterKey, String rootPropKey) {
    final m = RegExp('$key\\s*=?\\s*(\\S+)').firstMatch(gradle)?.group(1);
    if (m == null) return null;
    final direct = int.tryParse(m);
    if (direct != null) return direct;
    if (m.contains('flutter.')) return flutterDefaults[flutterKey];
    final ext = RegExp(
      '$rootPropKey\\s*=?\\s*(\\d+)',
    ).firstMatch(rootGradle)?.group(1);
    return int.tryParse(ext ?? '');
  }

  final req = _policy.requiredTargetSdk;
  final androidName = _policy.requiredTargetSdkAndroidName;
  final target = resolve(
    'targetSdk(?:Version)?',
    'targetSdkVersion',
    'targetSdkVersion',
  );
  if (target == null) {
    _add(
      area,
      'targetSdk',
      Status.warn,
      'Could not resolve targetSdk${_profile.isFlutter ? ' (Flutter SDK not found to read its default)' : ''}.',
      'Ensure targetSdk >= $req ($androidName). Check with release bundle output or Play Console.',
    );
  } else {
    _add(
      area,
      'targetSdk',
      target >= req ? Status.pass : Status.fail,
      'targetSdk $target (Play requires >= $req for new apps and updates).',
      target >= req
          ? null
          : 'Set targetSdk = $req and test the $androidName behavior changes.',
    );
  }
  final compile = resolve(
    'compileSdk(?:Version)?',
    'compileSdkVersion',
    'compileSdkVersion',
  );
  if (compile != null && target != null && compile < target) {
    _add(
      area,
      'compileSdk',
      Status.fail,
      'compileSdk $compile < targetSdk $target.',
    );
  }
  final min = resolve('minSdk(?:Version)?', 'minSdkVersion', 'minSdkVersion');
  if (min != null) {
    _add(
      area,
      'minSdk',
      min >= _policy.minSupportedSdk ? Status.pass : Status.warn,
      'minSdk $min${min < _policy.recommendedMinSdk ? ' (recommended default is ${_policy.recommendedMinSdk}; older devices need extra testing)' : ''}.',
    );
  }
  return target;
}

// ----------------------------------------------------------------- manifest

void _checkManifest(String manifest) {
  const area = 'Manifest & security';
  final internet = _declaredPermissions(
    manifest,
  ).contains('android.permission.INTERNET');
  final merged = _mergedManifest();
  // SDKs whose Android library declares INTERNET itself.
  final bringsInternet = _profile.matchedPackages([
    'google_mobile_ads',
    'firebase_core',
    'google_sign_in',
    'google_maps_flutter',
  ]);
  final viaMerge =
      merged != null &&
      _declaredPermissions(merged).contains('android.permission.INTERNET');
  _add(
    area,
    'INTERNET permission (main manifest)',
    internet
        ? Status.pass
        : (viaMerge || (merged == null && bringsInternet.isNotEmpty))
        ? Status.warn
        : Status.fail,
    internet
        ? 'Present.'
        : viaMerge
        ? 'Not in your manifest, but a library adds it to the release build (merged manifest). It works, but only as long as that library stays.'
        : (merged == null && bringsInternet.isNotEmpty)
        ? 'Not in your manifest. ${bringsInternet.join(', ')} normally adds it to the release build, so the app probably has network access; build a release and re-run this audit to confirm.'
        : 'Missing: the RELEASE build cannot reach the network (debug works, so this is often missed).',
    internet
        ? null
        : 'Add <uses-permission android:name="android.permission.INTERNET"/> to app/src/main/AndroidManifest.xml so it does not depend on a library.',
  );

  if (RegExp(r'android:debuggable="true"').hasMatch(manifest)) {
    _add(
      area,
      'debuggable',
      Status.fail,
      'android:debuggable="true" in the main manifest. Play rejects it.',
    );
  }
  final cleartext = RegExp(
    r'android:usesCleartextTraffic="true"',
  ).hasMatch(manifest);
  final nsc = manifest.contains('android:networkSecurityConfig');
  _add(
    area,
    'Cleartext HTTP',
    cleartext ? Status.fail : (nsc ? Status.pass : Status.warn),
    cleartext
        ? 'usesCleartextTraffic="true" allows unencrypted HTTP.'
        : (nsc
              ? 'Blocked via network security config.'
              : 'No network security config.'),
    cleartext || !nsc
        ? 'Run `harden_platforms.dart` from the flutter-store-ready skill (`tool/flutter_store_ready/` once installed).'
        : null,
  );

  final backup = RegExp(r'android:allowBackup="false"').hasMatch(manifest);
  _add(
    area,
    'Backups',
    backup ? Status.pass : Status.warn,
    backup
        ? 'allowBackup="false".'
        : 'App data (incl. caches) can be copied by adb/cloud backup.',
    backup ? null : 'Set allowBackup="false" and add dataExtractionRules.',
  );

  // Components with intent filters must declare android:exported (API 31+).
  for (final m in RegExp(
    r'<(activity|service|receiver)\b([^>]*)>([\s\S]*?)</\1>',
  ).allMatches(manifest)) {
    if (m.group(3)!.contains('<intent-filter') &&
        !m.group(2)!.contains('android:exported')) {
      final name =
          RegExp(r'android:name="([^"]+)"').firstMatch(m.group(2)!)?.group(1) ??
          m.group(1);
      _add(
        area,
        'android:exported',
        Status.fail,
        '$name has an intent-filter but no android:exported.',
      );
    }
  }
}

String _stripXmlComments(String xml) =>
    xml.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');

void _checkEdgeToEdgeAndPredictiveBack(String manifest, int? targetSdk) {
  const area = 'Manifest & security';

  // Edge-to-edge opt-out in res/values*/styles.xml or themes.xml.
  // Introduced as a temporary escape hatch for targetSdk 35 (Android 15),
  // deprecated and ignored when targeting Android 16 (API 36).
  final resDir = Directory('$_root/${_profile.androidAppDir}/src/main/res');
  if (resDir.existsSync()) {
    final optOutFiles = <String>[];
    final optOutPattern = RegExp(
      r'''<item\b[^>]*\bname\s*=\s*["'](?:android:)?windowOptOutEdgeToEdgeEnforcement["'][^>]*>\s*true\s*</item>''',
    );
    final valueDirs = listTree(resDir).whereType<Directory>().where((d) {
      final name = d.path.split(RegExp(r'[\\/]')).last;
      return name == 'values' || name.startsWith('values-');
    }).toList()..sort((a, b) => a.path.compareTo(b.path));
    for (final dir in valueDirs) {
      final xmlFiles =
          listTree(
              dir,
            ).whereType<File>().where((f) => f.path.endsWith('.xml')).toList()
            ..sort((a, b) => a.path.compareTo(b.path));
      for (final f in xmlFiles) {
        final clean = _stripXmlComments(f.readAsStringSync());
        if (optOutPattern.hasMatch(clean)) {
          optOutFiles.add(_rel(f.path));
        }
      }
    }
    if (optOutFiles.isNotEmpty) {
      final ignored = targetSdk != null && targetSdk >= 36;
      _add(
        area,
        'Edge-to-edge opt-out (Android 16)',
        Status.warn,
        ignored
            ? 'windowOptOutEdgeToEdgeEnforcement is set to true in ${optOutFiles.join(', ')}, but targetSdk is $targetSdk. On Android 16 (API 36), this attribute is deprecated and ignored — edge-to-edge is strictly enforced.'
            : 'windowOptOutEdgeToEdgeEnforcement is set to true in ${optOutFiles.join(', ')}. It only works as a temporary escape hatch on Android 15 (API 35) and is deprecated and ignored when targeting Android 16 (API 36).',
        ignored
            ? 'Remove windowOptOutEdgeToEdgeEnforcement and handle system bar insets (SafeArea / WindowInsets) directly.'
            : 'Remove windowOptOutEdgeToEdgeEnforcement and handle system bar insets (SafeArea / WindowInsets) before targeting API 36.',
      );
    }
  }

  // Predictive back opt-out in AndroidManifest.xml.
  final cleanManifest = _stripXmlComments(manifest);
  if (RegExp(
    r'''\sandroid:enableOnBackInvokedCallback\s*=\s*["']false["']''',
  ).hasMatch(cleanManifest)) {
    final targeting16 = targetSdk != null && targetSdk >= 36;
    _add(
      area,
      'Predictive back opt-out',
      Status.warn,
      targeting16
          ? 'AndroidManifest.xml sets android:enableOnBackInvokedCallback="false" while targeting API $targetSdk. On Android 16 (API 36), predictive back is enabled by default and this attribute is only a temporary migration aid.'
          : 'AndroidManifest.xml sets android:enableOnBackInvokedCallback="false". Predictive back is enabled by default when targeting Android 16 (API 36), where this attribute is only a temporary migration aid.',
      'Migrate legacy back handlers (PopScope in Flutter, OnBackPressedCallback / BackHandler on Android) and remove enableOnBackInvokedCallback="false".',
    );
  }
}

void _checkPermissions(String manifest, {required bool merged}) {
  const area = 'Permissions & policy';
  const sensitive = <String, String>{
    'READ_SMS':
        'SMS/Call Log policy: only default SMS/dialer apps. Declaration form required.',
    'SEND_SMS': 'SMS/Call Log policy: declaration form required.',
    'RECEIVE_SMS': 'SMS/Call Log policy: declaration form required.',
    'READ_CALL_LOG': 'SMS/Call Log policy: declaration form required.',
    'WRITE_CALL_LOG': 'SMS/Call Log policy: declaration form required.',
    'PROCESS_OUTGOING_CALLS': 'SMS/Call Log policy: declaration form required.',
    'QUERY_ALL_PACKAGES':
        'Package visibility policy: needs a core-use justification; prefer <queries>.',
    'MANAGE_EXTERNAL_STORAGE':
        'All files access: only for file managers/backup apps; declaration required.',
    'ACCESS_BACKGROUND_LOCATION':
        'Background location: declaration + video demo + prominent disclosure.',
    'REQUEST_INSTALL_PACKAGES':
        'Install packages: restricted use cases only; declaration required.',
    'READ_MEDIA_IMAGES':
        'Photo/video permissions policy: use the Android photo picker unless core use; declaration required.',
    'READ_MEDIA_VIDEO':
        'Photo/video permissions policy: use the Android photo picker unless core use; declaration required.',
    'USE_FULL_SCREEN_INTENT':
        'Only for calls/alarms; declaration required on Android 14+.',
    'USE_EXACT_ALARM':
        'Only for alarm/calendar apps; prefer SCHEDULE_EXACT_ALARM.',
    'SYSTEM_ALERT_WINDOW': 'Draw over other apps: heavily restricted, avoid.',
    'BIND_ACCESSIBILITY_SERVICE':
        'Accessibility API policy: declaration + prominent disclosure.',
    'READ_PHONE_STATE':
        'Device identifiers: do not use for advertising/analytics IDs.',
    'ACCESS_FINE_LOCATION':
        'Requires Data safety declaration and runtime-permission rationale.',
    'CAMERA':
        'Requires Data safety declaration and runtime-permission rationale.',
    'RECORD_AUDIO':
        'Requires Data safety declaration and runtime-permission rationale.',
  };
  final declared = _declaredPermissions(manifest)
      .where((p) => p.startsWith('android.permission.'))
      .map((p) => p.substring(19))
      .toSet();
  final hits = declared.where(sensitive.containsKey).toList();
  if (hits.isEmpty) {
    _add(
      area,
      'Sensitive permissions (${merged ? 'merged release manifest' : 'main manifest'})',
      Status.pass,
      merged
          ? 'None in the manifest that ships (app + every plugin).'
          : 'None declared in the app manifest. Plugins can add more: build a release once and run this audit again to check the merged manifest.',
    );
  }
  for (final p in hits) {
    _add(
      area,
      p,
      Status.warn,
      sensitive[p]!,
      'Remove if not essential, otherwise complete the Play Console declaration.',
    );
  }
  for (final fgs in declared.where(
    (p) => p.startsWith('FOREGROUND_SERVICE_'),
  )) {
    _add(
      area,
      fgs,
      Status.warn,
      'Foreground service type: Play Console declaration + video required.',
    );
  }
}

// ---------------------------------------------------- plugins, keys, ids

Set<String> _declaredPermissions(String xml) => {
  for (final m in RegExp(
    r'<uses-permission(?:-sdk-23)?\b([^>]*)>',
  ).allMatches(xml))
    if (!RegExp(r'tools:node\s*=\s*"remove"').hasMatch(m.group(1)!))
      // `?element` needs Dart 3.8; these scripts also run in older projects.
      // ignore: use_null_aware_elements
      if (RegExp(r'android:name="([^"]+)"').firstMatch(m.group(1)!)?.group(1)
          case final name?)
        name,
};

String? _mergedManifest() {
  final appDir = _profile.androidAppDir ?? 'android/app';
  for (final dir in [
    'build/app/intermediates/merged_manifests/release',
    'build/app/intermediates/merged_manifest/release',
    '$appDir/build/intermediates/merged_manifests/release',
    '$appDir/build/intermediates/merged_manifest/release',
  ]) {
    final d = Directory('$_root/$dir');
    if (!d.existsSync()) continue;
    for (final f in listTree(d, recursive: true).whereType<File>()) {
      if (f.path.endsWith('AndroidManifest.xml')) return f.readAsStringSync();
    }
  }
  return null;
}

void _checkPluginsAndKeys(String manifest, String? merged) {
  const area = 'Permissions & policy';
  Set<String> permissions(String xml) => _declaredPermissions(xml);

  if (merged != null && manifest.isNotEmpty) {
    final added = permissions(merged).difference(permissions(manifest)).toList()
      ..sort();
    if (added.isNotEmpty) {
      _add(
        area,
        'Permissions added by plugins',
        Status.manual,
        'Not in your manifest but in the one that ships: ${added.map((p) => p.split('.').last).join(', ')}. Google reviews the shipped manifest.',
        'For each one: is the feature really used? If not, remove it with <uses-permission android:name="…" tools:node="remove"/>. If yes, cover it in the Data safety form.',
      );
    }
  }

  final adSdks = _profile.matchedPackages([
    'google_mobile_ads',
    'applovin_max',
    'unity_ads_plugin',
    'facebook_audience_network',
    'appsflyer_sdk',
    'adjust_sdk',
  ]);
  const adIdPermission = 'com.google.android.gms.permission.AD_ID';
  if (merged != null && merged.contains(adIdPermission)) {
    _add(
      area,
      'Advertising ID declaration',
      Status.manual,
      'The shipped manifest has the AD_ID permission${adSdks.isEmpty ? '' : ' (${adSdks.join(', ')})'}. In Play Console > App content > Advertising ID answer "Yes" and choose the purposes; the Data safety form must list "Device or other IDs". A mismatch blocks the release.',
    );
  } else if (merged != null && adSdks.isNotEmpty) {
    _add(
      area,
      'Advertising ID permission',
      Status.warn,
      'Ad / attribution SDK (${adSdks.join(', ')}) but the shipped manifest has no AD_ID permission: on Android 13+ the advertising ID is all zeros, which lowers ad revenue and breaks attribution.',
      'Add <uses-permission android:name="$adIdPermission"/> — unless the app is for children, where it must stay out.',
    );
  } else if (adSdks.isNotEmpty) {
    _add(
      area,
      'Advertising ID declaration',
      Status.manual,
      'Ad / attribution SDK (${adSdks.join(', ')}): answer the Advertising ID question in Play Console > App content to match what the shipped manifest declares (build a release and re-run this audit to check it).',
    );
  }

  final mapsPkg = _profile.matchedPackage('google_maps_flutter');
  final expoMapsKey =
      (_profile.expoAndroid?['config'] is Map) &&
      ((_profile.expoAndroid!['config']! as Map)['googleMaps'] is Map);
  if (mapsPkg != null &&
      !expoMapsKey &&
      !(merged ?? manifest).contains('com.google.android.geo.API_KEY')) {
    _add(
      area,
      'Google Maps API key',
      Status.fail,
      '$mapsPkg is installed but the manifest has no com.google.android.geo.API_KEY meta-data: the map stays blank.',
      'Add <meta-data android:name="com.google.android.geo.API_KEY" android:value="…"/> inside <application>.',
    );
  }

  final fingerprintUsers = _profile.matchedPackages([
    'google_sign_in',
    'google_maps_flutter',
    'firebase_auth',
    'firebase_app_check',
    'app_links',
    'uni_links',
  ]);
  if (fingerprintUsers.isNotEmpty) {
    _add(
      'Signing',
      'Release fingerprints registered with Google',
      Status.manual,
      'Used by ${fingerprintUsers.join(', ')}. Google Play re-signs the app with the *app signing key*, whose SHA-1 / SHA-256 differ from your upload key and from debug. '
          'Register all three where the service checks them: Firebase project settings, API key restrictions in Google Cloud (Maps), the OAuth client (Google sign-in), assetlinks.json (app links). '
          'Find the app signing fingerprints in Play Console > Test and release > App integrity.',
      'Typical symptom when one is missing: works in debug, then a grey map, a failed Google sign-in or links opening the browser in the store build.',
    );
  }

  final payments = _profile.matchedPackages([
    'flutter_stripe',
    'stripe_payment',
    'razorpay_flutter',
    'flutter_paypal',
    'iyzico',
  ]);
  if (payments.isNotEmpty &&
      !_profile.hasPackage('in_app_purchase') &&
      !_profile.hasPackage('purchases_flutter')) {
    _add(
      area,
      'Payments',
      Status.manual,
      'Payment SDK (${payments.join(', ')}) without Google Play Billing. Fine for physical goods and real-world services; digital content, subscriptions and feature unlocks must use Play Billing (regional exceptions exist).',
    );
  }
}
