import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'screens/companion_screen.dart';
import 'services/gemma_companion_service.dart';


Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  runApp(
    ChangeNotifierProvider(
      create: (_) => GemmaCompanionService(),
      child: const LillyApp(),
    ),
  );
}

class LillyApp extends StatelessWidget {
  const LillyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Lilly',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0D1117),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF58A6FF),
          secondary: Color(0xFF3FB950),
          surface: Color(0xFF161B22),
        ),
        useMaterial3: true,
      ),
      home: const CompanionScreen(),
    );
  }
}
