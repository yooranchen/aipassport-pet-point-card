import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/app_contact.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/feedback_page.dart';
import 'package:points_pet_card/ui/pages/home_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final clipboardTexts = <String>[];
  var clipboardFails = false;

  setUp(() {
    clipboardTexts.clear();
    clipboardFails = false;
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

  Future<void> pumpFeedbackPage(
    WidgetTester tester, {
    FeedbackMailLauncher? launcher,
  }) async {
    tester.view.physicalSize = const Size(1170, 2532); // 390×844
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: launcher == null
            ? const FeedbackPage()
            : FeedbackPage(launcher: launcher),
      ),
    );
    await tester.pump();
  }

  testWidgets('意见反馈页展示邮箱，点「复制」写入剪贴板', (tester) async {
    await pumpFeedbackPage(tester);

    expect(find.text('意见反馈'), findsOneWidget);
    expect(find.text('反馈邮箱'), findsOneWidget);
    expect(find.text(AppContact.feedbackEmail), findsOneWidget);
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

  testWidgets('设置面板里能进入意见反馈', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532); // 390×844
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{});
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

    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 菜单较长，小屏上要先滚动到「意见反馈」。
    final entry = find.text('意见反馈');
    await tester.scrollUntilVisible(
      entry,
      120,
      scrollable: find.byType(Scrollable).last,
    );
    expect(entry, findsOneWidget);
    expect(find.text(AppContact.feedbackEmail), findsOneWidget);

    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.text('遇到问题或有建议？'), findsOneWidget);
    expect(find.text('发邮件反馈'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}
