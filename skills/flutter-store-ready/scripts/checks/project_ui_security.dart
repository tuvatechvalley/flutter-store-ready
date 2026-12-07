part of '../project_report.dart';

// ------------------------------------------------------------------ security

void _checkSecurity() {
  final all = _libSources().values.join('\n');
  final hasAuth = RegExp(
    r'signIn|logIn\(|login\(|signUp|register\(|FirebaseAuth|accessToken|access_token|Bearer ',
  ).hasMatch(all);
  if (hasAuth) {
    final secure = RegExp(
      r'^\s+(flutter_secure_storage|flutter_secure_storage_x):',
      multiLine: true,
    ).hasMatch(_pubspec);
    final firebaseOnly =
        all.contains('FirebaseAuth') && !all.contains('accessToken');
    // Evidence, not a guess: a file that both opens a plain store and
    // handles access / refresh tokens.
    final plainStore = RegExp(
      r'Hive\.(?:box|openBox)|SharedPreferences|GetStorage\(|\bFile\(',
    );
    final tokenName = RegExp(
      r'''(?:access|refresh|auth|id)_?[Tt]oken|['"](?:access|refresh|token|jwt)['"]''',
    );
    final plainTokenFiles = secure || firebaseOnly
        ? const <String>[]
        : [
            for (final MapEntry(key: path, value: parsed)
                in _parsedLib().entries)
              if (plainStore.hasMatch(parsed.codeOnly) &&
                  tokenName.hasMatch(parsed.raw) &&
                  !parsed.codeOnly.contains('encryptionCipher') &&
                  !parsed.raw.contains('forbidden:allow'))
                path,
          ];
    _add(
      _sSecurity,
      'Secure token storage',
      secure || firebaseOnly
          ? Level.pass
          : (plainTokenFiles.isNotEmpty ? Level.fail : Level.warn),
      secure
          ? 'flutter_secure_storage (Keychain / Keystore) is used.'
          : firebaseOnly
          ? 'Firebase Auth manages its own tokens.'
          : plainTokenFiles.isNotEmpty
          ? 'Sign-in tokens are kept in plain storage (Hive / SharedPreferences / file, no encryption) in ${_list(plainTokenFiles)}. Anyone with a backup, a rooted phone or a stolen unlocked device can copy them and use the account.'
          : 'The app handles sign-in but has no secure storage dependency: tokens may end up in plain files/SharedPreferences.',
      secure || firebaseOnly
          ? null
          : 'Store tokens only with flutter_secure_storage (Keychain / Keystore), or open the Hive box with an encryptionCipher whose key lives in secure storage (SECURITY.md).',
    );
  }

  final usesNetwork = RegExp(
    r'^\s+(dio|http|graphql_flutter|chopper|retrofit):',
    multiLine: true,
  ).hasMatch(_pubspec);
  if (usesNetwork) {
    final pinning = RegExp(
      r'validateCertificate|SecurityContext\(|CertificatePinner|certificate_pinning|ssl_pinning|http_certificate_pinning|secure_pinning',
    ).hasMatch(all + _pubspec);
    _add(
      _sSecurity,
      'Certificate pinning',
      pinning ? Level.pass : Level.warn,
      pinning
          ? 'TLS certificate / public-key pinning is implemented.'
          : 'No certificate pinning: a malicious Wi-Fi or installed CA can read API traffic.',
      pinning
          ? null
          : 'Add SPKI pinning with a backup pin (templates/starter_app/lib/core/network/certificate_pinner.dart).',
    );
    final timeouts = RegExp(
      r'connectTimeout|receiveTimeout|\.timeout\(',
    ).hasMatch(all);
    _add(
      _sSecurity,
      'Network timeouts',
      timeouts ? Level.pass : Level.warn,
      timeouts
          ? 'Requests have timeouts.'
          : 'No request timeouts found: a dead network can hang screens forever.',
      timeouts ? null : 'Set connect/receive timeouts on the HTTP client.',
    );
  }

  final logging = RegExp(
    r'\bprint\(|debugPrint\(',
  ).allMatches(_allCodeOnly()).length;
  _add(
    _sSecurity,
    'No raw print logging',
    logging == 0 ? Level.pass : Level.warn,
    logging == 0
        ? 'No print/debugPrint in lib/.'
        : '$logging print/debugPrint call(s): logs can leak tokens and personal data on devices.',
    logging == 0
        ? null
        : 'Use one logger that redacts secrets and is silent in release.',
  );
}

