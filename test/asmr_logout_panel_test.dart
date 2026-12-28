import 'dart:async';

import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/core/widgets/app_edit_panel.dart';
import 'package:doujin_audio/core/widgets/app_dialog.dart';
import 'package:doujin_audio/core/widgets/app_glass_surface.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'support/asmr_controller_test_fixture.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/features/asmr/application/asmr_api_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_tab.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  testWidgets(
    'ASMR login uses the shared editor in its original overlay',
    (tester) async {
      final controller = _LoginPanelAsmrLibraryController(
        createTestAsmrServices(),
      );
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(() {
        controller.dispose();
        fixture.dispose();
      });
      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      final i18n = fixture.languageProvider;
      final accountButton = find.byTooltip(i18n.tr('asmr_account_menu'));
      await pumpUntilFound(tester, accountButton);
      await tester.tap(accountButton);
      final form = find.byType(AppEditPanelForm);
      await pumpUntilFound(tester, form);
      expect(
        find.ancestor(of: form, matching: find.byType(AppEditPanelSurface)),
        findsOneWidget,
      );
      expect(
        find.ancestor(of: form, matching: find.byType(ScaleTransition)),
        Theme.of(tester.element(form)).platform == TargetPlatform.windows
            ? findsNothing
            : findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('app_overlay_panel_scrim')),
        findsOneWidget,
      );
      final fields = find.descendant(
        of: form,
        matching: find.byType(TextField),
      );
      expect(fields, findsNWidgets(2));
      expect(
        find.descendant(of: form, matching: find.byType(AutofillGroup)),
        findsOneWidget,
      );
      expect(
        tester.widget<TextField>(fields.first).autofillHints,
        contains(AutofillHints.username),
      );
      expect(
        tester.widget<TextField>(fields.last).autofillHints,
        contains(AutofillHints.password),
      );
      expect(
        tester.widget<TextField>(fields.first).textInputAction,
        TextInputAction.next,
      );
      expect(tester.widget<TextField>(fields.last).obscureText, isTrue);
      expect(tester.widget<AppEditPanelForm>(form).onSubmit, isNull);

      await tester.enterText(fields.first, '   ');
      await tester.enterText(fields.last, 'secret');
      await tester.pump();
      expect(tester.widget<AppEditPanelForm>(form).onSubmit, isNull);

      await tester.enterText(fields.first, '  alice  ');
      await tester.enterText(fields.last, 'secret');
      await tester.pump();
      expect(tester.widget<AppEditPanelForm>(form).onSubmit, isNotNull);
      await tester.tap(find.byTooltip(i18n.tr('show_password')));
      await tester.pump();
      expect(tester.widget<TextField>(fields.last).obscureText, isFalse);
      final password = tester.widget<TextField>(fields.last).controller!;
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(controller.loginAttempt, ('  alice  ', 'secret'));
      expect(tester.widget<AppEditPanelForm>(form).onCancel, isNull);
      expect(tester.widget<AppEditPanelForm>(form).onSubmit, isNull);
      expect(tester.widget<TextField>(fields.last).enabled, isFalse);
      controller.login.complete();
      final logout = find.text(i18n.tr('asmr_logout_action'));
      await pumpUntilFound(tester, logout);
      expect(password.text, isEmpty);
      await tester.pumpAndSettle();
      await tester.tap(logout);
      await pumpUntilFound(tester, find.text(i18n.tr('asmr_logout_confirm_title')));
      await tester.pumpAndSettle();
      await tester.tap(logout);
      await pumpUntilFound(tester, fields.last);
      final afterLogout = tester.widget<TextField>(fields.last);
      expect(afterLogout.controller!.text, isEmpty);
      expect(afterLogout.obscureText, isTrue);
      expect(tester.widget<AppEditPanelForm>(form).onSubmit, isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets('ASMR logout failure restores the action and shows feedback', (
    tester,
  ) async {
    final controller = _LogoutFailureAsmrLibraryController(
      createTestAsmrServices(),
    );
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(() {
      controller.dispose();
      fixture.dispose();
    });

    await tester.pumpWidget(
      fixture.build(
        const AsmrTab(),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      ),
    );
    final i18n = fixture.languageProvider;
    final accountButton = find.byTooltip(i18n.tr('asmr_account_menu'));
    await pumpUntilFound(tester, accountButton);
    await tester.tap(accountButton);
    await pumpUntilFound(tester, find.text(i18n.tr('asmr_logout_action')));
    final panelSurface = find.byKey(const ValueKey('asmr_panel_surface'));
    final panelGlass = find
        .descendant(of: panelSurface, matching: find.byType(AppGlassSurface))
        .first;
    final glass = tester.widget<AppGlassSurface>(panelGlass);
    final surfaceContext = tester.element(panelGlass);
    expect(glass.enabled, isFalse);
    expect(glass.backgroundColor.a, 1);
    final panelBorderBox = find
        .descendant(
          of: panelSurface,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.position == DecorationPosition.foreground,
          ),
        )
        .first;
    final borderDecoration =
        tester.widget<DecoratedBox>(panelBorderBox).decoration as BoxDecoration;
    expect(
      borderDecoration.border,
      Border.all(
        color: appOverlayBorderColor(
          Theme.of(surfaceContext).colorScheme,
          AppDesignTokens.of(surfaceContext),
          elevated: true,
        ),
      ),
    );
    expect(
      find.ancestor(of: panelSurface, matching: find.byType(ScaleTransition)),
      findsOneWidget,
    );
    final logoutFinder = find
        .ancestor(
          of: find.text(i18n.tr('asmr_logout_action')),
          matching: find.byType(TextButton),
        )
        .first;
    final syncFinder = find
        .ancestor(
          of: find.text(i18n.tr('asmr_account_sync_now')),
          matching: find.byType(FilledButton),
        )
        .first;
    expect(
      tester
          .widget<TextButton>(logoutFinder)
          .style
          ?.minimumSize
          ?.resolve(const <WidgetState>{}),
      const Size(56, 40),
    );
    expect(
      tester
          .widget<FilledButton>(syncFinder)
          .style
          ?.minimumSize
          ?.resolve(const <WidgetState>{}),
      const Size(64, 40),
    );
    expect(
      tester.getSize(logoutFinder).height,
      tester.getSize(syncFinder).height,
    );
    final statusCard = find.descendant(
      of: panelGlass,
      matching: find.ancestor(
        of: find.text(i18n.tr('asmr_account_sync_done')),
        matching: find.byType(DecoratedBox),
      ),
    );
    expect(statusCard, findsOneWidget);
    expect(
      find.descendant(of: statusCard, matching: find.byType(Divider)),
      findsNWidgets(2),
    );
    expect(
      tester
          .widget<Text>(find.text(i18n.tr('asmr_account_sync_done')))
          .style
          ?.color,
      AppDesignTokens.of(surfaceContext).success,
    );
    for (final label in [
      i18n.tr('asmr_logged_in_as', {'name': 'alice'}),
      i18n.tr('asmr_account_not_synced'),
      i18n.tr('asmr_account_sync_done'),
    ]) {
      final status = find.text(label);
      expect(status, findsOneWidget);
      expect(find.descendant(of: statusCard, matching: status), findsOneWidget);
    }

    await tester.tap(find.text(i18n.tr('asmr_logout_action')));
    await pumpUntilFound(
      tester,
      find.text(i18n.tr('asmr_logout_confirm_title')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AppModalBackground), findsOneWidget);
    expect(panelSurface, findsNothing);
    await tester.tap(find.text(i18n.tr('asmr_logout_action')));
    await pumpUntilFound(
      tester,
      find.textContaining(i18n.tr('operation_failed_retry')),
    );

    final logoutButton = tester.widget<TextButton>(
      find
          .ancestor(
            of: find.text(i18n.tr('asmr_logout_action')),
            matching: find.byType(TextButton),
          )
          .first,
    );
    expect(controller.logoutAttempts, 1);
    expect(logoutButton.onPressed, isNotNull);
  });

  testWidgets(
    'Windows ASMR account logout button highlights and keeps its size',
    (tester) async {
      final controller = _LogoutFailureAsmrLibraryController(
        createTestAsmrServices(),
      );
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(() {
        controller.dispose();
        fixture.dispose();
      });

      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      final i18n = fixture.languageProvider;
      final accountButton = find.byTooltip(i18n.tr('asmr_account_menu'));
      await tester.pumpAndSettle();
      await tester.tap(accountButton);
      final logoutText = find.text(i18n.tr('asmr_logout_action'));
      await pumpUntilFound(tester, logoutText);

      final logoutFinder = find
          .ancestor(of: logoutText, matching: find.byType(TextButton))
          .first;
      final restColor = DefaultTextStyle.of(
        tester.element(logoutText),
      ).style.color;
      final logoutMaterial = find.descendant(
        of: logoutFinder,
        matching: find.byType(Material),
      );
      final restBackground = tester.widget<Material>(logoutMaterial).color;

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      await mouse.moveTo(tester.getCenter(logoutFinder));
      await tester.pumpAndSettle();

      double readScale() => tester
          .widgetList<Transform>(
            find.ancestor(of: logoutText, matching: find.byType(Transform)),
          )
          .where((t) => !t.transformHitTests)
          .fold<double>(1.0, (p, t) => p * t.transform.entry(0, 0));

      expect(readScale(), closeTo(1.0, 0.001));
      expect(
        DefaultTextStyle.of(tester.element(logoutText)).style.color,
        isNot(equals(restColor)),
      );
      expect(tester.widget<Material>(logoutMaterial).color, restBackground);

      await mouse.down(tester.getCenter(logoutFinder));
      await tester.pumpAndSettle();
      expect(readScale(), 1.0);
      await mouse.up();
      await tester.pumpAndSettle();
      await mouse.removePointer();
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'expired ASMR session switches primary action to relogin with prefilled username and pending badge shows warning dot',
    (tester) async {
      final controller = _ExpiredSyncAsmrLibraryController(
        createTestAsmrServices(),
      );
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(() {
        controller.dispose();
        fixture.dispose();
      });

      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      final i18n = fixture.languageProvider;
      final accountButton = find.byTooltip(i18n.tr('asmr_account_menu'));
      await pumpUntilFound(tester, accountButton);
      expect(
        find.byKey(const ValueKey('asmr_account_status_error')),
        findsOneWidget,
      );

      await tester.tap(accountButton);
      final reloginButton = find.byKey(
        const ValueKey('asmr_account_relogin_button'),
      );
      await pumpUntilFound(tester, reloginButton);
      expect(find.text(i18n.tr('asmr_relogin')), findsOneWidget);

      await tester.tap(reloginButton);
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      expect(tester.widget<TextField>(fields.first).controller?.text, 'alice');

      // Pending state shows warning badge when not failed.
      controller.syncState = const AsmrSyncViewState(
        phase: AsmrSyncPhase.idle,
        lastSyncAt: null,
        pendingCount: 2,
        lastError: null,
        revision: 2,
      );
      controller.notifyListeners();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('asmr_account_status_pending')),
        findsOneWidget,
      );
    },
    variant: kBothPlatforms,
  );
}

