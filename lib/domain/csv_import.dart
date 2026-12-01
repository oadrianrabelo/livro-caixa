// Importar extratos do Nubank (CSV), sem digitar compra por compra.
//
// Formatos aceitos:
//  - Fatura do cartão:  date,title,amount        (2026-10-05,Padaria,12.50)
//    valores negativos são pagamentos/estornos e ficam de fora.
//  - Extrato da conta:  Data,Valor,Identificador,Descrição  (05/10/2026,-12.50,...)
//    negativo = gasto, positivo = entrada.
import 'dart:convert';

import '../data/database.dart';

class ImportedLine {
  const ImportedLine({
    required this.date,
    required this.description,
    required this.amount,
    required this.income,
    required this.key,
  });
  final String date; // AAAA-MM-DD
  final String description;
  final int amount; // centavos, positivo
  final bool income;
  final String key; // identifica a linha (para não importar duas vezes)
}

class ImportResult {
  ImportResult(this.lines, this.skipped, this.format);
  final List<ImportedLine> lines;
  final int skipped; // pagamentos/estornos ou linhas que não deu para ler
  final String format; // 'cartao' | 'conta'
}

/// Divide uma linha de CSV respeitando aspas ("a,b",c).
List<String> _split(String line) {
  final out = <String>[];
  final cur = StringBuffer();
  var quoted = false;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (ch == '"') {
      if (quoted && i + 1 < line.length && line[i + 1] == '"') {
        cur.write('"');
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (ch == ',' && !quoted) {
      out.add(cur.toString());
      cur.clear();
    } else {
      cur.write(ch);
    }
  }
  out.add(cur.toString());
  return out.map((s) => s.trim()).toList();
}

int? _cents(String v) {
  final s = v.replaceAll(r'R$', '').replaceAll(' ', '');
  // Nubank usa ponto decimal; aceita vírgula também.
  final normalized = s.contains(',') && !s.contains('.') ? s.replaceAll(',', '.') : s.replaceAll(',', '');
  final d = double.tryParse(normalized);
  return d == null ? null : (d * 100).round();
}

String? _date(String v) {
  final iso = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(v);
  if (iso != null) return '${iso[1]}-${iso[2]}-${iso[3]}';
  final br = RegExp(r'^(\d{2})/(\d{2})/(\d{4})').firstMatch(v);
  if (br != null) return '${br[3]}-${br[2]}-${br[1]}';
  return null;
}

ImportResult parseNubankCsv(String text) {
  final rows = text.replaceAll('\r', '').split('\n').where((l) => l.trim().isNotEmpty).toList();
  if (rows.isEmpty) throw const FormatException('Arquivo vazio.');
  final header = _split(rows.first).map((h) => h.toLowerCase()).toList();
  final isCard = header.contains('title') && header.contains('amount');
  final isAccount = header.contains('valor') && (header.contains('descrição') || header.contains('descricao'));
  if (!isCard && !isAccount) {
    throw const FormatException('Não reconheci o formato. Use o CSV da fatura ou do extrato do Nubank.');
  }
  final iDate = header.indexOf(isCard ? 'date' : 'data');
  final iDesc = isCard ? header.indexOf('title') : header.indexWhere((h) => h.startsWith('descri'));
  final iVal = header.indexOf(isCard ? 'amount' : 'valor');
  final iId = header.indexOf('identificador');

  final lines = <ImportedLine>[];
  final seen = <String, int>{};
  var skipped = 0;
  for (final raw in rows.skip(1)) {
    final c = _split(raw);
    final date = c.length > iDate ? _date(c[iDate]) : null;
    final value = c.length > iVal ? _cents(c[iVal]) : null;
    if (date == null || value == null || value == 0) {
      skipped++;
      continue;
    }
    final desc = c.length > iDesc ? c[iDesc] : '';
    final bool income;
    if (isCard) {
      if (value < 0) {
        skipped++; // pagamento da fatura ou estorno
        continue;
      }
      income = false;
    } else {
      income = value > 0;
    }
    // Chave estável: o identificador do Nubank, ou data+descrição+valor (+ repetição).
    var key = iId >= 0 && c.length > iId && c[iId].isNotEmpty ? c[iId] : '$date|$desc|$value';
    final n = seen.update(key, (v) => v + 1, ifAbsent: () => 0);
    if (n > 0) key = '$key#$n';
    lines.add(ImportedLine(date: date, description: desc, amount: value.abs(), income: income, key: key));
  }
  return ImportResult(lines, skipped, isCard ? 'cartao' : 'conta');
}

/// Id que a linha importada ganha (igual ao de `AppDatabase.importLines`).
String importedEntryId(String accountId, String key) => 'imp-$accountId-${base64Url.encode(utf8.encode(key))}';

/// Para cada linha do extrato que parece já ter sido lançada à mão, o
/// lançamento parecido: mesmo tipo, mesmo valor e data até [days] dias de
/// diferença. Cada lançamento casa com uma linha só (a de data mais próxima).
/// Linhas já importadas antes não entram (a importação já as ignora).
Map<int, Entry> likelyDuplicates(
  List<ImportedLine> lines,
  Iterable<Entry> entries, {
  required Set<String> skipAccounts,
  int days = 3,
}) {
  final pool = [
    for (final e in entries)
      if (e.deletedAt == null &&
          !e.id.startsWith('imp-') &&
          e.type != EntryType.transferencia &&
          !skipAccounts.contains(e.accountId))
        e,
  ];
  final used = <String>{};
  final out = <int, Entry>{};
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    final d = DateTime.parse(l.date);
    Entry? best;
    var bestGap = days + 1;
    for (final e in pool) {
      if (used.contains(e.id) || e.amount != l.amount) continue;
      if ((e.type == EntryType.receita) != l.income) continue;
      final gap = DateTime.parse(e.date).difference(d).inDays.abs();
      if (gap < bestGap) {
        best = e;
        bestGap = gap;
      }
    }
    if (best != null) {
      used.add(best.id);
      out[i] = best;
    }
  }
  return out;
}
