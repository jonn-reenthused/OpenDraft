import 'dart:math' as math;

/// Error in an expression (syntax, unknown name, cycle, or domain).
class ExpressionError implements Exception {
  final String message;
  const ExpressionError(this.message);
  @override
  String toString() => message;
}

sealed class Expr {
  const Expr();
  double eval(double Function(String name) lookup);
  void names(Set<String> out);
}

final class _Num extends Expr {
  final double v;
  const _Num(this.v);
  @override
  double eval(double Function(String) lookup) => v;
  @override
  void names(Set<String> out) {}
}

final class _Var extends Expr {
  final String name;
  const _Var(this.name);
  @override
  double eval(double Function(String) lookup) => lookup(name);
  @override
  void names(Set<String> out) => out.add(name);
}

final class _Unary extends Expr {
  final Expr a;
  const _Unary(this.a);
  @override
  double eval(double Function(String) lookup) => -a.eval(lookup);
  @override
  void names(Set<String> out) => a.names(out);
}

final class _Bin extends Expr {
  final String op;
  final Expr a, b;
  const _Bin(this.op, this.a, this.b);
  @override
  double eval(double Function(String) lookup) {
    final x = a.eval(lookup), y = b.eval(lookup);
    return switch (op) {
      '+' => x + y,
      '-' => x - y,
      '*' => x * y,
      '/' => y == 0 ? throw const ExpressionError('Division by zero') : x / y,
      _ => math.pow(x, y).toDouble(),
    };
  }

  @override
  void names(Set<String> out) {
    a.names(out);
    b.names(out);
  }
}

final class _Call extends Expr {
  final String fn;
  final List<Expr> args;
  const _Call(this.fn, this.args);

  static const arity = {
    'sin': 1, 'cos': 1, 'tan': 1, 'asin': 1, 'acos': 1, 'atan': 1, 'sqrt': 1, 'abs': 1,
    'round': 1, 'floor': 1, 'ceil': 1, 'ln': 1, 'log': 1, 'exp': 1, 'min': 2, 'max': 2, 'atan2': 2,
  };

  @override
  double eval(double Function(String) lookup) {
    final v = [for (final a in args) a.eval(lookup)];
    double deg(double r) => r * 180 / math.pi;
    double rad(double d) => d * math.pi / 180;
    final r = switch (fn) {
      // Trigonometry uses degrees, as in AutoCAD parameter expressions.
      'sin' => math.sin(rad(v[0])),
      'cos' => math.cos(rad(v[0])),
      'tan' => math.tan(rad(v[0])),
      'asin' => deg(math.asin(v[0])),
      'acos' => deg(math.acos(v[0])),
      'atan' => deg(math.atan(v[0])),
      'atan2' => deg(math.atan2(v[0], v[1])),
      'sqrt' => v[0] < 0 ? throw const ExpressionError('sqrt of a negative number') : math.sqrt(v[0]),
      'abs' => v[0].abs(),
      'round' => v[0].roundToDouble(),
      'floor' => v[0].floorToDouble(),
      'ceil' => v[0].ceilToDouble(),
      'ln' => math.log(v[0]),
      'log' => math.log(v[0]) / math.ln10,
      'exp' => math.exp(v[0]),
      'min' => math.min(v[0], v[1]),
      _ => math.max(v[0], v[1]),
    };
    if (r.isNaN || r.isInfinite) throw ExpressionError('$fn is undefined for these values');
    return r;
  }

  @override
  void names(Set<String> out) {
    for (final a in args) {
      a.names(out);
    }
  }
}

/// Parses arithmetic: numbers, names, `+ - * / ^`, parentheses, functions
/// (`sin(30)`, `max(a, b)`), and `pi`. Trig functions use degrees.
Expr parseExpression(String src) => _Parser(src).parse();

class _Parser {
  final String s;
  int i = 0;
  _Parser(this.s);

  Expr parse() {
    final e = _sum();
    _ws();
    if (i < s.length) throw ExpressionError('Unexpected "${s[i]}" in "$s"');
    return e;
  }

  void _ws() {
    while (i < s.length && s[i].trim().isEmpty) {
      i++;
    }
  }

  bool _eat(String c) {
    _ws();
    if (i < s.length && s[i] == c) {
      i++;
      return true;
    }
    return false;
  }

  Expr _sum() {
    var e = _product();
    while (true) {
      if (_eat('+')) {
        e = _Bin('+', e, _product());
      } else if (_eat('-')) {
        e = _Bin('-', e, _product());
      } else {
        return e;
      }
    }
  }

