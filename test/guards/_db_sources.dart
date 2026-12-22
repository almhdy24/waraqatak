import 'dart:io';
import 'package:path/path.dart' as p;

const helper = 'lib/database/database_helper.dart';
const ledger = 'lib/services/accounting/stock_ledger.dart';
const costing = 'lib/services/inventory_costing_service.dart';
const repair = 'lib/services/database_repair_service.dart';

void check(bool ok, String reason) {
  if (!ok) throw StateError(reason);
}

void filesOnly(Iterable<String> paths) {
  for (final path in paths) {
    check(path.endsWith('.dart') && File(path).existsSync(), path);
  }
}

Iterable<String> sources(String root) => Directory(root)
    .listSync(recursive: true)
    .whereType<File>()
    .map((f) => p.posix.normalize(f.path.replaceAll('\\', '/')))
    .where((s) => s.endsWith('.dart'));

// Lightweight lexical scanner. Preserve literals for SQL and API defaults.
// Interpolation expressions are code and must remain visible to call scans.
class Tokens {
  final String source;
  final t = <String>[];
  final pair = <int, int>{};
  final offsets = <int>[];
  int pos = 0;
  static final token = RegExp(
    r'''\s+|//[^\n]*|/\*|r?(?:'{3}|"{3}|'|")|[\w$]+|=>|&&|\|\||==|!=|.''',
    dotAll: true,
  );
  Tokens(this.source) {
    scan(false);
    final stack = <int>[];
    const close = {'(': ')', '[': ']', '{': '}'};
    for (var i = 0; i < t.length; i++) {
      if (close.containsKey(t[i])) stack.add(i);
      if (close.containsValue(t[i])) {
        final j = stack.removeLast();
        check(close[t[j]] == t[i], 'Unbalanced at ${offsets[i]}');
        pair[i] = j;
        pair[j] = i;
      }
    }
    check(stack.isEmpty, 'Unterminated group');
  }
  void add(int start) {
    offsets.add(start);
    t.add(source.substring(start, pos));
  }

