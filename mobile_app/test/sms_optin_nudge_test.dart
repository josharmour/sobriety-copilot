import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sobriety_copilot_mobile/features/daily/sms_subscription_sheet.dart';
import 'package:sobriety_copilot_mobile/theme/tokens.dart';

import 'day_home_test.dart' as home;

void main() {
  test('isLocalSmsSubscriptionEnabled reflects stored enabled flag', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    expect(isLocalSmsSubscriptionEnabled(prefs), isFalse);

    await prefs.setString(
      'sc_sms_subscription_v1',
      jsonEncode({'enabled': true, 'delivery_time': '07:00'}),
    );
    expect(isLocalSmsSubscriptionEnabled(prefs), isTrue);

    await prefs.setString(
      'sc_sms_subscription_v1',
      jsonEncode({'enabled': false}),
    );
    expect(isLocalSmsSubscriptionEnabled(prefs), isFalse);
  });

  testWidgets('SmsOptInNudgeCard renders copy and triggers callbacks', (
    tester,
  ) async {
    var setupTapped = 0;
    var dismissTapped = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: Scaffold(
          body: SmsOptInNudgeCard(
            onSetup: () => setupTapped++,
            onDismiss: () => dismissTapped++,
          ),
        ),
      ),
    );

    expect(find.text("Get today's Daily Reflection by text"), findsOneWidget);
    expect(find.text('Set up daily text'), findsOneWidget);

    await tester.tap(find.text('Set up daily text'));
    await tester.tap(find.byTooltip('Dismiss'));
    expect(setupTapped, 1);
    expect(dismissTapped, 1);
  });

  testWidgets('ChatScreen shows SMS opt-in card after first reply and dismisses cleanly', (
    tester,
  ) async {
    await home.harness(tester);
    final prefs = await SharedPreferences.getInstance();

    expect(find.byKey(const ValueKey('sms-optin-nudge-card')), findsNothing);

    await tester.enterText(
      find.byType(TextField),
      "What is today's Daily Reflection?",
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();

    final card = find.byKey(const ValueKey('sms-optin-nudge-card'));
    expect(card, findsOneWidget);

    await tester.ensureVisible(find.byTooltip('Dismiss'));
    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pumpAndSettle();

    expect(card, findsNothing);
    expect(prefs.getBool(kSmsNudgeDismissedKey), isTrue);
  });

  testWidgets('ChatScreen hides SMS opt-in card when already subscribed', (
    tester,
  ) async {
    await home.harness(
      tester,
      initialPreferences: {
        'sc_sms_subscription_v1': jsonEncode({'enabled': true}),
      },
    );

    await tester.enterText(
      find.byType(TextField),
      'What does the Big Book say about fear?',
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('sms-optin-nudge-card')), findsNothing);
  });
}
