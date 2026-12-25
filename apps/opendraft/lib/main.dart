import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'src/ui/home_page.dart';

void main() {
  runApp(const ProviderScope(child: OpenDraftApp()));
}

class OpenDraftApp extends StatelessWidget {
  const OpenDraftApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'OpenDraft',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2F7DF6), brightness: Brightness.dark),
        visualDensity: VisualDensity.compact,
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}
