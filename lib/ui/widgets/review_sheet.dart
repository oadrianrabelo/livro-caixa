// "Arrumar": as pendências de todos os meses num lugar só, com ações em lote.
import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../core/money.dart';
import '../../data/app_data.dart';
import '../../data/database.dart';
import '../../domain/review.dart';
import '../kit/kit.dart';
import '../theme/paper.dart';
import 'entry_form.dart';
import 'tithe_dialog.dart';
import 'wallet_sheets.dart';

/// Pendências de agora (guardadas até os dados mudarem).
Review currentReview(AppData data) => data.memo((
  'review',
  today(),
), () => buildReview(entries: data.entries, cards: data.cards, valeAccounts: data.valeAccountIds, today: today()));

/// Escolher a categoria de um lançamento num toque (as mais usadas primeiro).
Future<void> _pickCategory(BuildContext context, Entry e) async {
  final scope = AppScope.of(context);
  final data = scope.data;
  final kind = e.type == EntryType.receita ? CategoryKind.receita : CategoryKind.despesa;
  final uses = <String, int>{};
  for (final x in data.entries) {
    if (x.categoryId != null) uses.update(x.categoryId!, (v) => v + 1, ifAbsent: () => 1);
  }
  final cats = [
    for (final c in data.categories)
      if (c.kind == kind && c.id != dizimoCategoryId && c.id != ofertaCategoryId) c,
  ]..sort((a, b) => (uses[b.id] ?? 0).compareTo(uses[a.id] ?? 0));
  final picked = await showLcSheet<String>(
    context,
    builder: (c) {
      final p = Paper.of(c);
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              child: Text(
                '${data.labelOf(e)} · ${formatBRL(e.amount)}',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.ink),
              ),
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final cat in cats)
                  LcChip('${cat.icon} ${cat.name}', selected: false, onTap: () => Navigator.pop(c, cat.id)),
              ],
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: LcButton(
                'Abrir o lançamento',
                small: true,
                kind: LcButtonKind.ghost,
                onPressed: () => Navigator.pop(c, '__edit'),
              ),
            ),
          ],
        ),
      );
    },
  );
  if (picked == null || !context.mounted) return;
  if (picked == '__edit') {
    await showEntryForm(context, editing: e);
  } else {
    await scope.db.setCategory([e.id], picked);
  }
}

Future<void> showReview(BuildContext context) =>
    showLcSheet<void>(context, maxWidth: 640, builder: (_) => const _ReviewSheet());

