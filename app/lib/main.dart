import 'package:flutter/material.dart';

import 'app.dart';
import 'services/preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await AppPrefs.load();
  runApp(PointsApp(prefs: prefs));
}
