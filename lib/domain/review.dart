// "Arrumar": tudo o que ficou para trás, num lugar só. Pensado para quando
// se volta ao app depois de um tempo sem lançar (fim de ano, mês corrido).
import '../core/dates.dart';
import '../data/database.dart';
import 'cards.dart';
import 'shopping.dart' show normalizeItem;

class Review {
  final List<Entry> overdue = []; // contas vencidas e não pagas
  final List<Invoice> invoices = []; // faturas vencidas e não pagas
  final List<Entry> missedIncome = []; // entradas fixas que já deviam ter caído
  final List<Entry> titheToSeparate = []; // entradas recebidas com dízimo pendente
  final List<Entry> toDeliver = []; // dízimo/oferta separados e ainda não entregues
  final List<Entry> uncategorized = []; // gastos e entradas sem categoria
  final Map<String, String> suggestions = {}; // lançamento -> categoria sugerida

  int get count =>
      overdue.length +
      invoices.length +
      missedIncome.length +
      titheToSeparate.length +
      toDeliver.length +
      uncategorized.length;
}

/// Monta a revisão. [today] em "AAAA-MM-DD"; olha até [months] meses para trás.
Review buildReview({
  required Iterable<Entry> entries,
  required Iterable<Account> cards,
  required Set<String> valeAccounts,
  required String today,
  int months = 12,
}) {
  final r = Review();
  final cardIds = {for (final c in cards) c.id};
  final from = '${addMonths(monthOf(today), -months)}-01';
  for (final e in entries) {
    if (e.deletedAt != null || e.date.compareTo(from) < 0) continue;
    final past = e.date.compareTo(today) < 0;
    switch (e.type) {
      case EntryType.despesa:
        final primicias = e.categoryId == dizimoCategoryId || e.categoryId == ofertaCategoryId;
        if (primicias) {
          if (!e.paid && e.date.compareTo(today) <= 0) r.toDeliver.add(e);
          continue;
        }
        // Compras no cartão entram pela fatura; no vale, são pagas na hora.
        if (!e.paid && past && !cardIds.contains(e.accountId) && !valeAccounts.contains(e.accountId)) {
          r.overdue.add(e);
        }
        if (e.categoryId == null && e.envelopeId == null) r.uncategorized.add(e);
      case EntryType.receita:
        if (e.recurringId != null && !e.paid && past) r.missedIncome.add(e);
        if (e.paid && e.titheStatus == TitheStatus.pendente) r.titheToSeparate.add(e);
        if (e.categoryId == null && e.envelopeId == null && !valeAccounts.contains(e.accountId)) {
          r.uncategorized.add(e);
        }
      case EntryType.transferencia:
    }
  }
  // Faturas que já venceram e não foram pagas.
  for (var i = months; i >= 0; i--) {
    for (final inv in invoicesFor(cards, entries, addMonths(monthOf(today), -i))) {
      if (inv.purchases.isNotEmpty && !inv.paid && inv.dueDate.compareTo(today) < 0) r.invoices.add(inv);
    }
  }
  r.suggestions.addAll(suggestCategories(r.uncategorized, entries));
  for (final l in [r.overdue, r.missedIncome, r.titheToSeparate, r.toDeliver, r.uncategorized]) {
    l.sort((a, b) => a.date.compareTo(b.date));
  }
  return r;
}

/// Sugere categoria pelo que já foi feito antes: a mesma descrição (ou a mesma
/// primeira palavra, como "Padaria Pão Quente" → "Padaria") e o mesmo tipo.
Map<String, String> suggestCategories(Iterable<Entry> targets, Iterable<Entry> history) {
  final byDesc = <String, Map<String, int>>{};
  final byWord = <String, Map<String, int>>{};
  String firstWord(String k) => k.split(' ').first;
  for (final e in history) {
    if (e.deletedAt != null || e.categoryId == null || e.description.trim().isEmpty) continue;
    if (e.categoryId == dizimoCategoryId || e.categoryId == ofertaCategoryId) continue;
    final k = '${e.type.name}|${normalizeItem(e.description)}';
    byDesc.putIfAbsent(k, () => {}).update(e.categoryId!, (v) => v + 1, ifAbsent: () => 1);
    final w = firstWord(normalizeItem(e.description));
    if (w.length >= 4) {
      byWord.putIfAbsent('${e.type.name}|$w', () => {}).update(e.categoryId!, (v) => v + 1, ifAbsent: () => 1);
    }
  }
  String? top(Map<String, int>? m) =>
      m == null || m.isEmpty ? null : (m.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;
  final out = <String, String>{};
  for (final e in targets) {
    final d = normalizeItem(e.description);
    if (d.isEmpty) continue;
    final c = top(byDesc['${e.type.name}|$d']) ?? top(byWord['${e.type.name}|${firstWord(d)}']);
    if (c != null) out[e.id] = c;
  }
  return out;
}
