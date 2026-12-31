import 'package:flutter_test/flutter_test.dart';
import 'package:phone_viewer/main.dart';

void main() {
  testWidgets('Phone viewer renders title and connect button', (WidgetTester tester) async {
    await tester.pumpWidget(const KidsTvGuardPhoneApp());

    expect(find.text('KidsTVGuard Pro'), findsOneWidget);
    expect(find.text('Connect Live'), findsOneWidget);
  });
}
