import 'package:flutter_test/flutter_test.dart';
import 'package:tv_client/main.dart';

void main() {
  testWidgets('TV client renders main title and start button', (WidgetTester tester) async {
    await tester.pumpWidget(const KidsTvGuardTvApp());

    expect(find.text('KidsTVGuard TV Pro'), findsOneWidget);
    expect(find.text('Start TV Guard & Cast'), findsOneWidget);
    expect(find.text('Stop TV Guard'), findsOneWidget);
  });
}
