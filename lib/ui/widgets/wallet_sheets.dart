// Diálogos da carteira: fatura do cartão, envelopes (Guardado) e A receber.
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../core/money.dart';
import '../../data/app_data.dart';
import '../../data/database.dart';
import '../../domain/cards.dart';
import '../../domain/csv_import.dart';
import '../../domain/envelopes.dart';
import '../../domain/vale.dart';
import '../../domain/finance.dart';
import '../kit/kit.dart';
import '../theme/paper.dart';
import 'entry_form.dart';

// ---------------------------------------------------------------------------
// Fatura
// ---------------------------------------------------------------------------

Future<void> showInvoiceSheet(BuildContext context, Invoice inv) => showLcSheet(
  context,
  builder: (c) {
    final p = Paper.of(c);
    final data = AppScope.of(c).data;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Fatura ${inv.card.name}',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: p.ink),
            ),
            const SizedBox(height: 2),
            Text(
              'Vence ${formatDate(inv.dueDate)} · ${inv.purchases.length} compra(s)',
              style: TextStyle(fontSize: 13, color: p.pencil),
            ),
            const SizedBox(height: 12),
            Text(formatBRL(inv.total), style: p.mono(28, weight: FontWeight.w700)),
            const SizedBox(height: 14),
            Flexible(
              child: LcGroup(
                children: [
                  for (final e in inv.purchases)
                    LcRow(
                      title: data.labelOf(e),
                      subtitle: formatDate(e.date),
                      trailing: Text(formatBRL(e.amount), style: p.mono(13.5)),
                      onTap: () {
                        Navigator.pop(c);
                        showEntryForm(context, editing: e);
                      },
                    ),
                ],
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                LcButton(
                  inv.paid ? 'Desfazer pagamento' : 'Pagar fatura',
                  icon: inv.paid ? LucideIcons.undo2 : LucideIcons.check,
                  kind: inv.paid ? LcButtonKind.secondary : LcButtonKind.primary,
                  onPressed: () async {
                    Navigator.pop(c);
                    await toggleInvoicePaid(context, inv);
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  },
);

/// Pagar (ou desfazer) a fatura. Pagar pergunta de qual conta saiu o dinheiro:
/// o saldo dela diminui, sem contar como gasto de novo (as compras já contaram).
Future<void> toggleInvoicePaid(BuildContext context, Invoice inv) async {
  final scope = AppScope.of(context);
  final ids = inv.purchases.map((e) => e.id);
  if (inv.paid) {
    await scope.db.unpayInvoice(cardId: inv.card.id, dueMonth: inv.dueMonth, purchaseIds: ids);
    if (context.mounted) lcToast(context, 'Pagamento desfeito: o dinheiro voltou para a conta.');
    return;
  }
  final data = scope.data;
  final accounts = [
    for (final a in data.accounts)
      if (!a.archived && a.type != AccountType.vale && a.type != AccountType.cartao) a,
  ];
  // Sugere a conta usada no último pagamento deste cartão; senão, a de maior saldo.
  final last =
      (data.entries.where((e) => e.id.startsWith('pay-${inv.card.id}-') && e.deletedAt == null).toList()
            ..sort((a, b) => b.date.compareTo(a.date)))
          .firstOrNull
          ?.accountId;
  String? from = accounts.any((a) => a.id == last)
      ? last
      : (accounts.toList()..sort((a, b) => accountBalance(b, data.entries).compareTo(accountBalance(a, data.entries))))
            .firstOrNull
            ?.id;
  final choice = await showLcDialog<String>(
    context,
    builder: (c) => StatefulBuilder(
      builder: (c, setLocal) => LcDialogBody(
        title: 'Pagar fatura ${inv.card.name}',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(formatBRL(inv.total), style: Paper.of(c).mono(24, weight: FontWeight.w700)),
            const SizedBox(height: 12),
            if (accounts.isNotEmpty)
              LcSelect<String?>(
                label: 'Pago com o dinheiro de',
                value: from,
                options: [
                  for (final a in accounts)
                    LcOption(a.id, a.name, subtitle: formatBRL(accountBalance(a, data.entries))),
                ],
                onChanged: (v) => setLocal(() => from = v),
              ),
            const SizedBox(height: 8),
            Text(
              'Sai dessa conta, mas não conta como gasto de novo: as compras já entraram no mês.',
              style: TextStyle(fontSize: 12.5, color: Paper.of(c).pencil, height: 1.35),
            ),
          ],
        ),
        actions: [
          LcButton('Só marcar como paga', kind: LcButtonKind.ghost, onPressed: () => Navigator.pop(c, 'mark')),
          LcButton('Pagar', icon: LucideIcons.check, onPressed: from == null ? null : () => Navigator.pop(c, 'pay')),
        ],
      ),
    ),
  );
  if (choice == 'mark') {
    await scope.db.setPaidAll(ids, true);
  } else if (choice == 'pay' && from != null) {
    await scope.db.payInvoice(
      cardId: inv.card.id,
      dueMonth: inv.dueMonth,
      purchaseIds: ids,
      total: inv.total,
      fromAccountId: from!,
      date: today(),
      cardName: inv.card.name,
    );
    if (context.mounted) lcToast(context, 'Fatura paga com ${data.account(from)?.name ?? 'a conta'}.');
  }
}

// ---------------------------------------------------------------------------
// Conferir saldos: o que o app diz × o que o banco mostra
// ---------------------------------------------------------------------------

Future<void> showReconcile(BuildContext context) =>
    showLcSheet<void>(context, maxWidth: 600, builder: (_) => const _Reconcile());

class _Reconcile extends StatefulWidget {
  const _Reconcile();

  @override
  State<_Reconcile> createState() => _ReconcileState();
}

class _ReconcileState extends State<_Reconcile> {
  final Map<String, TextEditingController> _c = {};
  bool _saving = false;

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _ctrl(String id, int value) =>
      _c.putIfAbsent(id, () => TextEditingController(text: centsToInput(value)));

  Future<void> _save(List<Account> accounts, List<Envelope> envs) async {
    if (_saving) return;
    _saving = true;
    final scope = AppScope.of(context);
    final data = scope.data;
    final now = DateTime.now();
    var changed = 0;
    for (final a in accounts) {
      final typed = parseBRL(_c[a.id]?.text ?? '');
      if (typed == null) continue;
      if (a.type == AccountType.vale) {
        final cur = valeStatus(a, data.entries, now).left;
        if (typed == cur && a.balanceDate != null) continue;
        // Acerto hoje: dali em diante acumula.
        final base = valeStatus(a.copyWith(initialBalance: 0, balanceDate: Value(today())), data.entries, now).left;
        await scope.db.setAccountStart(a.id, typed - base, balanceDate: today());
      } else {
        final cur = accountBalance(a, data.entries);
        if (typed == cur) continue;
        await scope.db.setAccountStart(a.id, a.initialBalance + typed - cur);
      }
      changed++;
    }
    for (final e in envs) {
      final typed = parseBRL(_c['env-${e.id}']?.text ?? '');
      if (typed == null) continue;
      final cur = envelopeBalance(e, data.entries);
      if (typed == cur) continue;
      await scope.db.setEnvelopeStart(e.id, e.initialBalance + typed - cur);
      changed++;
    }
    await scope.db.setSetting('reconciled_at', today());
    if (!mounted) return;
    Navigator.pop(context);
    lcToast(
      context,
      changed == 0 ? 'Tudo batendo.' : '$changed ${changed == 1 ? 'saldo acertado' : 'saldos acertados'}.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = AppScope.of(context).data;
    final p = Paper.of(context);
    final now = DateTime.now();
    final accounts = [
      for (final a in data.accounts)
        if (!a.archived && a.type != AccountType.cartao) a,
    ];
    final envs = [
      for (final e in data.envelopes)
        if (!e.archived) e,
    ];
    Widget row(String id, String name, String hint, int value) {
      final c = _ctrl(id, value);
      final typed = parseBRL(c.text);
      final diff = typed == null ? 0 : typed - value;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: TextStyle(fontSize: 14.5, color: p.ink, fontWeight: FontWeight.w500),
                  ),
                  Text(
                    diff == 0
                        ? 'no app: ${formatBRL(value)}'
                        : 'no app: ${formatBRL(value)} · acerta ${diff > 0 ? '+' : '−'}${formatBRL(diff.abs())}',
                    style: TextStyle(fontSize: 12, color: diff == 0 ? p.pencil : p.accent),
                  ),
                ],
              ),
            ),
            SizedBox(
              width: 150,
              child: LcField(
                controller: c,
                prefix: r'R$ ',
                hint: hint,
                keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                onChanged: (_) => setState(() {}),
              ),
            ),
          ],
        ),
      );
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Conferir saldos',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: p.ink),
          ),
          const SizedBox(height: 4),
          Text(
            'Ponha o que o banco (ou o app do vale) mostra agora. Os lançamentos ficam como estão: '
            'o app só acerta o ponto de partida de cada um para bater.',
            style: TextStyle(fontSize: 12.5, color: p.pencil, height: 1.35),
          ),
          const SizedBox(height: 14),
          LcGroup(
            title: 'CONTAS',
            children: [
              for (final a in accounts)
                row(
                  a.id,
                  a.name,
                  '0,00',
                  a.type == AccountType.vale ? valeStatus(a, data.entries, now).left : accountBalance(a, data.entries),
                ),
            ],
          ),
          if (envs.isNotEmpty)
            LcGroup(
              title: 'GUARDADO',
              children: [
                for (final e in envs)
                  row('env-${e.id}', '${e.icon} ${e.name}', '0,00', envelopeBalance(e, data.entries)),
              ],
            ),
          Align(
            alignment: Alignment.centerRight,
            child: LcButton('Acertar', icon: LucideIcons.check, onPressed: () => _save(accounts, envs)),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Envelopes
// ---------------------------------------------------------------------------

/// Extrato do envelope: o que entrou e saiu, e quanto ficou depois de cada um.
Future<void> showEnvelopeStatement(BuildContext context, Envelope env) => showLcSheet<void>(
  context,
  maxWidth: 600,
  builder: (c) => ListenableBuilder(
    listenable: AppScope.of(c).data,
    builder: (c, _) {
      final data = AppScope.of(c).data;
      final p = Paper.of(c);
      final e0 = data.envelopes.where((e) => e.id == env.id).firstOrNull ?? env;
      final moves = [
        for (final e in data.entries)
          if (e.deletedAt == null && e.envelopeId == e0.id) e,
      ]..sort((a, b) => a.date != b.date ? a.date.compareTo(b.date) : a.createdAt.compareTo(b.createdAt));
      var running = e0.initialBalance;
      final lines = [
        for (final e in moves) (e: e, after: running += e.type == EntryType.despesa ? e.amount : -e.amount),
      ];
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${e0.icon} ${e0.name}',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: p.ink),
                  ),
                ),
                LcButton(
                  'Editar',
                  icon: LucideIcons.pencil,
                  small: true,
                  kind: LcButtonKind.ghost,
                  onPressed: () => showEnvelopeEditor(c, editing: e0),
                ),
              ],
            ),
            Text('Tem agora', style: TextStyle(fontSize: 12.5, color: p.pencil)),
            Text(
              formatBRL(running),
              style: p.mono(28, weight: FontWeight.w700, color: p.greenInk),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                LcButton(
                  'Guardar',
                  icon: LucideIcons.piggyBank,
                  small: true,
                  kind: LcButtonKind.secondary,
                  onPressed: () => showMoveEnvelope(c, save: true, envelope: e0),
                ),
                const SizedBox(width: 8),
                LcButton(
                  'Tirar',
                  icon: LucideIcons.arrowDownLeft,
                  small: true,
                  kind: LcButtonKind.secondary,
                  onPressed: () => showMoveEnvelope(c, save: false, envelope: e0),
                ),
              ],
            ),
            const SizedBox(height: 14),
            LcGroup(
              title: 'EXTRATO',
              description: 'Toque num item para corrigir. "Tirado" entra no mês como entrada sem dízimo.',
              children: [
                for (final l in lines.reversed)
                  LcRow(
                    title: data.labelOf(l.e),
                    subtitle: formatDate(l.e.date),
                    onTap: () => showEntryForm(c, editing: l.e),
                    trailing: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${l.e.type == EntryType.despesa ? '+' : '−'} ${formatBRL(l.e.amount)}',
                          style: p.mono(
                            13.5,
                            weight: FontWeight.w600,
                            color: l.e.type == EntryType.despesa ? p.greenInk : p.ink,
                          ),
                        ),
                        Text('fica ${formatBRL(l.after)}', style: TextStyle(fontSize: 11.5, color: p.pencil)),
                      ],
                    ),
                  ),
                LcRow(
                  title: 'Já tinha guardado',
                  subtitle: 'O ponto de partida (Editar → Saldo atual acerta)',
                  trailing: Text(formatBRL(e0.initialBalance), style: p.mono(13.5, weight: FontWeight.w600)),
                ),
              ],
            ),
          ],
        ),
      );
    },
  ),
);

