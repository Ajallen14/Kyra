import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

import 'screens/home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await dotenv.load(fileName: '.env');
  } catch (_) {
    // AppConfig falls back to its built-in default URL when .env is absent.
  }
  runApp(const KyraApp());
}

class KyraApp extends StatelessWidget {
  const KyraApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Kyra',
      theme: ThemeData(useMaterial3: true),
      home: const HomeScreen(),
    );
  }
}
