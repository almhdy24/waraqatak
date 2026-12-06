import 'dart:math' as math;

import '../utils/money_utils.dart';

/// One original invoice/purchase line as seen by [ReturnAllocator].
class ReturnAllocLine {
  final int id;
  final double quantity;
  final double total;
  const ReturnAllocLine(this.id, this.quantity, this.total);
}

/// Amounts of one return, in minor units.
class ReturnAllocation {
  /// Line totals in the order of the requested lines.
  final List<int> lineMinor;
  final int subtotal;
  final int discount;
  final int tax;
  final int total;
  const ReturnAllocation(
    this.lineMinor,
    this.subtotal,
    this.discount,
    this.tax,
    this.total,
  );
}

/// Pure money allocation of a return (S2-R1 / D-S2-R1), shared by the
/// database create path and the UI preview (S2-03).
///
/// The cumulative returned share of a line/header amount is
/// round(original x returned / original) in minor units; a return takes the
/// difference to what earlier active returns already took ([storedLine] /
/// [storedHeader] when known, otherwise the same formula). Never negative,
/// never above the original; the completing return lands exactly on it; the
/// header keeps the original's identity (exclusive or inclusive tax).
abstract final class ReturnAllocator {
  static const double qtyEps = 1e-9;

  static ReturnAllocation allocate({
    required int digits,
    required double originalSubtotal,
    required double originalDiscount,
    required double originalTax,
    required double originalTotal,
    required List<ReturnAllocLine> originalLines,
    required Map<int, double> alreadyReturned,
    required List<(int, double)> requested,
    Map<int, int>? storedLine,
    ({int disc, int tax, int total})? storedHeader,
  }) {
    int minor(double v) => MoneyUtils.toMinorUnits(v, digits);
    int share(int whole, double part, double of) {
      if (of <= 0) return 0;
      final v = (whole * part / of).round();
      return whole >= 0 ? v.clamp(0, whole) : v.clamp(whole, 0);
    }

    final byId = {for (final l in originalLines) l.id: l};
    int lineCum(int oid, double returnedQty) {
      final l = byId[oid]!;
      final whole = minor(l.total);
      if (returnedQty >= l.quantity - qtyEps) return whole;
      return share(whole, returnedQty, l.quantity);
    }

    final linesWhole = originalLines.fold<int>(0, (a, l) => a + minor(l.total));
    final s0 = minor(originalSubtotal);
    final d0 = minor(originalDiscount);
    final t0 = minor(originalTax);
    final g0 = minor(originalTotal);
    final consistent = linesWhole == s0;
    final exclusive = consistent && s0 - d0 + t0 == g0;
    final inclusive = consistent && !exclusive && s0 - d0 == g0;

    // S2-R2: the header share follows the line totals ACTUALLY taken
    // ([sub] = stored + this return), so each return keeps
    // total == sub - disc (+ tax) even after a cancelled return in between.
    ({int disc, int tax, int total}) headerCum(
      Map<int, double> returned,
      int sub,
    ) {
      final complete = originalLines.every(
        (l) => (returned[l.id] ?? 0) >= l.quantity - qtyEps,
      );
      if (complete) return (disc: d0, tax: t0, total: g0);
      final disc = share(d0, sub.toDouble(), linesWhole.toDouble());
      final tax = share(t0, sub.toDouble(), linesWhole.toDouble());
      final total = exclusive
          ? sub - disc + tax
          : inclusive
          ? sub - disc
          : share(g0, sub.toDouble(), linesWhole.toDouble());
      return (disc: disc, tax: tax, total: total);
    }

    final stored = Map<int, int>.of(
      storedLine ??
          {
            for (final e in alreadyReturned.entries)
              if (byId.containsKey(e.key)) e.key: lineCum(e.key, e.value),
          },
    );
    final subBefore = stored.values.fold<int>(0, (a, v) => a + v);
    final running = Map<int, double>.of(alreadyReturned);
    final lineMinor = <int>[];
    for (final (oid, qty) in requested) {
      final after = (running[oid] ?? 0) + qty;
      running[oid] = after;
      final m = math.max(0, lineCum(oid, after) - (stored[oid] ?? 0));
      stored[oid] = (stored[oid] ?? 0) + m;
      lineMinor.add(m);
    }
    final subAfter = stored.values.fold<int>(0, (a, v) => a + v);
    final before = storedHeader ?? headerCum(alreadyReturned, subBefore);
    final after = headerCum(running, subAfter);
    // S2-R3: rounding of the cumulative shares against what earlier
    // returns actually stored (a cancelled return in between) can make a
    // header delta -1 minor unit. A valid return is never refused for that:
    // deltas are clamped at 0 and the total keeps the header identity.
    final sub = lineMinor.fold<int>(0, (a, m) => a + m);
    final dTax = math.max(0, after.tax - before.tax);
    final dDisc = math.min(math.max(0, after.disc - before.disc), sub + dTax);
    final total = exclusive
        ? sub - dDisc + dTax
        : inclusive
        ? sub - dDisc
        : math.max(0, after.total - before.total);
    return ReturnAllocation(lineMinor, sub, dDisc, dTax, total);
  }
}
