import 'package:flutter/material.dart';

// Decoy: migrated from WillPopScope to PopScope; mentions in comments and
// strings must not be reported.
class ModernScreen extends StatelessWidget {
  const ModernScreen({super.key});

  @override
  Widget build(BuildContext context) {
    const note = 'Replaced WillPopScope( with PopScope';
    return PopScope<void>(
      canPop: true,
      child: const SafeArea(child: Text(note)),
    );
  }
}
