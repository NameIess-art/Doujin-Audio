import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/widgets/operation_feedback.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'operation feedback floats at the header and keeps retry on $platform',
      (tester) async {
        var retries = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  AppOperationFeedback(
                    message: 'Loading failed',
                    actionLabel: 'Retry',
                    onAction: () => retries++,
                  ),
                  const SizedBox(key: ValueKey('content'), height: 100),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(find.byKey(const ValueKey('content'))).dy, 0);
        final surface = find.byType(AppFeedbackSurface);
        expect(surface, findsOneWidget);
        expect(tester.getTopLeft(surface).dy, lessThan(100));
        await tester.tap(find.text('Retry'));
        expect(retries, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(find.byType(AppFeedbackSurface), findsNothing);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets(
    'hidden operations do not show and removing them preserves newer feedback',
    (tester) async {
      var active = false;
      late StateSetter update;
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              pageContext = context;
              return Scaffold(
                body: AppOperationFeedback(
                  message: 'Importing',
                  active: active,
                  persistent: true,
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AppFeedbackSurface), findsNothing);
      update(() => active = true);
      await tester.pumpAndSettle();
      expect(find.text('Importing'), findsOneWidget);
      showAppSnackBar(pageContext, 'Import complete');
      update(() => active = false);
      await tester.pumpAndSettle();
      expect(find.text('Import complete'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('empty state remains usable with large text', (tester) async {
    var actionCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 568),
            textScaler: TextScaler.linear(2),
          ),
          child: Scaffold(
            body: AppEmptyState(
              icon: Icons.search_off_rounded,
              title: 'No matching results',
              message: 'Try another search term or clear this search.',
              actionLabel: 'Clear search',
              actionIcon: Icons.clear_rounded,
              onAction: () => actionCount++,
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Clear search'));
    expect(actionCount, 1);
  });
}
