import 'package:rover_document/rover_document.dart';
import 'package:test/test.dart';

void main() {
  double ev(String s, [Map<String, double> vars = const {}]) => parseExpression(s).eval((n) => vars[n]!);

  test('arithmetic, precedence, power, unary', () {
    expect(ev('1 + 2 * 3'), 7);
    expect(ev('(1 + 2) * 3'), 9);
    expect(ev('2 ^ 3 ^ 2'), 512);
    expect(ev('-2 ^ 2'), 4);
    expect(ev('10 / 4 - .5'), 2);
    expect(ev('1e3 + 2.5E-1'), 1000.25);
  });

  test('functions use degrees; names and pi', () {
    expect(ev('sin(30)'), closeTo(0.5, 1e-12));
    expect(ev('atan2(1, 1)'), closeTo(45, 1e-12));
    expect(ev('max(a, b) + min(a, b)', {'a': 2, 'b': 5}), 7);
    expect(ev('2 * pi'), closeTo(6.283185307, 1e-9));
  });

  test('errors', () {
    expect(() => ev('1 +'), throwsA(isA<ExpressionError>()));
    expect(() => ev('foo(1)'), throwsA(isA<ExpressionError>()));
    expect(() => ev('1 / 0'), throwsA(isA<ExpressionError>()));
    expect(() => ev('(1 + 2'), throwsA(isA<ExpressionError>()));
    expect(() => ev('sqrt(-1)'), throwsA(isA<ExpressionError>()));
  });

  test('parameter sets evaluate in dependency order and detect cycles', () {
    final p = ParameterSet({'width': '100', 'Height': 'width / 2', 'd1': 'height + 5'});
    expect(p.evaluate(), {'width': 100.0, 'Height': 50.0, 'd1': 55.0});
    expect(p.evaluateExpression('d1 * 2'), 110);
    expect(p.wouldCycle('width', 'd1 * 2'), isTrue);
    expect(p.wouldCycle('width', '120'), isFalse);
    p.set('width', 'd1');
    expect(() => p.evaluate(), throwsA(isA<ExpressionError>().having((e) => e.message, 'm', contains('Circular'))));
    expect(p.dependencies('d1'), {'height'});
  });
}
