import 'package:flutter/material.dart';

class CleanScreen extends StatelessWidget {
  const CleanScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const PopScope(
      canPop: true,
      child: SafeArea(child: Text('Clean')),
    );
  }
}
