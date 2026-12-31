import 'package:flutter_test/flutter_test.dart';
import 'package:phone_viewer/main.dart';

void main() {
  testWidgets('Phone viewer renders title, scan button, and controls', (WidgetTester tester) async {
    await tester.pumpWidget(const KidsTvGuardPhoneApp());

    expect(find.text('KidsTVGuard Parent'), findsOneWidget);
    expect(find.text('Connect Live'), findsOneWidget);
    expect(find.text('Scan'), findsOneWidget);
    expect(find.text('Lock TV Now'), findsOneWidget);
  });
}
