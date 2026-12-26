import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import '../features/home/home_screen.dart';
import '../features/deck/deck_list_screen.dart';
import 'core/providers/providers.dart';
import '../features/ingestion/ingestion_screen.dart';

class MainApp extends ConsumerStatefulWidget {
  const MainApp({super.key});

  @override
  ConsumerState<MainApp> createState() => _MainAppState();
}

class _MainAppState extends ConsumerState<MainApp> with WidgetsBindingObserver {
  int _currentIndex = 0;
  StreamSubscription? _sharingSubscription;

  final _screens = const [
    HomeScreen(),
    DeckListScreen(),
    WrongScreen(),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.read(deckOperationsProvider).flush();
    _initSharingIntent();
  }

  void _initSharingIntent() {
    try {
      // 处理 APP 通过分享启动时的内容(文本和图片)
      ReceiveSharingIntent.instance
          .getInitialMedia()
          .then((List<SharedMediaFile> files) {
        if (files.isNotEmpty) {
          _handleSharedFiles(files);
        }
        ReceiveSharingIntent.instance.reset();
      }).catchError((_) {});

      // 监听 APP 运行时的分享事件
      _sharingSubscription = ReceiveSharingIntent.instance
          .getMediaStream()
          .listen((List<SharedMediaFile> files) {
        if (files.isNotEmpty) {
          _handleSharedFiles(files);
        }
      }, onError: (_) {});
    } catch (e) {
      // release 模式下初始化失败时静默处理，不影响正常渲染
    }
  }

  void _handleSharedFiles(List<SharedMediaFile> files) {
    if (!mounted) return;
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => IngestionScreen(shared: files)));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.invalidate(dueQuestionsProvider);
      ref.read(deckOperationsProvider).flush();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sharingSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: _screens,
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _currentIndex,
        onTap: (index) => setState(() => _currentIndex = index),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.home_outlined),
            activeIcon: Icon(Icons.home),
            label: '复习',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.library_books_outlined),
            activeIcon: Icon(Icons.library_books),
            label: '材料库',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.bookmark_outline),
            activeIcon: Icon(Icons.bookmark),
            label: '错题本',
          ),
        ],
      ),
    );
  }
}