class _ExpiredSyncAsmrLibraryController
    extends _LogoutFailureAsmrLibraryController {
  _ExpiredSyncAsmrLibraryController(super.services);

  AsmrSyncViewState syncState = const AsmrSyncViewState(
    phase: AsmrSyncPhase.failed,
    lastSyncAt: null,
    pendingCount: 0,
    lastError: AsmrApiException('Unauthorized', statusCode: 401),
    revision: 1,
  );

  @override
  AsmrSyncViewState get syncViewState => syncState;
}

class _LoginPanelAsmrLibraryController
    extends LoadedEmptyAsmrLibraryController {
  _LoginPanelAsmrLibraryController(super.services);

  final login = Completer<void>();
  (String, String)? loginAttempt;

  @override
  bool isAsmrAccountLoggedIn = false;

  @override
  AsmrAuthViewState get authViewState => AsmrAuthViewState(
    isLoggedIn: isAsmrAccountLoggedIn,
    isRestoring: false,
    userName: '',
    revision: 0,
  );

  @override
  Future<void> loginAsmrAccount(String name, String password) {
    loginAttempt = (name, password);
    return login.future.then((_) {
      isAsmrAccountLoggedIn = true;
      notifyListeners();
    });
  }

  @override
  Future<void> logoutAsmrAccount() async {
    isAsmrAccountLoggedIn = false;
    notifyListeners();
  }
}

class _LogoutFailureAsmrLibraryController
    extends LoadedEmptyAsmrLibraryController {
  _LogoutFailureAsmrLibraryController(super.services);

  int logoutAttempts = 0;

  @override
  bool get isAsmrAccountLoggedIn => true;

  @override
  AsmrAuthViewState get authViewState => const AsmrAuthViewState(
    isLoggedIn: true,
    isRestoring: false,
    userName: 'alice',
    revision: 0,
  );

  @override
  Future<void> refreshCategory(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) async {}

  @override
  Future<void> syncAsmrAccount({bool force = false}) async {}

  @override
  Future<void> logoutAsmrAccount() async {
    logoutAttempts++;
    throw StateError('simulated logout failure');
  }
}
