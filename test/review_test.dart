import 'package:flutter_test/flutter_test.dart';
import 'package:livro_caixa/data/database.dart';
import 'package:livro_caixa/domain/review.dart';

Entry e(
  String id,
  String date,
  int amount, {
  EntryType type = EntryType.despesa,
  bool paid = false,
  String acc = 'nu',
  String? cat,
  String desc = '',
  String? rec,
  TitheStatus? tithe,
}) => Entry(
  id: id,
  createdAt: 0,
  updatedAt: 0,
  type: type,
  amount: amount,
  date: date,
  description: desc,
  accountId: acc,
  paid: paid,
  categoryId: cat,
  recurringId: rec,
  titheStatus: tithe,
);

void main() {
  test('revisão junta o que ficou para trás', () {
    final r = buildReview(
      entries: [
        e('luz', '2026-12-10', 30000, cat: 'casa'), // atrasada
        e('futura', '2026-12-28', 10000, cat: 'casa'), // ainda não venceu
        e('vale', '2026-12-01', 5000, acc: 'va', cat: 'mercado'), // vale: fora
        e('sal', '2026-12-05', 400000, type: EntryType.receita, rec: 'r1', cat: 'sal'), // não caiu
        e('extra', '2026-12-06', 50000, type: EntryType.receita, paid: true, tithe: TitheStatus.pendente, cat: 'sal'),
        e('diz', '2026-12-07', 5000, cat: dizimoCategoryId), // a entregar
        e('pad', '2026-12-08', 1500, paid: true, desc: 'Padaria Pão Quente'), // sem categoria
        e('pad0', '2026-11-08', 1200, paid: true, desc: 'Padaria', cat: 'padaria'),
      ],
      cards: const [],
      valeAccounts: {'va'},
      today: '2026-12-21',
    );
    expect(r.overdue.map((x) => x.id), ['luz']);
    expect(r.missedIncome.map((x) => x.id), ['sal']);
    expect(r.titheToSeparate.map((x) => x.id), ['extra']);
    expect(r.toDeliver.map((x) => x.id), ['diz']);
    expect(r.uncategorized.map((x) => x.id), ['pad']);
    expect(r.suggestions['pad'], 'padaria'); // pela primeira palavra
    expect(r.count, 5);
  });
}