/// Guardar num envelope (ou tirar dele). Se não houver envelope, oferece criar.
Future<void> showMoveEnvelope(
  BuildContext context, {
  required bool save,
  int? amount,
  String? date,
  Envelope? envelope,
}) async {
  final data = AppScope.of(context).data;
  if (data.envelopes.where((e) => !e.archived).isEmpty) {
    await showEnvelopeEditor(context);
    if (!context.mounted || AppScope.of(context).data.envelopes.isEmpty) return;
  }
  if (!context.mounted) return;
  await showLcDialog(
    context,
    builder: (_) => _MoveEnvelope(save: save, amount: amount, date: date ?? today(), envelope: envelope),
  );
}

class _MoveEnvelope extends StatefulWidget {
  const _MoveEnvelope({required this.save, this.amount, required this.date, this.envelope});
  final bool save;
  final int? amount;
  final String date;
  final Envelope? envelope;

  @override
  State<_MoveEnvelope> createState() => _MoveEnvelopeState();
}

class _MoveEnvelopeState extends State<_MoveEnvelope> {
  late final _amount = TextEditingController(text: widget.amount == null ? '' : centsToInput(widget.amount!));
  String? _envelopeId, _accountId;

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final data = scope.data;
    final envs = data.envelopes.where((e) => !e.archived).toList();
    final accounts = data.accounts
        .where((a) => !a.archived && a.type != AccountType.vale && a.type != AccountType.cartao)
        .toList();
    final env = envs.where((e) => e.id == (_envelopeId ?? widget.envelope?.id)).firstOrNull ?? envs.firstOrNull;
    final acc = accounts.where((a) => a.id == _accountId).firstOrNull ?? accounts.firstOrNull;
    return LcDialogBody(
      title: widget.save ? 'Guardar' : 'Tirar do guardado',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LcField(
            label: 'Valor',
            controller: _amount,
            prefix: r'R$ ',
            money: true,
            autofocus: widget.amount == null,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          const SizedBox(height: 14),
          LcSelect<String?>(
            label: 'Envelope',
            value: env?.id,
            options: [
              for (final e in envs)
                LcOption(e.id, e.name, leading: e.icon, subtitle: formatBRL(envelopeBalance(e, data.entries))),
            ],
            onChanged: (v) => setState(() => _envelopeId = v),
          ),
          const SizedBox(height: 14),
          LcSelect<String?>(
            label: widget.save ? 'Sai de' : 'Volta para',
            value: acc?.id,
            options: [for (final a in accounts) LcOption(a.id, a.name)],
            onChanged: (v) => setState(() => _accountId = v),
          ),
          const SizedBox(height: 10),
          Text(
            widget.save
                ? 'Sai do Disponível do mês, mas não é gasto: fica no envelope.'
                : 'Volta para o Disponível sem dízimo (já foi separado quando entrou).',
            style: TextStyle(fontSize: 12.5, color: Paper.of(context).pencil),
          ),
        ],
      ),
      actions: [
        LcButton('Cancelar', kind: LcButtonKind.ghost, onPressed: () => Navigator.pop(context)),
        LcButton(
          widget.save ? 'Guardar' : 'Tirar',
          icon: widget.save ? LucideIcons.piggyBank : LucideIcons.arrowDownLeft,
          onPressed: () async {
            final cents = parseBRL(_amount.text);
            if (cents == null || cents <= 0 || env == null || acc == null) return;
            await scope.db.moveEnvelope(
              envelope: env,
              amount: cents,
              save: widget.save,
              date: widget.date,
              accountId: acc.id,
            );
            if (context.mounted) {
              Navigator.pop(context);
              lcToast(context, widget.save ? 'Guardado em ${env.name}.' : 'Tirado de ${env.name}.');
            }
          },
        ),
      ],
    );
  }
}