class _ReviewSheet extends StatelessWidget {
  const _ReviewSheet();

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final p = Paper.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([scope.data, scope.prefs]),
      builder: (context, _) {
        final data = scope.data;
        final db = scope.db;
        final r = currentReview(data);
        final last = scope.prefs.reconciledAt;
        final days = last == null ? null : DateTime.parse(today()).difference(DateTime.parse(last)).inDays;
        final needsCheck = days == null || days > 30;
        int sum(List<Entry> l) => l.fold(0, (s, e) => s + e.amount);

        Widget money(int v, {Color? color}) => Text(
          formatBRL(v),
          style: p.mono(13.5, weight: FontWeight.w600, color: color),
        );
        Widget small(String label, VoidCallback onTap, {IconData? icon}) =>
            LcButton(label, small: true, kind: LcButtonKind.ghost, icon: icon, onPressed: onTap);
        String when(Entry e) => '${formatDate(e.date)} · ${data.account(e.accountId)?.name ?? ''}';

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Arrumar',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: p.ink),
              ),
              const SizedBox(height: 4),
              Text(
                r.count == 0 && !needsCheck
                    ? 'Tudo em dia. ✓'
                    : 'O que ficou para trás nos últimos 12 meses. Resolva de cima para baixo.',
                style: TextStyle(fontSize: 12.5, color: p.pencil, height: 1.35),
              ),
              const SizedBox(height: 14),
              if (r.overdue.isNotEmpty)
                LcGroup(
                  title: 'CONTAS VENCIDAS · ${formatBRL(sum(r.overdue))}',
                  description: 'Já pagou? Toque no ✓. Se não vai pagar, toque e exclua.',
                  trailing: small('Todas pagas', () async {
                    if (await lcConfirm(
                      context,
                      'Marca as ${r.overdue.length} contas como pagas.',
                      confirm: 'Marcar',
                      title: 'Todas já foram pagas?',
                    )) {
                      await db.setPaidAll(r.overdue.map((e) => e.id), true);
                    }
                  }),
                  children: [
                    for (final e in r.overdue)
                      LcRow(
                        title: data.labelOf(e),
                        subtitle: when(e),
                        onTap: () => showEntryForm(context, editing: e),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            money(e.amount),
                            LcIconButton(LucideIcons.check, tooltip: 'Paga', onPressed: () => db.setPaid(e.id, true)),
                          ],
                        ),
                      ),
                  ],
                ),
              if (r.invoices.isNotEmpty)
                LcGroup(
                  title: 'FATURAS VENCIDAS',
                  description: 'Toque para pagar (escolhendo de qual conta saiu).',
                  children: [
                    for (final inv in r.invoices)
                      LcRow(
                        title: 'Fatura ${inv.card.name}',
                        subtitle: 'venceu ${formatDate(inv.dueDate)} · ${inv.purchases.length} compra(s)',
                        onTap: () => toggleInvoicePaid(context, inv),
                        trailing: money(inv.total),
                      ),
                  ],
                ),
              if (r.missedIncome.isNotEmpty)
                LcGroup(
                  title: 'ENTRADAS QUE NÃO FORAM CONFIRMADAS',
                  description: 'Caiu? Confirme (e separe o dízimo). Não veio? Tire do caderno.',
                  children: [
                    for (final e in r.missedIncome)
                      LcRow(
                        title: data.labelOf(e),
                        subtitle: when(e),
                        onTap: () => showEntryForm(context, editing: e),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            money(e.amount, color: p.greenInk),
                            LcIconButton(
                              LucideIcons.x,
                              tooltip: 'Não veio',
                              color: p.pencil,
                              onPressed: () async {
                                await db.softDelete(db.entries, e.id);
                                if (context.mounted) {
                                  lcToast(
                                    context,
                                    '"${data.labelOf(e)}" tirado.',
                                    actionLabel: 'Desfazer',
                                    onAction: () => db.restore(db.entries, e.id),
                                  );
                                }
                              },
                            ),
                            LcIconButton(
                              LucideIcons.check,
                              tooltip: 'Caiu',
                              onPressed: () async {
                                await db.setPaid(e.id, true);
                                final fresh = await db.getEntry(e.id);
                                if (fresh != null && fresh.titheStatus == TitheStatus.pendente && context.mounted) {
                                  await showTitheDialog(context, incomes: [fresh]);
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              if (r.titheToSeparate.isNotEmpty)
                LcGroup(
                  title: 'DÍZIMO A SEPARAR',
                  trailing: small(
                    'Separar',
                    () => showTitheDialog(context, incomes: r.titheToSeparate),
                    icon: LucideIcons.handCoins,
                  ),
                  children: [
                    for (final e in r.titheToSeparate)
                      LcRow(title: data.labelOf(e), subtitle: formatDate(e.date), trailing: money(e.amount)),
                  ],
                ),
              if (r.toDeliver.isNotEmpty)
                LcGroup(
                  title: 'DÍZIMO E OFERTA A ENTREGAR',
                  trailing: small('Todos entregues', () => db.setPaidAll(r.toDeliver.map((e) => e.id), true)),
                  children: [
                    for (final e in r.toDeliver)
                      LcRow(
                        title: e.categoryId == dizimoCategoryId ? 'Dízimo' : 'Oferta',
                        subtitle: formatDate(e.date),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            money(e.amount),
                            LcIconButton(
                              LucideIcons.check,
                              tooltip: 'Entregue',
                              onPressed: () => db.setPaid(e.id, true),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              if (r.uncategorized.isNotEmpty)
                LcGroup(
                  title: 'SEM CATEGORIA · ${r.uncategorized.length}',
                  description: r.suggestions.isEmpty ? 'Toque para escolher a categoria.' : 'Sugestões pelo que vocês já lançaram antes. Toque na sugestão para aceitar, ou no item para escolher outra.',
                  trailing: r.suggestions.isEmpty
                      ? null
                      : small(
                          'Aceitar ${r.suggestions.length}',
                          () => db.setCategories(r.suggestions),
                          icon: LucideIcons.wandSparkles,
                        ),
                  children: [
                    for (final e in r.uncategorized.take(60))
                      LcRow(
                        title: data.labelOf(e),
                        subtitle: when(e),
                        onTap: () => _pickCategory(context, e),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (r.suggestions[e.id] != null)
                              LcChip(
                                '${data.category(r.suggestions[e.id])?.icon ?? ''} ${data.category(r.suggestions[e.id])?.name ?? ''}',
                                selected: false,
                                onTap: () => db.setCategory([e.id], r.suggestions[e.id]!),
                              ),
                            const SizedBox(width: 6),
                            money(e.amount, color: e.type == EntryType.receita ? p.greenInk : null),
                          ],
                        ),
                      ),
                    if (r.uncategorized.length > 60)
                      LcRow(
                        title: 'e mais ${r.uncategorized.length - 60}…',
                        subtitle: 'Aceite as sugestões e volte aqui.',
                      ),
                  ],
                ),
              LcGroup(
                title: 'CONFERIR SALDOS',
                children: [
                  LcRow(
                    title: needsCheck ? 'Hora de conferir os saldos' : 'Saldos conferidos',
                    subtitle: last == null
                        ? 'Nunca conferido neste aparelho. Ponha o que cada banco mostra; o app acerta.'
                        : days == 0
                        ? 'Conferido hoje.'
                        : 'Última conferência há $days ${days == 1 ? 'dia' : 'dias'}.',
                    leading: Icon(LucideIcons.scale, size: 18, color: needsCheck ? p.accent : p.pencil),
                    onTap: () => showReconcile(context),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
