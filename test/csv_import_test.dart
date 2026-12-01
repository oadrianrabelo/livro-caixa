import 'package:flutter_test/flutter_test.dart';
import 'package:livro_caixa/data/database.dart';
import 'package:livro_caixa/domain/csv_import.dart';

void main() {
  test('fatura do cartão: ignora pagamento e diferencia compras repetidas', () {
    final r = parseNubankCsv(
      'date,title,amount\n'
      '2026-10-05,Padaria,12.50\n'
      '2026-10-05,Padaria,12.50\n'
      '2026-10-10,Pagamento recebido,-500.00\n'
      '2026-10-12,"Loja, Centro",99.9\n',
    );
    expect(r.format, 'cartao');
    expect(r.lines.map((l) => l.amount), [1250, 1250, 9990]);
    expect(r.lines[0].key == r.lines[1].key, isFalse);
    expect(r.lines[2].description, 'Loja, Centro');
    expect(r.skipped, 1);
  });

  test('extrato da conta: negativo é gasto, positivo é entrada', () {
    final r = parseNubankCsv(
      'Data,Valor,Identificador,Descrição\n'
      '05/10/2026,-35.00,abc-1,Barbeiro\n'
      '06/10/2026,4053.01,abc-2,Salário\n',
    );
    expect(r.format, 'conta');
    expect(r.lines[0].date, '2026-10-05');
    expect(r.lines[0].income, isFalse);
    expect(r.lines[1].income, isTrue);
    expect(r.lines[1].amount, 405301);
    expect(r.lines[1].key, 'abc-2');
  });

  test('formato desconhecido dá erro claro', () {
    expect(() => parseNubankCsv('a,b,c\n1,2,3'), throwsFormatException);
  });

  test('importação reconhece o que já foi lançado à mão', () {
    Entry manual(String id, String date, int amount, {EntryType type = EntryType.despesa, String acc = 'nu'}) => Entry(
      id: id,
      createdAt: 0,
      updatedAt: 0,
      type: type,
      amount: amount,
      date: date,
      description: 'à mão',
      accountId: acc,
      paid: true,
    );
    const lines = [
      ImportedLine(date: '2026-11-12', description: 'Mercado', amount: 5990, income: false, key: 'a'),
      ImportedLine(date: '2026-11-12', description: 'Mercado', amount: 5990, income: false, key: 'b'), // 2ª igual
      ImportedLine(date: '2026-11-20', description: 'Padaria', amount: 1200, income: false, key: 'c'),
      ImportedLine(date: '2026-11-05', description: 'Pix', amount: 30000, income: true, key: 'd'),
    ];
    final dups = likelyDuplicates(
      lines,
      [
        manual('m1', '2026-11-11', 5990), // casa com a 1ª (só uma)
        manual('m2', '2026-11-10', 1200), // 10 dias longe: não casa
        manual('m3', '2026-11-05', 30000), // gasto, não entrada: não casa
        manual('m4', '2026-11-12', 5990, acc: 'vale'), // vale fica de fora
        manual('imp-nu-x', '2026-11-12', 5990), // já importado: fica de fora
      ],
      skipAccounts: {'vale'},
    );
    expect(dups.keys, [0]);
    expect(dups[0]!.id, 'm1');
  });
}