  void scan(bool interpolation) {
    var depth = 0;
    while (pos < source.length) {
      var start = pos;
      final word = token.matchAsPrefix(source, pos)![0]!;
      pos += word.length;
      if (word.trim().isEmpty || word.startsWith('//')) continue;
      if (word == '/*') {
        var n = 1;
        while (n > 0) {
          if (source.startsWith('/*', pos)) {
            n++;
            pos += 2;
          } else if (source.startsWith('*/', pos)) {
            n--;
            pos += 2;
          } else {
            pos++;
          }
          check(pos <= source.length, 'Unterminated comment');
        }
        continue;
      }
      if (word.endsWith("'") || word.endsWith('"')) {
        final raw = word.startsWith('r');
        final quote = raw ? word.substring(1) : word;
        while (!source.startsWith(quote, pos)) {
          check(pos < source.length, 'Unterminated string at $start');
          if (!raw && source.startsWith(r'\', pos)) {
            pos += 2;
          } else if (!raw && source.startsWith(r'${', pos)) {
            pos++;
            add(start);
            add(pos++);
            scan(true);
            start = pos;
          } else {
            pos++;
          }
        }
        pos += quote.length;
      }
      add(start);
      if (word == '{') depth++;
      if (word == '}' && --depth < 0 && interpolation) return;
    }
  }

  String code(int start, int end) => t.sublist(start, end).join(' ');
  String raw(int start, int end) =>
      source.substring(offsets[start], offsets[end - 1] + t[end - 1].length);
  bool at(int i, String words) =>
      i >= 0 &&
      i + words.split(' ').length <= t.length &&
      code(i, i + words.split(' ').length) == words;

  // Traverse declaration level only. Skip balanced records, argument lists,
  // collections and bodies. An initializer or arrow ends at a top-level ;.
  Iterable<Member> members([
    int from = 0,
    int? until,
    String owner = '',
  ]) sync* {
    var start = from;
    var assigned = false;
    int? arrow;
    int? params;
    for (var i = from; i < (until ?? t.length); i++) {
      final s = t[i];
      if (s == '=') assigned = true;
      if (s == '=>' && !assigned) arrow ??= i;
      if (s == '(' && !assigned && arrow == null) params = i;
      if (s == ';' || (s == '{' && !assigned && arrow == null)) {
        final end = pair[i] ?? i;
        final header = t.sublist(start, arrow ?? i);
        if (header.contains('class') && s == '{') {
          yield* members(i + 1, end, header[header.indexOf('class') + 1]);
        } else if (header.isNotEmpty &&
            !const {
              'import',
              'export',
              'part',
              'library',
            }.contains(header.first)) {
          final body = arrow ?? i;
          var nameIndex = assigned
              ? start + header.indexOf('=') - 1
              : (params ?? body) - 1;
          if (!assigned && header.contains('get')) {
            nameIndex = start + header.indexOf('get') + 1;
          }
          if (t[nameIndex] == '>') {
            var depth = 1;
            while (depth > 0) {
              nameIndex--;
              if (t[nameIndex] == '>') depth++;
              if (t[nameIndex] == '<') depth--;
            }
            nameIndex--;
          }
          yield Member(this, owner, t[nameIndex], start, body, end);
        }
        i = end;
        start = i + 1;
        assigned = false;
        arrow = null;
        params = null;
      } else if (pair.containsKey(i)) {
        i = pair[i]!;
      }
    }
  }
}

class Member {
  final Tokens file;
  final String owner, name;
  final int start, body, end;
  Member(this.file, this.owner, this.name, this.start, this.body, this.end);
  String get signature =>
      file.code(start, body).replaceFirst(RegExp(r' async$'), '');
  bool contains(int i) => body < i && i < end;
}

class DbSources {
  final files = <String, Tokens>{};
  final library = <String>{helper};
  final methods = <String, List<Member>>{};
  DbSources([Map<String, String> changes = const {}]) {
    Tokens read(String path) => files.putIfAbsent(
      path,
      () => Tokens(changes[path] ?? File(path).readAsStringSync()),
    );
    final h = read(helper);
    for (var i = 0; i < h.t.length; i++) {
      if (h.t[i] != 'part') continue;
      final uri = h.t[i + 1];
      check(uri.startsWith("'") || uri.startsWith('"'), 'Unresolved part $uri');
      final path = uri.substring(1, uri.length - 1);
      library.add(
        p.posix.normalize(
          path.startsWith('package:warqatek/')
              ? path.replaceFirst('package:warqatek/', 'lib/')
              : p.posix.join(p.posix.dirname(helper), path),
        ),
      );
    }
    for (final path in {
      ...library,
      ...sources('lib/database'),
      ...changes.keys,
    }) {
      for (final m in read(path).members()) {
        (methods[m.name] ??= []).add(m);
      }
    }
  }
  Member one(String name) {
    final matches = methods[name] ?? [];
    check(
      matches.length == 1 &&
          library.any((p) => files[p] == matches.single.file),
      'Missing or ambiguous $name',
    );
    return matches.single;
  }