Future<void> showEnvelopeEditor(BuildContext context, {Envelope? editing}) =>
    showLcDialog(context, builder: (_) => _EnvelopeEditor(editing: editing));

class _EnvelopeEditor extends StatefulWidget {
  const _EnvelopeEditor({this.editing});
  final Envelope? editing;

  @override
  State<_EnvelopeEditor> createState() => _EnvelopeEditorState();
}

class _EnvelopeEditorState extends State<_EnvelopeEditor> {
  late final _name = TextEditingController(text: widget.editing?.name ?? '');
  late final _icon = TextEditingController(text: widget.editing?.icon ?? '🏺');
  // Pede o saldo de HOJE do envelope (antes pedia o do começo, e salvar de
  // novo "desfazia" o que já tinha sido tirado). O app acerta o ponto de partida.
  late final _initial = TextEditingController();
  bool _loaded = false;

  int _movements() {
    final e = widget.editing;
    if (e == null) return 0;
    return envelopeBalance(e, AppScope.of(context).data.entries) - e.initialBalance;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded || widget.editing == null) return;
    _loaded = true;
    final now = widget.editing!.initialBalance + _movements();
    if (now != 0) _initial.text = centsToInput(now);
  }

  late final _goal = TextEditingController(
    text: widget.editing?.goal == null ? '' : centsToInput(widget.editing!.goal!),
  );

  @override
  Widget build(BuildContext context) {
    final db = AppScope.of(context).db;
    const gap = SizedBox(height: 14);
    return LcDialogBody(
      title: widget.editing == null ? 'Novo envelope' : 'Editar envelope',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              SizedBox(
                width: 76,
                child: LcField(label: 'Ícone', controller: _icon, textAlign: TextAlign.center, maxLength: 4),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: LcField(
                  label: 'Nome',
                  controller: _name,
                  hint: 'Ex.: Férias, Reserva',
                  autofocus: widget.editing == null,
                ),
              ),
            ],
          ),
          gap,
          Row(
            children: [
              Expanded(
                child: LcField(
                  label: widget.editing == null ? 'Já tem guardado' : 'Saldo atual',
                  controller: _initial,
                  prefix: r'R$ ',
                  hint: '0,00',
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: LcField(
                  label: 'Meta (opcional)',
                  controller: _goal,
                  prefix: r'R$ ',
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        if (widget.editing != null)
          LcButton(
            'Arquivar',
            kind: LcButtonKind.danger,
            icon: LucideIcons.archive,
            onPressed: () async {
              final e = widget.editing!;
              await db.updateEnvelope(
                e.id,
                name: e.name,
                icon: e.icon,
                initialBalance: e.initialBalance,
                goal: e.goal,
                archived: true,
              );
              if (context.mounted) Navigator.pop(context);
            },
          ),
        LcButton('Cancelar', kind: LcButtonKind.ghost, onPressed: () => Navigator.pop(context)),
        LcButton(
          widget.editing == null ? 'Criar' : 'Salvar',
          onPressed: () async {
            final name = _name.text.trim();
            if (name.isEmpty) return;
            final icon = _icon.text.trim().isEmpty ? '🏺' : _icon.text.trim();
            final initial = (parseBRL(_initial.text) ?? 0) - _movements();
            final goal = parseBRL(_goal.text);
            if (widget.editing == null) {
              await db.addEnvelope(name: name, icon: icon, initialBalance: initial, goal: goal);
            } else {
              await db.updateEnvelope(widget.editing!.id, name: name, icon: icon, initialBalance: initial, goal: goal);
            }
            if (context.mounted) Navigator.pop(context);
          },
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// A receber
// ---------------------------------------------------------------------------

Future<void> showReceivableEditor(BuildContext context) =>
    showLcDialog(context, builder: (_) => const _ReceivableEditor());

class _ReceivableEditor extends StatefulWidget {
  const _ReceivableEditor();

  @override
  State<_ReceivableEditor> createState() => _ReceivableEditorState();
}

class _ReceivableEditorState extends State<_ReceivableEditor> {
  final _desc = TextEditingController();
  final _amount = TextEditingController();
  String? _due;

  @override
  Widget build(BuildContext context) => LcDialogBody(
    title: 'A receber',
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LcField(label: 'O quê', controller: _desc, hint: 'Ex.: Adiantamento emprestado', autofocus: true),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: LcField(
                label: 'Valor',
                controller: _amount,
                prefix: r'R$ ',
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const LcLabel('Volta em'),
                  LcButton(
                    _due == null ? 'Escolher data' : formatDate(_due!),
                    icon: LucideIcons.calendar,
                    kind: LcButtonKind.secondary,
                    onPressed: () async {
                      final d = await showLcDatePicker(context, _due == null ? DateTime.now() : DateTime.parse(_due!));
                      if (d != null) setState(() => _due = toIsoDate(d));
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          'Quando voltar, marque como recebido: entra como entrada, sem dízimo.',
          style: TextStyle(fontSize: 12.5, color: Paper.of(context).pencil),
        ),
      ],
    ),
    actions: [
      LcButton('Cancelar', kind: LcButtonKind.ghost, onPressed: () => Navigator.pop(context)),
      LcButton(
        'Salvar',
        onPressed: () async {
          final cents = parseBRL(_amount.text);
          if (_desc.text.trim().isEmpty || cents == null || cents <= 0) return;
          await AppScope.of(context).db.addReceivable(description: _desc.text.trim(), amount: cents, dueDate: _due);
          if (context.mounted) Navigator.pop(context);
        },
      ),
    ],
  );
}

/// Marcar como recebido: escolhe a conta onde o dinheiro entrou.
Future<void> showReceive(BuildContext context, Receivable r) async {
  final scope = AppScope.of(context);
  final accounts = scope.data.accounts
      .where((a) => !a.archived && a.type != AccountType.vale && a.type != AccountType.cartao)
      .toList();
  String? accountId = accounts.firstOrNull?.id;
  await showLcDialog(
    context,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) => LcDialogBody(
        title: 'Recebeu ${formatBRL(r.amount)}?',
        content: LcSelect<String?>(
          label: 'Entrou em',
          value: accountId,
          options: [for (final a in accounts) LcOption(a.id, a.name)],
          onChanged: (v) => setState(() => accountId = v),
        ),
        actions: [
          LcButton('Ainda não', kind: LcButtonKind.ghost, onPressed: () => Navigator.pop(c)),
          LcButton(
            'Recebi',
            icon: LucideIcons.check,
            onPressed: () async {
              if (accountId == null) return;
              await scope.db.receive(r, accountId: accountId!, date: today());
              if (c.mounted) Navigator.pop(c);
            },
          ),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// Importar extrato do Nubank (CSV)
// ---------------------------------------------------------------------------

Future<void> showImportCsv(BuildContext context) async {
  final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['csv']);
  if (file == null || !context.mounted) return;
  final ImportResult result;
  try {
    result = parseNubankCsv(utf8.decode(await file.readAsBytes(), allowMalformed: true));
  } on FormatException catch (e) {
    if (context.mounted) lcToast(context, e.message, icon: LucideIcons.circleAlert);
    return;
  }
  if (!context.mounted) return;
  await showLcDialog(context, width: 560, builder: (_) => _ImportPreview(result: result));
}

class _ImportPreview extends StatefulWidget {
  const _ImportPreview({required this.result});
  final ImportResult result;

  @override
  State<_ImportPreview> createState() => _ImportPreviewState();
}

class _ImportPreviewState extends State<_ImportPreview> {
  String? _accountId;
  Set<int>? _off; // linhas desmarcadas (começa com as que parecem repetidas)

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final p = Paper.of(context);
    final r = widget.result;
    final isCard = r.format == 'cartao';
    final accounts = scope.data.accounts
        .where(
          (a) =>
              !a.archived &&
              (isCard ? a.type == AccountType.cartao : a.type != AccountType.cartao && a.type != AccountType.vale),
        )
        .toList();
    final acc = accounts.where((a) => a.id == _accountId).firstOrNull ?? accounts.firstOrNull;
    final data = scope.data;
    // O que já foi lançado à mão (mesmo valor, data perto) vem desmarcado.
    final dups = data.memo((
      'importDups',
      r.hashCode,
    ), () => likelyDuplicates(r.lines, data.entries, skipAccounts: data.valeAccountIds));
    final off = _off ??= dups.keys.toSet();
    final ids = {for (final e in data.entries) e.id};
    bool already(int i) => acc != null && ids.contains(importedEntryId(acc.id, r.lines[i].key));
    final chosen = [
      for (var i = 0; i < r.lines.length; i++)
        if (!off.contains(i) && !already(i)) i,
    ];
    final out = chosen.where((i) => !r.lines[i].income).fold(0, (s, i) => s + r.lines[i].amount);
    final inn = chosen.where((i) => r.lines[i].income).fold(0, (s, i) => s + r.lines[i].amount);
    final nDup = dups.keys.where((i) => !already(i)).length;
    return LcDialogBody(
      title: isCard ? 'Importar fatura do cartão' : 'Importar extrato da conta',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${chosen.length} de ${r.lines.length} para importar · gastos ${formatBRL(out)}'
            '${inn > 0 ? ' · entradas ${formatBRL(inn)}' : ''}'
            '${r.skipped > 0 ? '\n${r.skipped} linha(s) ignorada(s) (pagamentos/estornos)' : ''}',
            style: TextStyle(fontSize: 13.5, color: p.ink, height: 1.45),
          ),
          if (nDup > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '$nDup ${nDup == 1 ? 'parece já ter sido lançada' : 'parecem já ter sido lançadas'} à mão '
                '(mesmo valor, data perto): ${nDup == 1 ? 'veio desmarcada' : 'vieram desmarcadas'}. '
                'Confira e marque se forem outra compra.',
                style: TextStyle(fontSize: 12.5, color: p.accent, height: 1.35),
              ),
            ),
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: hairline(p)),
                borderRadius: BorderRadius.circular(10),
              ),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: r.lines.length,
                itemBuilder: (context, i) {
                  final l = r.lines[i];
                  final done = already(i);
                  final on = !done && !off.contains(i);
                  final dup = dups[i];
                  return InkWell(
                    onTap: done ? null : () => setState(() => on ? off.add(i) : off.remove(i)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      child: Row(
                        children: [
                          Icon(
                            done ? LucideIcons.check : (on ? LucideIcons.squareCheck : LucideIcons.square),
                            size: 17,
                            color: done ? p.pencil : (on ? p.accent : p.pencil),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  l.description,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 13.5, color: on ? p.ink : p.pencil),
                                ),
                                Text(
                                  done
                                      ? '${formatDate(l.date)} · já importado'
                                      : dup != null
                                      ? '${formatDate(l.date)} · parece "${data.labelOf(dup)}" de '
                                            '${formatDate(dup.date).substring(0, 5)} (${data.account(dup.accountId)?.name ?? '?'})'
                                      : formatDate(l.date),
                                  maxLines: 2,
                                  style: TextStyle(fontSize: 11.5, color: dup != null && !done ? p.accent : p.pencil),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            '${l.income ? '+' : ''}${formatBRL(l.amount)}',
                            style: p.mono(13, color: l.income ? p.greenInk : (on ? p.ink : p.pencil)),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 14),
          if (accounts.isEmpty)
            Text(
              isCard ? 'Crie o cartão na Carteira primeiro (com fechamento e vencimento).' : 'Crie uma conta primeiro.',
              style: TextStyle(fontSize: 13, color: p.redInk),
            )
          else
            LcSelect<String?>(
              label: isCard ? 'Em qual cartão' : 'Em qual conta',
              value: acc?.id,
              options: [for (final a in accounts) LcOption(a.id, a.name)],
              onChanged: (v) => setState(() => _accountId = v),
            ),
          const SizedBox(height: 10),
          Text(
            'Entram sem categoria (dá para ajustar depois). Importar o mesmo arquivo de novo não duplica nada; '
            'o que já foi lançado à mão aparece desmarcado.'
            '${inn > 0 ? ' As entradas pedem para separar o dízimo.' : ''}',
            style: TextStyle(fontSize: 12.5, color: p.pencil),
          ),
        ],
      ),
      actions: [
        LcButton('Cancelar', kind: LcButtonKind.ghost, onPressed: () => Navigator.pop(context)),
        LcButton(
          'Importar',
          icon: LucideIcons.download,
          onPressed: acc == null
              ? null
              : () async {
                  final added = await scope.db.importLines(
                    lines: [
                      for (final i in chosen)
                        (
                          date: r.lines[i].date,
                          description: r.lines[i].description,
                          amount: r.lines[i].amount,
                          income: r.lines[i].income,
                          key: r.lines[i].key,
                        ),
                    ],
                    accountId: acc.id,
                    card: isCard,
                  );
                  if (context.mounted) {
                    Navigator.pop(context);
                    lcToast(
                      context,
                      added == 0 ? 'Nada novo: já estava tudo importado.' : '$added lançamento(s) importado(s).',
                    );
                  }
                },
        ),
      ],
    );
  }
}