  Expr _product() {
    var e = _power();
    while (true) {
      if (_eat('*')) {
        e = _Bin('*', e, _power());
      } else if (_eat('/')) {
        e = _Bin('/', e, _power());
      } else {
        return e;
      }
    }
  }

  Expr _power() {
    final base = _unary();
    return _eat('^') ? _Bin('^', base, _power()) : base;
  }

  Expr _unary() {
    if (_eat('-')) return _Unary(_unary());
    if (_eat('+')) return _unary();
    return _atom();
  }

  Expr _atom() {
    _ws();
    if (i >= s.length) throw ExpressionError('Unexpected end of "$s"');
    if (_eat('(')) {
      final e = _sum();
      if (!_eat(')')) throw ExpressionError('Missing ")" in "$s"');
      return e;
    }
    final num = RegExp(r'\d+(\.\d*)?([eE][+-]?\d+)?|\.\d+([eE][+-]?\d+)?').matchAsPrefix(s, i);
    if (num != null) {
      i = num.end;
      return _Num(double.parse(num[0]!));
    }
    final id = RegExp(r'[A-Za-z_][A-Za-z0-9_]*').matchAsPrefix(s, i);
    if (id == null) throw ExpressionError('Unexpected "${s[i]}" in "$s"');
    i = id.end;
    final name = id[0]!;
    if (_eat('(')) {
      final fn = name.toLowerCase();
      final n = _Call.arity[fn];
      if (n == null) throw ExpressionError('Unknown function "$name"');
      final args = <Expr>[];
      if (!_eat(')')) {
        do {
          args.add(_sum());
        } while (_eat(','));
        if (!_eat(')')) throw ExpressionError('Missing ")" after arguments of $name');
      }
      if (args.length != n) throw ExpressionError('$name expects $n argument(s)');
      return _Call(fn, args);
    }
    if (name.toLowerCase() == 'pi') return const _Num(math.pi);
    return _Var(name);
  }
}

/// Evaluates named expressions (user parameters and dimensional
/// constraints) in dependency order. Names are case-insensitive.
class ParameterSet {
  final Map<String, String> _exprs = {};
  final Map<String, String> _display = {};

  ParameterSet([Map<String, String> exprs = const {}]) {
    exprs.forEach(set);
  }

  Iterable<String> get names => _display.values;
  String? expression(String name) => _exprs[name.toLowerCase()];
  bool contains(String name) => _exprs.containsKey(name.toLowerCase());

  void set(String name, String expr) {
    _exprs[name.toLowerCase()] = expr;
    _display[name.toLowerCase()] = name;
  }

  void remove(String name) {
    _exprs.remove(name.toLowerCase());
    _display.remove(name.toLowerCase());
  }

  /// Names referenced by [name]'s expression.
  Set<String> dependencies(String name) {
    final e = _exprs[name.toLowerCase()];
    if (e == null) return const {};
    final out = <String>{};
    parseExpression(e).names(out);
    return {for (final n in out) n.toLowerCase()};
  }

  /// Evaluates every parameter; throws [ExpressionError] on errors or cycles.
  Map<String, double> evaluate() {
    final values = <String, double>{};
    final visiting = <String>{};
    double value(String n) {
      final k = n.toLowerCase();
      final done = values[k];
      if (done != null) return done;
      final src = _exprs[k];
      if (src == null) throw ExpressionError('Unknown parameter "$n"');
      if (!visiting.add(k)) throw ExpressionError('Circular reference involving "${_display[k] ?? n}"');
      final v = parseExpression(src).eval(value);
      visiting.remove(k);
      return values[k] = v;
    }

    for (final k in _exprs.keys) {
      value(k);
    }
    return {for (final e in values.entries) _display[e.key] ?? e.key: e.value};
  }

  /// Evaluates a standalone [expr] against the current parameters.
  double evaluateExpression(String expr) {
    final vals = evaluate();
    final lower = {for (final e in vals.entries) e.key.toLowerCase(): e.value};
    return parseExpression(expr).eval((n) => lower[n.toLowerCase()] ?? (throw ExpressionError('Unknown parameter "$n"')));
  }

  /// Whether setting [name] to [expr] would create a cycle.
  bool wouldCycle(String name, String expr) {
    final copy = ParameterSet()
      .._exprs.addAll(_exprs)
      .._display.addAll(_display)
      ..set(name, expr);
    try {
      copy.evaluate();
      return false;
    } on ExpressionError catch (e) {
      return e.message.startsWith('Circular');
    }
  }

  Map<String, String> toMap() => {for (final e in _exprs.entries) _display[e.key]!: e.value};
}
