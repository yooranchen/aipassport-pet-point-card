import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/app_contact.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/feedback_page.dart';
import 'package:points_pet_card/ui/pages/home_page.dart';
import 'package:points_pet_card/ui/pages/home_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final clipboardTexts = <String>[];
  var clipboardFails = false;

  setUp(() {
    clipboardTexts.clear();
    clipboardFails = false;
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // flutter/platform 走 JSONMethodCodec，不能用 setMockMethodCallHandler。
    messenger.setMockMessageHandler(SystemChannels.platform.name, (data) async {
      final codec = const JSONMethodCodec();
      final call = codec.decodeMethodCall(data);
      if (call.method == 'Clipboard.setData') {
        if (clipboardFails) {
          return codec.encodeErrorEnvelope(
            code: 'clipboard_unavailable',
            message: 'clipboard unavailable',
          );
        }
        final args = call.arguments as Map<Object?, Object?>;
        clipboardTexts.add(args['text'] as String);
      }
      return codec.encodeSuccessEnvelope(null);
    });
  });

  tearDown(() {
    messenger.setMockMessageHandler(SystemChannels.platform.name, null);
  });

  test('反馈邮件链接：收件人、主题与正文都正确编码', () {
    final uri = buildFeedbackMailUri();
    expect(uri.scheme, 'mailto');
    expect(uri.path, AppContact.feedbackEmail);

    final parsed = Uri.parse(uri.toString());
    expect(parsed.queryParameters['subject'], 'AI积分卡 意见反馈');
    expect(parsed.queryParameters['body'], contains('请描述你遇到的问题或建议'));
    expect(parsed.queryParameters['body'], contains(AppContact.versionLabel));
    // 空格与换行必须编码，否则部分邮件客户端会截断正文。
    expect(uri.toString(), isNot(contains(' ')));
    expect(uri.toString(), isNot(contains('\n')));
  });

  test('邮箱格式校验', () {
    expect(isValidEmailAddress('parent@family.cn'), isTrue);
    expect(isValidEmailAddress('  parent@family.cn  '), isTrue);
    expect(isValidEmailAddress('a.b+tag@sub.example.co'), isTrue);
    expect(isValidEmailAddress(''), isFalse);
    expect(isValidEmailAddress('not-an-email'), isFalse);
    expect(isValidEmailAddress('a@b'), isFalse);
    expect(isValidEmailAddress('a b@c.com'), isFalse);
    expect(isValidEmailAddress('a@b..com'), isFalse);
    expect(isValidEmailAddress('.a@b.com'), isFalse);
    expect(isValidEmailAddress('a.@b.com'), isFalse);
    expect(isValidEmailAddress('a@b.com.'), isFalse);
    expect(isValidEmailAddress('a@-b.com'), isFalse);
    expect(isValidEmailAddress('a@b-.com'), isFalse);
    expect(isValidEmailAddress('a,b@c.com'), isFalse);
    expect(isValidEmailAddress('a@@b.com'), isFalse);
    expect(isValidEmailAddress('${'a' * 65}@b.com'), isFalse);
    expect(isValidEmailAddress('a@${'b' * 250}.com'), isFalse);
  });

  test('偏好里已存的非法邮箱会回落到默认邮箱', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'feedback_email': 'bad@@example',
    });
    final prefs = await AppPrefs.load();
    expect(prefs.feedbackEmail, AppContact.feedbackEmail);
    expect(await prefs.saveFeedbackEmail('bad@@example'), isFalse);
    expect(prefs.feedbackEmail, AppContact.feedbackEmail);
  });

  Future<AppPrefs> freshPrefs() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    return AppPrefs.load();
  }

  Future<void> pumpFeedbackPage(
    WidgetTester tester, {
    AppPrefs? prefs,
    FeedbackMailLauncher? launcher,
    Size size = const Size(1170, 2532), // 390×844
    double devicePixelRatio = 3.0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = devicePixelRatio;
    addTearDown(tester.view.reset);

    final resolved = prefs ?? await freshPrefs();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: FeedbackPage(
          prefs: resolved,
          launcher: launcher ?? (_) async => false,
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('意见反馈页展示邮箱，点「复制」写入剪贴板', (tester) async {
    await pumpFeedbackPage(tester);

    expect(find.text('意见反馈'), findsOneWidget);
    expect(find.text('反馈邮箱'), findsOneWidget);
    expect(find.text(AppContact.feedbackEmail), findsOneWidget);
    expect(find.text('修改'), findsOneWidget);
    expect(find.text('发邮件反馈'), findsOneWidget);

    await tester.tap(find.text('复制'));
    await tester.pump();
    expect(clipboardTexts, <String>[AppContact.feedbackEmail]);
    expect(find.text('邮箱已复制'), findsOneWidget);
  });

  testWidgets('剪贴板不可用时给出可手动记录的提示，不抛异常', (tester) async {
    clipboardFails = true;
    await pumpFeedbackPage(tester);

    await tester.tap(find.text('复制'));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(clipboardTexts, isEmpty);
    expect(
      find.text('复制失败，请手动记录邮箱：${AppContact.feedbackEmail}'),
      findsOneWidget,
    );
  });

  testWidgets('可以在 App 内修改反馈邮箱，保存后立即生效并持久化', (tester) async {
    final prefs = await freshPrefs();
    Uri? launched;
    await pumpFeedbackPage(
      tester,
      prefs: prefs,
      launcher: (uri) async {
        launched = uri;
        return true;
      },
    );

    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();
    expect(find.text('修改反馈邮箱'), findsOneWidget);

    // 非法邮箱不会关闭弹窗，并给出错误提示。
    await tester.enterText(find.byType(TextField), 'not-an-email');
    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(find.text('请输入正确的邮箱地址'), findsOneWidget);
    expect(find.text('修改反馈邮箱'), findsOneWidget);

    // 前后带空格会被去掉，保存成功后页面显示新邮箱。
    await tester.enterText(find.byType(TextField), '  parent@family.cn  ');
    await tester.tap(find.text('保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('parent@family.cn'), findsOneWidget);
    expect(find.text('反馈邮箱已修改'), findsOneWidget);
    expect(prefs.feedbackEmail, 'parent@family.cn');

    // 发邮件时使用的也是新邮箱。
    await tester.tap(find.text('发邮件反馈'));
    await tester.pump();
    expect(launched.toString(), startsWith('mailto:parent@family.cn?'));

    // 重新加载偏好并打开页面，之前的修改仍然保留（模拟冷启动）。
    final reloaded = await AppPrefs.load();
    expect(reloaded.feedbackEmail, 'parent@family.cn');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: FeedbackPage(prefs: reloaded, launcher: (_) async => false),
      ),
    );
    await tester.pump();
    expect(find.text('parent@family.cn'), findsOneWidget);
    expect(find.text(AppContact.feedbackEmail), findsNothing);
  });

  testWidgets('修改邮箱后没有邮件 App 时复制的是新邮箱', (tester) async {
    final prefs = await freshPrefs();
    await pumpFeedbackPage(tester, prefs: prefs, launcher: (_) async => false);

    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'new@family.cn');
    await tester.tap(find.text('保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('发邮件反馈'));
    await tester.pump();
    // 上一条「反馈邮箱已修改」提示还在退场，多等一会儿新提示才出来。
    await tester.pump(const Duration(milliseconds: 500));

    expect(clipboardTexts, <String>['new@family.cn']);
    expect(find.text('没有找到邮件 App，已复制邮箱地址'), findsOneWidget);
  });

  Future<(_FailingPrefsStore, AppPrefs)> openFailingPrefs(
    Map<String, Object> values,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final store = _FailingPrefsStore(<String, Object>{
      for (final entry in values.entries) 'flutter.${entry.key}': entry.value,
    });
    SharedPreferencesStorePlatform.instance = store;
    return (store, await AppPrefs.load());
  }

  test('保存反馈邮箱失败时返回 false，并回滚被提前更新的内存缓存', () async {
    final (store, prefs) = await openFailingPrefs(<String, Object>{
      'feedback_email': 'old@family.cn',
    });
    expect(prefs.feedbackEmail, 'old@family.cn');

    // 平台存储返回 false：内存缓存不能留下未落盘的新邮箱。
    store.failSet = true;
    expect(await prefs.saveFeedbackEmail('new@family.cn'), isFalse);
    expect(prefs.feedbackEmail, 'old@family.cn');
    expect((await AppPrefs.load()).feedbackEmail, 'old@family.cn');

    // 恢复后仍可正常保存。
    store.failSet = false;
    expect(await prefs.saveFeedbackEmail('new@family.cn'), isTrue);
    expect(prefs.feedbackEmail, 'new@family.cn');
  });

  test('写入抛异常时返回 false，并回滚内存缓存', () async {
    final (store, prefs) = await openFailingPrefs(<String, Object>{
      'feedback_email': 'old@family.cn',
    });
    store.failSet = true;
    store.throwOnFail = true;

    expect(await prefs.saveFeedbackEmail('new@family.cn'), isFalse);
    expect(prefs.feedbackEmail, 'old@family.cn');
    expect((await AppPrefs.load()).feedbackEmail, 'old@family.cn');
  });

  test('清除自定义邮箱失败时保留原邮箱，不丢失旧值', () async {
    final (store, prefs) = await openFailingPrefs(<String, Object>{
      'feedback_email': 'old@family.cn',
    });
    store.failRemove = true;

    expect(await prefs.saveFeedbackEmail(AppContact.feedbackEmail), isFalse);
    expect(prefs.feedbackEmail, 'old@family.cn');
    expect(await prefs.saveFeedbackEmail(''), isFalse);
    expect(prefs.feedbackEmail, 'old@family.cn');
  });

  testWidgets('保存反馈邮箱失败时保留原邮箱并提示重试', (tester) async {
    final (store, prefs) = await openFailingPrefs(<String, Object>{
      'feedback_email': 'old@family.cn',
    });
    store.failSet = true;
    await pumpFeedbackPage(tester, prefs: prefs);

    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'new@family.cn');
    await tester.tap(find.text('保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('保存失败，请重试'), findsOneWidget);
    expect(find.text('old@family.cn'), findsOneWidget);
    expect(find.text('new@family.cn'), findsNothing);
    expect(prefs.feedbackEmail, 'old@family.cn');
  });

  testWidgets('窄屏与超长邮箱下不溢出，复制使用当前邮箱', (tester) async {
    const longEmail =
        'a-very-long-parent-contact-address@subdomain.example-family.com.cn';
    SharedPreferences.setMockInitialValues(<String, Object>{
      'feedback_email': longEmail,
    });
    final prefs = await AppPrefs.load();

    await pumpFeedbackPage(
      tester,
      prefs: prefs,
      size: const Size(1080, 1920), // 360×640
    );

    expect(tester.takeException(), isNull);
    expect(find.text(longEmail), findsOneWidget);
    expect(find.text('修改'), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);

    await tester.tap(find.text('复制'));
    await tester.pump();
    expect(clipboardTexts, <String>[longEmail]);
  });

  testWidgets('修改邮箱弹窗点「取消」不会改动原邮箱', (tester) async {
    final prefs = await freshPrefs();
    await pumpFeedbackPage(tester, prefs: prefs);

    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'someone@else.com');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(find.text(AppContact.feedbackEmail), findsOneWidget);
    expect(prefs.feedbackEmail, AppContact.feedbackEmail);
  });

  testWidgets('点「发邮件反馈」通过 mailto 链接调起系统邮件 App', (tester) async {
    Uri? launched;
    await pumpFeedbackPage(
      tester,
      launcher: (uri) async {
        launched = uri;
        return true;
      },
    );

    await tester.tap(find.text('发邮件反馈'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(launched, isNotNull);
    expect(
      launched.toString(),
      startsWith('mailto:${AppContact.feedbackEmail}?'),
    );
    expect(Uri.decodeFull(launched.toString()), contains('AI积分卡 意见反馈'));
    expect(clipboardTexts, isEmpty);
  });

  testWidgets('系统没有邮件 App（返回 false）时自动复制邮箱并提示', (tester) async {
    await pumpFeedbackPage(tester, launcher: (_) async => false);

    await tester.tap(find.text('发邮件反馈'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(clipboardTexts, <String>[AppContact.feedbackEmail]);
    expect(find.text('没有找到邮件 App，已复制邮箱地址'), findsOneWidget);
  });

  testWidgets('安卓原生抛 ACTIVITY_NOT_FOUND 时同样走复制兜底', (tester) async {
    await pumpFeedbackPage(
      tester,
      launcher: (_) async => throw PlatformException(
        code: 'ACTIVITY_NOT_FOUND',
        message: 'No Activity found',
      ),
    );

    await tester.tap(find.text('发邮件反馈'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(clipboardTexts, <String>[AppContact.feedbackEmail]);
    expect(find.text('没有找到邮件 App，已复制邮箱地址'), findsOneWidget);
  });

  testWidgets('没有邮件 App 且剪贴板也不可用时提示手动记录邮箱', (tester) async {
    clipboardFails = true;
    await pumpFeedbackPage(tester, launcher: (_) async => false);

    await tester.tap(find.text('发邮件反馈'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(clipboardTexts, isEmpty);
    expect(
      find.text('没有找到邮件 App，请手动记录邮箱：${AppContact.feedbackEmail}'),
      findsOneWidget,
    );
  });

  Future<CardController> pumpHomeShell(
    WidgetTester tester, {
    Size size = const Size(1170, 2532), // 390×844
    double devicePixelRatio = 3.0,
    Map<String, Object> initialPrefs = const <String, Object>{},
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = devicePixelRatio;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(initialPrefs);
    final prefs = await AppPrefs.load();
    final controller = CardController(prefs: prefs);
    await tester.runAsync(() async {
      await controller.enterDemoMode();
      await controller.authenticate('1234', name: '妈妈');
      await controller.refresh();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomeShell(controller: controller),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    return controller;
  }

  Future<ScrollableState> openSettingsSheet(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('settings-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
  }

  testWidgets('首页底部固定显示意见反馈入口，小屏不用滚动也能点到', (tester) async {
    // 360×640 是常见最小屏，首页内容需要滚动，但底部入口固定不随内容滚走。
    final controller =
        await pumpHomeShell(tester, size: const Size(1080, 1920));

    final button = find.byKey(const ValueKey<String>('home-feedback-button'));
    expect(button, findsOneWidget);
    final homeRect = tester.getRect(find.byType(HomePage));
    final buttonRect = tester.getRect(button);
    expect(buttonRect.top, greaterThanOrEqualTo(homeRect.top));
    expect(buttonRect.bottom, lessThanOrEqualTo(homeRect.bottom));
    expect(button.hitTestable(), findsOneWidget);

    final scrollable = tester.state<ScrollableState>(
      find.descendant(
          of: find.byType(HomePage), matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.pixels, 0);
    expect(scrollable.position.maxScrollExtent, greaterThan(0));

    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(find.text('遇到问题或有建议？'), findsOneWidget);
    expect(find.text(AppContact.feedbackEmail), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('打开设置面板不用滚动就能看到意见反馈和全部菜单并进入', (tester) async {
    // 390×844 常规屏。
    final controller = await pumpHomeShell(tester);
    final scrollable = await openSettingsSheet(tester);

    // 不滚动列表，直接能在设置面板里看到意见反馈，底部「关于」也完整露出。
    expect(scrollable.position.maxScrollExtent, 0);
    final entry = find.byKey(const ValueKey<String>('settings-feedback-tile'));
    expect(entry, findsOneWidget);
    expect(tester.getRect(entry).bottom, lessThan(844));
    final about = find.text('关于');
    expect(about, findsOneWidget);
    expect(tester.getRect(about).bottom, lessThan(844));
    expect(
      find.descendant(
        of: entry,
        matching: find.text(AppContact.feedbackEmail),
      ),
      findsOneWidget,
    );

    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.text('遇到问题或有建议？'), findsOneWidget);
    expect(find.text('发邮件反馈'), findsOneWidget);

    // 在 App 内改完邮箱返回设置，设置里显示的也是新邮箱。
    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'owner@family.cn');
    await tester.tap(find.text('保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byIcon(Icons.chevron_left));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await openSettingsSheet(tester);
    expect(find.text('owner@family.cn'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('360×640 小屏加超长邮箱，设置面板也不用滚动且邮箱单行省略', (tester) async {
    // 合法且接近长度上限的邮箱，验证不会被副标题撑高菜单项。
    final longEmail = '${'a' * 64}@${'b' * 63}.${'c' * 63}.${'d' * 50}.com';
    expect(isValidEmailAddress(longEmail), isTrue);

    final controller = await pumpHomeShell(
      tester,
      size: const Size(1080, 1920), // 360×640
      initialPrefs: <String, Object>{'feedback_email': longEmail},
    );
    final scrollable = await openSettingsSheet(tester);

    expect(tester.takeException(), isNull);
    expect(scrollable.position.maxScrollExtent, 0);
    final entry = find.byKey(const ValueKey<String>('settings-feedback-tile'));
    expect(entry, findsOneWidget);
    expect(tester.getRect(entry).height, lessThanOrEqualTo(88));
    final emailText = tester.widget<Text>(
      find.descendant(of: entry, matching: find.text(longEmail)),
    );
    expect(emailText.maxLines, 1);
    expect(emailText.overflow, TextOverflow.ellipsis);

    final about = find.text('关于');
    expect(about, findsOneWidget);
    expect(tester.getRect(entry).bottom, lessThan(640));
    expect(tester.getRect(about).bottom, lessThan(640));

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}

class _FailingPrefsStore extends InMemorySharedPreferencesStore {
  _FailingPrefsStore(super.data) : super.withData();

  bool failSet = false;
  bool failRemove = false;
  bool throwOnFail = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (failSet) {
      if (throwOnFail) throw StateError('setValue failed');
      return false;
    }
    return super.setValue(valueType, key, value);
  }

  @override
  Future<bool> remove(String key) async {
    if (failRemove) {
      if (throwOnFail) throw StateError('remove failed');
      return false;
    }
    return super.remove(key);
  }
}