// ---------------------------------------------------------------- responsive

void _checkResponsive() {
  final tests = _testSources().values.join('\n');
  final screens = <String, String>{};
  for (final MapEntry(key: path, value: parsed) in _parsedLib().entries) {
    for (final m in RegExp(
      r'class\s+(\w+(?:Page|Screen|View))\s+extends\s+(?!State<)\w+',
    ).allMatches(parsed.codeOnly)) {
      final name = m.group(1)!;
      final isView = name.endsWith('View');
      if (name.startsWith('_') ||
          (isView && !RegExp(r'/(screens|pages|views)/').hasMatch(path))) {
        continue;
      }
      screens[name] = path;
    }
  }
  if (screens.isNotEmpty) {
    final untested = screens.keys.where((s) => !tests.contains(s)).toList()
      ..sort();
    _add(
      _sUi,
      'Screens covered by widget tests',
      untested.isEmpty ? Level.pass : Level.warn,
      untested.isEmpty
          ? 'All ${screens.length} screens appear in tests.'
          : '${untested.length}/${screens.length} screens never rendered in a test: ${_list(untested.map((s) => '`$s` (${screens[s]})').toList())}',
      untested.isEmpty
          ? null
          : 'Add them to a responsive matrix test (5 sizes × 100–300% text × locales), see RESPONSIVE-AND-LARGE-TEXT.md.',
    );
  }

  final largeTextTest = RegExp(
    r'textScaleFactorTestValue|TextScaler\.linear\(\s*[2-3]',
  ).hasMatch(tests);
  _add(
    _sUi,
    'Large-text test (200–300%)',
    largeTextTest ? Level.pass : Level.warn,
    largeTextTest
        ? 'Tests render screens with enlarged text.'
        : 'No test renders the app with enlarged text, so overflow at 200% font size goes unnoticed.',
    largeTextTest
        ? null
        : 'Copy templates/starter_app/test/responsive_test.dart and large_text_test.dart.',
  );

  final locked = <String>[];
  final lockedLocally = <String>[];
  final fixedHeights = <String>[];
  const textWidgets = {
    'Text',
    'rich',
    'RichText',
    'SelectableText',
    'TextSpan',
  };
  bool widgetLevel(DartSource parsed, int offset) {
    final calls = parsed.enclosingCalls(offset, 6);
    if (calls.any(
      (c) =>
          c == 'MediaQuery' ||
          c == 'MediaQueryData' ||
          c == 'withClampedTextScaling' ||
          c == 'withNoTextScaling',
    )) {
      return false;
    }
    return calls.take(3).any(textWidgets.contains);
  }

  var usesSafeArea = false;
  var adaptive = false;
  final customTextCalls = _semantics().customUiCalls;
  for (final MapEntry(key: path, value: parsed) in _parsedLib().entries) {
    final code = parsed.codeOnly;
    final src = parsed.raw;
    usesSafeArea |= code.contains('SafeArea');
    adaptive |= RegExp(
      r'LayoutBuilder|MediaQuery\.sizeOf|MediaQuery\.of\(context\)\.size|WindowSize|NavigationRail|breakpoint',
      caseSensitive: false,
    ).hasMatch(code);

    for (final m in RegExp(
      r'TextScaler\.noScaling|textScaleFactor\s*:\s*1(?:\.0)?\b',
    ).allMatches(code)) {
      if (parsed.isAllowed(m.start)) continue;
      (widgetLevel(parsed, m.start) ? lockedLocally : locked).add(
        '$path:${parsed.lineOf(m.start)}',
      );
    }

    for (final m in RegExp(
      r'maxScaleFactor\s*:\s*([0-9.]+)',
    ).allMatches(code)) {
      if (parsed.isAllowed(m.start)) continue;
      final clamp = m.group(1)!;
      final window = code.substring((m.start - 250).clamp(0, m.start), m.end);
      if ((double.tryParse(clamp) ?? 3) < 2 &&
          !RegExp(
            r'Navigation|Rail|AppBar|TabBar|BottomBar|chrome',
            caseSensitive: false,
          ).hasMatch(window)) {
        (widgetLevel(parsed, m.start) ? lockedLocally : locked).add(
          '$path:${parsed.lineOf(m.start)} (capped at ${clamp}x)',
        );
      }
    }

    // Structural check for fixed-height SizedBox / Container wrapping text.
    for (final m in RegExp(r'\b(SizedBox|Container)\s*\(').allMatches(code)) {
      if (parsed.isAllowed(m.start)) continue;
      final call = parsed.inspectCallAt(m.end - 1, callee: m.group(1)!);
      if (call == null) continue;
      final hArg = call.named('height');
      final childArg = call.named('child');
      if (hArg == null || childArg == null) continue;
      final hText = src.substring(hArg.start, hArg.end);
      final isLiteralNumber = RegExp(
        r'^\s*height\s*:\s*\d+(?:\.\d+)?\s*$',
      ).hasMatch(hText);
      if (!isLiteralNumber) continue;
      // A small square box (avatar, badge, icon tile: 48×48 holding "S" or an
      // emoji) behaves like an icon; reporting every one buries the real
      // findings (fixed-height buttons, rows, cards).
      final heightValue = double.parse(
        RegExp(r'[\d.]+$').firstMatch(hText.trim())!.group(0)!,
      );
      final wArg = call.named('width');
      final widthValue = wArg == null
          ? null
          : double.tryParse(
              RegExp(
                    r'^\s*width\s*:\s*([\d.]+)\s*$',
                  ).firstMatch(src.substring(wArg.start, wArg.end))?.group(1) ??
                  '',
            );
      if (widthValue != null &&
          widthValue == heightValue &&
          heightValue <= 64) {
        continue;
      }
      final childCode = code.substring(childArg.start, childArg.end);
      final wrapsText =
          RegExp(
            r'\b(?:Text|RichText|SelectableText)\s*\(',
          ).hasMatch(childCode) ||
          customTextCalls.any(
            (w) => RegExp('\\b${RegExp.escape(w)}\\s*\\(').hasMatch(childCode),
          );
      if (wrapsText) {
        fixedHeights.add('$path:${parsed.lineOf(m.start)}');
      }
    }
  }
  _add(
    _sUi,
    'Text follows the phone\'s font size',
    locked.isEmpty ? Level.pass : Level.fail,
    locked.isEmpty
        ? 'Text size is never locked or capped below 2x.'
        : 'Text size locked/capped at ${_list(locked)}: users who enlarge text to 200% will not see it bigger.',
    locked.isEmpty
        ? null
        : 'Remove TextScaler.noScaling / textScaleFactor: 1 and caps below 2x (only navigation bars may be capped).',
  );
  if (lockedLocally.isNotEmpty) {
    _add(
      _sUi,
      'Text size fixed on single widgets',
      Level.warn,
      'Text that does not follow the font size setting: ${_list(lockedLocally)}. Acceptable for a logo or a fixed-size cell (calendar day, badge) when the same information is readable elsewhere; not for content.',
      'Keep it only where the layout cannot grow; give the element a tooltip / semantics label with the full text.',
    );
  }
  _add(
    _sUi,
    'No fixed heights around text',
    fixedHeights.isEmpty ? Level.pass : Level.warn,
    fixedHeights.isEmpty
        ? 'No fixed-height boxes around text found.'
        : 'Text in a fixed height is cut off with large text: ${_list(fixedHeights)}',
    fixedHeights.isEmpty
        ? null
        : 'Drop the height or compute it with MediaQuery.textScalerOf(context).scale(x).',
  );
  _add(
    _sUi,
    'Safe areas (notch, gesture bar)',
    usesSafeArea ? Level.pass : Level.warn,
    usesSafeArea
        ? 'SafeArea is used.'
        : 'No SafeArea: content can hide under the notch or gesture bar.',
    usesSafeArea
        ? null
        : 'Wrap screen bodies with SafeArea (or use Scaffold app bars).',
  );
  _add(
    _sUi,
    'Adaptive layout (tablet / landscape)',
    adaptive ? Level.pass : Level.warn,
    adaptive
        ? 'Layouts react to the available size.'
        : 'No size-based layout found: tablets and landscape show a stretched phone UI.',
    adaptive
        ? null
        : 'Use width breakpoints (compact/medium/expanded) divided by text scale (RESPONSIVE-AND-LARGE-TEXT.md).',
  );
}
