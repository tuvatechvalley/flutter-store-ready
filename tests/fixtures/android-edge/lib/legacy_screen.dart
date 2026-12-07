import 'package:flutter/material.dart';

class LegacyScreen extends StatelessWidget {
  const LegacyScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return WillPopScope(
      onWillPop: () async => true,
      child: const SafeArea(child: Text('Legacy')),
    );
  }
}
