import 'package:rover_lua/rover_lua.dart';
import 'package:test/test.dart';

void main() {
  late LuaRuntime rt;
  final messages = <String>[];
  setUp(() {
    messages.clear();
    rt = LuaRuntime(natives: {
      'message': (l, args) {
        messages.add('${args.first}');
        return const [];
      },
      'add': (l, args) => [(args[0] as num) + (args[1] as num)],
      'fail': (l, args) => throw const LuaApiError('nope'),
    }, budgetMillions: 50);
  });
  tearDown(() => rt.close());

  test('runs code and converts values', () {
    expect(rt.run('return 1 + 2, "x", {1, 2, 3}, {a = 1.5}, nil, true'),
        [3, 'x', [1, 2, 3], {'a': 1.5}, null, true]);
  });

  test('natives are callable through the wrapped table', () {
    expect(rt.run('local N = ...; return N.add(2, 40)', args: [rt.wrappedNatives]), [42]);
    expect(() => rt.run('local N = ...; N.fail()', args: [rt.wrappedNatives]),
        throwsA(isA<LuaException>().having((e) => e.message, 'm', contains('nope'))));
  });

  test('print routes to message', () {
    rt.run('print("hello", 42)');
    expect(messages, ['hello\t42']);
  });

  test('sandbox removes io, os.execute, debug, require, loadfile, bytecode', () {
    expect(rt.run('return io, os.execute, debug, require, loadfile, dofile, package, string.dump'),
        [null, null, null, null, null, null, null, null]);
    expect(rt.run('return type(os.time()), (load("return 5"))()'), ['number', 5]);
    expect(() => rt.run('return io.open("/etc/passwd")'), throwsA(isA<LuaException>()));
  });

  test('runaway scripts hit the instruction budget', () {
    expect(() => rt.run('while true do end'),
        throwsA(isA<LuaException>().having((e) => e.message, 'message', contains('instruction budget'))));
    // The runtime remains usable.
    expect(rt.run('return 7'), [7]);
  });

  test('syntax errors are reported', () {
    expect(() => rt.run('return +', name: 'bad'), throwsA(isA<LuaException>().having((e) => e.message, 'm', contains('bad'))));
  });

  test('coroutines yield to Dart and resume with values', () {
    final ref = rt.runForRef('''
      return function(a)
        local b = coroutine.yield({op = "ask", a = a})
        return a + b
      end
    ''');
    final t = rt.newThread(ref);
    final y = t.resume([40]);
    expect(y, isA<ResumeYield>());
    expect((y as ResumeYield).values.single, {'op': 'ask', 'a': 40});
    final done = t.resume([2]);
    expect((done as ResumeDone).values, [42]);
    t.close();
  });

  test('errors inside coroutines include a traceback', () {
    final ref = rt.runForRef('return function() local x = nil; return x.y end');
    final t = rt.newThread(ref);
    expect(() => t.resume(const []), throwsA(isA<LuaException>().having((e) => e.message, 'm', contains('traceback'))));
  });

  test('runaway coroutine hits the budget', () {
    final ref = rt.runForRef('return function() while true do end end');
    final t = rt.newThread(ref);
    expect(() => t.resume(const []), throwsA(isA<LuaException>()));
  });
}
