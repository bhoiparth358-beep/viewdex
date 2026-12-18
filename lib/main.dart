import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app/app.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  String? initialFilePath;
  if (args.isNotEmpty && args.first.trim().isNotEmpty) {
    final candidate = args.first.trim();
    if (File(candidate).existsSync()) {
      initialFilePath = candidate;
    }
  }
  runApp(ProviderScope(child: ViewdexApp(initialFilePath: initialFilePath)));
}