  Iterable<String> get allPaths => {...sources('lib'), ...files.keys};
  Tokens read(String path) =>
      files[path] ?? Tokens(File(path).readAsStringSync());
}

// A stable fingerprint of the reviewed source, independent of file offsets.
String fingerprint(String value) {
  var h = 2166136261;
  for (final c in value.codeUnits) {
    h = ((h ^ c) * 16777619) & 0xffffffff;
  }
  return h.toRadixString(16);
}

const movement = '_insertStockMovement';
const delta = '_applyDocumentEditStockDeltas';
const edit = 'updateDocumentWithItems';
const validator = '_assertSaleStockAvailable';

void guardEdit(DbSources db) {
  for (final name in [edit, delta, movement]) {
    final m = db.one(name);
    check(
      m.owner == 'DatabaseHelper' &&
          m.signature.startsWith('Future < void > $name ('),
      name,
    );
  }
  check(
    db
        .one('deleteDocument')
        .signature
        .startsWith('Future < int > deleteDocument ('),
    'Missing delete',
  );
  // Service members outside the database library that reach the stock
  // writer. The edit path must not call them, whatever the context.
  final services = <(String, String)>{};
  for (final path in db.allPaths) {
    if (db.library.contains(path)) continue;
    final source = db.files[path]?.source ?? File(path).readAsStringSync();
    if (!source.contains('StockLedger')) continue;
    final f = db.files[path] ?? Tokens(source);
    for (final m in f.members()) {
      for (var i = m.body; i < m.end; i++) {
        if (f.at(i, 'StockLedger . record')) {
          services.add((m.owner, m.name));
          break;
        }
      }
    }
  }
  check(
    services.contains(('InventoryCostingService', 'onStockAdjusted')),
    'Service writer discovery',
  );
  // A delegate reached on the draft path must be checked again if an
  // issued document can reach it. Only the delta routine sets inDelta.
  final visited = <(String, bool, bool, bool)>{};
  var issues = 0, deltas = 0;
  void walk(String name, bool issue, bool inDelta, bool issuedContext) {
    if (!visited.add((name, issue, inDelta, issuedContext))) return;
    final m = db.one(name);
    final f = m.file;
    final t = f.t;
    final issuance = <int>[], issued = <int>[];
    for (var i = m.body + 1; i < m.end; i++) {
      if (t[i] == 'if') {
        final close = f.pair[i + 1]!;
        final condition = f.code(i + 2, close);
        if (t[close + 1] == '{') {
          if (condition == '! oldWasIssued && newIsIssued') {
            issuance.add(f.pair[close + 1]!);
          }
          if (condition == 'oldWasIssued && newIsIssued') {
            issued.add(f.pair[close + 1]!);
          }
        }
      }
      final call = t[i];
      if (call == 'record' && t[i - 2] == 'StockLedger') {
        throw StateError('$name bypasses stock writer');
      }
      if (i + 2 < m.end &&
          t[i + 1] == '.' &&
          services.contains((call, t[i + 2]))) {
        throw StateError('$name bypasses stock writer via $call');
      }
      if (!db.methods.containsKey(call)) continue;
      var next = i + 1;
      if (t[next] == '<') {
        var depth = 1;
        while (depth > 0 && ++next < m.end) {
          if (t[next] == '<') depth++;
          if (t[next] == '>') depth--;
        }
        next++;
      }
      if (next >= m.end || t[next] != '(') {
        check(![movement, delta].contains(call), 'Unexpected tear-off $call');
        continue;
      }
      final first = issue || issuance.any((end) => end > i);
      final existing = issuedContext || issued.any((end) => end > i);
      if (call == movement) {
        check(first != inDelta, 'Unguarded movement in $name');
        if (first) {
          issues++;
        } else {
          deltas++;
        }
      } else if (call == delta) {
        check(existing && !first, 'Unguarded edit delta');
        walk(call, false, true, false);
      } else {
        walk(call, first, inDelta, existing);
      }
    }
  }

  walk(edit, false, false, false);
  check(
    issues > 0 && deltas > 0,
    'Missing first issuance or issued edit movement',
  );
}

void guardCatches(DbSources db) {
  final sites = <String>[];
  for (final f in db.files.values) {
    final t = f.t;
    for (var i = 0; i < t.length; i++) {
      if (t[i] != 'catch' && t[i] != 'on') continue;
      var block = i + 1;
      if (t[i] == 'catch') {
        block = f.pair[block]! + 1;
      } else {
        if (i == 0 || t[i - 1] != '}') continue;
        while (block < t.length && !{'catch', '{', ';'}.contains(t[block])) {
          block++;
        }
      }
      if (!f.at(block, '{ }')) continue;
      final m = f.members().singleWhere((m) => m.contains(i));
      var begin = i;
      while (begin > m.body && t[begin] != 'try') {
        begin--;
      }
      // Include enclosing loop for the two otherwise identical ALTER handlers.
      if (f.at(begin, 'try { await db . execute ( col')) {
        while (begin > m.body && t[begin] != 'for') {
          begin--;
        }
      }
      sites.add('${m.name}:${fingerprint(f.raw(begin, block + 2))}');
    }
  }
  const reviewed = [
    // v10 duplicate business and contact columns respectively.
    '_upgradeTables:e64e017f', '_upgradeTables:dc96cd85',
    // v11 malformed legacy payment preferences (format and type respectively).
    '_upgradeTables:3543dfa1', '_upgradeTables:fd19c70e',
    // Best-effort v17 costing audit, start and completion respectively.
    '_repairInvoiceItemCosts:bde92aa3', '_repairInvoiceItemCosts:5f9d3792',
  ];
  check(
    (sites..sort()).join('|') == ([...reviewed]..sort()).join('|'),
    'Empty catches: $sites',
  );
}

void guardAvailability(DbSources db) {
  final m = db.one(validator);
  final derived = RegExp(r'requiredBaseQty\s*-\s*availableStock\s*>');
  check(
    m.owner == 'DatabaseHelper' && derived.hasMatch(m.file.code(m.body, m.end)),
    'Missing stock calculation',
  );
  const warnings = {
    'lib/screens/invoice_screen.dart',
    'lib/services/pos_cart.dart',
  };
  filesOnly(warnings);
  for (final path in db.allPaths) {
    final file = db.files[path];
    final source = file?.source ?? File(path).readAsStringSync();
    final rest = file == m.file
        ? source.replaceRange(file!.offsets[m.body], file.offsets[m.end], '')
        : source;
    check(
      !derived.hasMatch(rest) &&
          !RegExp(r'currentStock\s*\+\s*previouslyDeducted').hasMatch(rest),
      'Copied availability: $path',
    );
    if (warnings.contains(path)) continue;
    for (final line in rest.split('\n')) {
      if (RegExp('stock_quantity|stockQuantity').hasMatch(line) &&
          RegExp('[<>]').hasMatch(line) &&
          RegExp('effectiveBase|effectiveQty|required').hasMatch(line)) {
        throw StateError('Stock comparison $path: $line');
      }
    }
  }
}

void guardWriters(DbSources db) {
  check(
    db
        .one('getStockMovements')
        .signature
        .startsWith('Future < List < StockMovement > > getStockMovements ('),
    'Missing stock reader',
  );
  check(
    db.one(movement).signature.startsWith('Future < void > $movement ('),
    'Missing movement writer',
  );
  final writer = db
      .read(ledger)
      .members()
      .singleWhere((m) => m.name == 'record' && m.owner == 'StockLedger');
  check(
    writer.signature.startsWith('static Future < int > record ('),
    'StockLedger.record',
  );
  check(
    db
        .read(costing)
        .members()
        .singleWhere((m) => m.name == 'reconcileProductCost')
        .signature
        .startsWith('static Future < void > reconcileProductCost ('),
    'Missing reconciliation',
  );
  final adjusted = db
      .read(costing)
      .members()
      .singleWhere((m) => m.name == 'onStockAdjusted');
  check(
    adjusted.signature.startsWith('static Future < void > onStockAdjusted ('),
    'onStockAdjusted',
  );
  bool delegates(Tokens f, int start, int end) {
    for (var i = start; i < end; i++) {
      if (f.t[i] == 'StockLedger' && f.at(i, 'StockLedger . record (')) {
        return true;
      }
    }
    return false;
  }

  check(
    delegates(adjusted.file, adjusted.body, adjusted.end),
    'Costing service',
  );
  final r = db.read(repair);
  final option =
      r.t.asMap().keys.singleWhere(
        (i) =>
            r.t[i] == 'if' &&
            r.at(
              i,
              'if ( preview . option == PurchaseRepairOption . optionA ) {',
            ),
      ) +
      10;
  check(
    delegates(r, option, r.pair[option]!) && r.t[r.pair[option]! + 1] == 'else',
    'Repair A',
  );
  final sites = <String>[];
  const restore = 'lib/services/backup_service.dart';
  // Device sync (contract 1.4, 5.2): the reviewed writer that derives
  // document movements from synced revisions and recomputes stock and
  // average cost from all facts. Like restore, it replaces derived values.
  const syncWriter = 'lib/sync/sync_stock_writer.dart';
  filesOnly([restore, syncWriter]);
  final raw = RegExp(
    r'''\bINTO\s+["`\[]?stock_movements\b|UPDATE\s+["`\[]?products["`\]]?\s+SET[^;]*(stock_quantity|average_cost)''',
    caseSensitive: false,
  );
  // Retain the original source-wide SQL check too. Interpolation can
  // divide a single UPDATE across multiple string tokens.
  final quantitySql = RegExp(
    r'UPDATE\s+products\s+SET[^;]*stock_quantity',
    caseSensitive: false,
  );
  for (final path in db.allPaths) {
    if (path == restore || path == syncWriter) continue;
    final source = db.files[path]?.source ?? File(path).readAsStringSync();
    if (path != ledger) {
      check(!quantitySql.hasMatch(source), 'Stock quantity SQL $path');
    }
    if (!db.files.containsKey(path) &&
        !RegExp(
          'stock_movements|stock_quantity|average_cost',
          caseSensitive: false,
        ).hasMatch(source)) {
      continue;
    }
    final f = db.files[path] ?? Tokens(source);
    final t = f.t;
    for (var i = 0; i < t.length; i++) {
      if (path == ledger && writer.contains(i)) continue;
      if (db.files.containsKey(path) &&
          t[i] == 'StockLedger' &&
          f.at(i, 'StockLedger . record')) {
        check(t[i + 3] == '(', 'Writer tear-off');
        final method = f.members().singleWhere((m) => m.contains(i));
        check(
          method.owner == 'DatabaseHelper' && path == helper,
          '$path record',
        );
        sites.add('${method.name}:record');
      }
      // Adjacent Dart literals can split an SQL write across tokens.
      var literal = t[i];
      if (literal.endsWith("'") || literal.endsWith('"')) {
        for (
          var j = i + 1;
          j < t.length && (t[j].startsWith("'") || t[j].startsWith('"'));
          j++
        ) {
          literal =
              literal.substring(0, literal.length - 1) + t[j].substring(1);
        }
      }
      check(!raw.hasMatch(literal), 'Raw stock SQL $path:${f.offsets[i]}');
      if (!{'insert', 'update'}.contains(t[i]) || t[i + 1] != '(') continue;
      final end = f.pair[i + 1]!;
      final table = t[i + 2].replaceAll(RegExp('''['"]'''), '').toLowerCase();
      final statement = f.code(i, end + 1);
      if ((t[i] == 'insert' && table == 'stock_movements') ||
          (t[i] == 'update' &&
              table == 'products' &&
              RegExp(
                'stock_quantity|average_cost',
                caseSensitive: false,
              ).hasMatch(statement))) {
        final method = f.members().singleWhere((m) => m.contains(i));
        sites.add(
          '$path:${method.name}:${fingerprint(f.code(i - 2, end + 1))}',
        );
      }
    }
  }
  // Pin existing average-cost writes individually, including the edit
  // adjustment. None authorizes a second write in the same method.
  const reviewed = [
    '$movement:record', '_finalizeStocktakeSession:record',
    // Historical opening movement during legacy reconciliation.
    '$helper:_reconcileLegacyOpeningStock:36fe7844',
    '$helper:_migrateLegacyCosting:2f348ffd',
    '$helper:_migrateLegacyCosting:43df9cde',
    '$helper:_repairLegacyCostingReplay:d3d10667',
    '$helper:_repairLegacyCostingReplay:43df9cde',
    '$helper:$delta:15aaa8a2',
    '$costing:onProductCreatedWithStock:9958969e',
    '$costing:reconcileProductCost:6e7d2c9a',
  ];
  check(
    (sites..sort()).join('|') == ([...reviewed]..sort()).join('|'),
    'Stock sites: $sites',
  );
}
