import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/app.dart';
import 'package:points_pet_card/core/app_contact.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/home_shell.dart';
import 'package:points_pet_card/ui/widgets/app_contact_block.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('aipassport/points');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];

  void mockNativeChannel() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'bleStatus':
          return 'unauthorized';
        case 'takeLaunchUri':
          return null;
        default:
          return null;
      }
    });
  }

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('隐私同意默认未完成，同意后跨加载保持', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();

    expect(prefs.hasPrivacyConsent, isFalse);
    expect(await prefs.acceptPrivacyConsent(), isTrue);
    expect(prefs.hasPrivacyConsent, isTrue);

    final reloaded = await AppPrefs.load();
    expect(reloaded.hasPrivacyConsent, isTrue);
  });

  testWidgets('首次启动先显示隐私弹窗，同意后才进入连接页', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    mockNativeChannel();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();

    await tester.pumpWidget(PointsApp(prefs: prefs));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('欢迎使用 AI积分卡'), findsOneWidget);
    expect(find.text(AppContact.developerLabel), findsOneWidget);
    expect(find.text(AppContact.feedbackEmail), findsOneWidget);
    expect(find.text(AppContact.pgyerLabel), findsNothing);
    expect(find.text(AppContact.githubLabel), findsOneWidget);
    final emailValue = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('contact-email-row')),
        matching: find.text(AppContact.feedbackEmail),
      ),
    );
    final githubValue = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('contact-github-row')),
        matching: find.text(AppContact.githubLabel),
      ),
    );
    expect(emailValue.maxLines, 2);
    expect(emailValue.overflow, TextOverflow.ellipsis);
    expect(githubValue.maxLines, 2);
    expect(githubValue.overflow, TextOverflow.ellipsis);
    expect(find.text('连接孩子的积分卡'), findsNothing);
    expect(calls, isNot(contains('bleStatus')));

    await tester.tap(find.text('查看隐私政策'));
    await tester.pumpAndSettle();
    expect(find.text('AI积分卡家长端隐私政策'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.chevron_left));
    await tester.pumpAndSettle();
    expect(find.text('欢迎使用 AI积分卡'), findsOneWidget);

    await tester.tap(find.text('关于我们'));
    await tester.pumpAndSettle();
    expect(find.text('关于 AI积分卡'), findsOneWidget);
    expect(find.text(AppContact.developerLabel), findsWidgets);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('欢迎使用 AI积分卡'), findsOneWidget);

    await tester.tap(find.text('同意并继续'));
    await tester.pumpAndSettle();

    expect(prefs.hasPrivacyConsent, isTrue);
    expect(find.text('连接孩子的积分卡'), findsOneWidget);
    expect(calls, contains('bleStatus'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('设置里的「关于」弹窗展示联系信息并可进入隐私政策', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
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
    await tester.tap(find.byKey(const ValueKey<String>('settings-about-tile')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('关于 AI积分卡'), findsOneWidget);
    expect(find.text(AppContact.developerLabel), findsOneWidget);
    expect(find.text(AppContact.feedbackEmail), findsOneWidget);
    expect(find.text(AppContact.pgyerLabel), findsOneWidget);
    expect(find.text(AppContact.githubLabel), findsOneWidget);

    await tester.tap(find.text('隐私政策'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('AI积分卡家长端隐私政策'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('点击 GitHub 行会用仓库地址跳转到外部浏览器', (tester) async {
    final opened = <Uri>[];

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: AppContactBlock(
            launcher: (uri) async {
              opened.add(uri);
              return true;
            },
          ),
        ),
      ),
    );

    final github = find.byKey(const ValueKey<String>('contact-github-row'));
    final githubText = tester.widget<Text>(
      find.descendant(
        of: github,
        matching: find.text(AppContact.githubLabel),
      ),
    );
    expect(githubText.style?.decoration, TextDecoration.underline);

    await tester.tap(github);
    await tester.pump();

    expect(opened, <Uri>[Uri.parse(AppContact.githubUrl)]);
  });

  testWidgets('点击蒲公英下载行会跳转到蒲公英安装页', (tester) async {
    final opened = <Uri>[];

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: AppContactBlock(
            showPgyerDownload: true,
            launcher: (uri) async {
              opened.add(uri);
              return true;
            },
          ),
        ),
      ),
    );

    final pgyer = find.byKey(const ValueKey<String>('contact-pgyer-row'));
    final pgyerText = tester.widget<Text>(
      find.descendant(
        of: pgyer,
        matching: find.text(AppContact.pgyerLabel),
      ),
    );
    expect(pgyerText.style?.decoration, TextDecoration.underline);

    await tester.tap(pgyer);
    await tester.pump();

    expect(opened, <Uri>[Uri.parse(AppContact.pgyerUrl)]);
    expect(AppContact.pgyerUrl, 'https://www.pgyer.com/aijifenka');
  });
}
