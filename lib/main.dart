import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app.dart';
import 'core/theme/app_theme.dart';
import 'data/database/database_factory.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Web/桌面端需要先初始化 sqflite 数据库工厂，否则 openDatabase 会报
  // "databaseFactory not initialized"。Android/iOS 原生无需处理。
  await initDatabaseFactory();

  // 捕获 Flutter 框架渲染错误
  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    debugPrint('=== Flutter Error ===\n${details.exceptionAsString()}');
  };

  // 捕获所有未处理的异步异常
  runZonedGuarded(() {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
      ),
    );
    runApp(
      const ProviderScope(
        child: DIYDuolingoApp(),
      ),
    );
  }, (error, stack) {
    debugPrint('=== Zone Error ===\n$error\n$stack');
  });
}

class DIYDuolingoApp extends StatelessWidget {
  const DIYDuolingoApp({super.key});

  @override
  Widget build(BuildContext context) {
    // widget 构建失败时显示错误信息，而不是灰色界面
    ErrorWidget.builder = (FlutterErrorDetails details) {
      return Material(
        color: Colors.white,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Text(
              '渲染错误:\n${details.exceptionAsString()}',
              style: const TextStyle(color: Colors.red, fontSize: 14),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    };

    return MaterialApp(
      title: '多多学',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      home: const MainApp(),
    );
  }
}
