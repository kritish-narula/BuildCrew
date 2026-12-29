import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import 'feat2_logic.dart';

/// Draws the BuildCrew bill (GST invoice) from the bill JSON (`GET /customer/jobs/{id}/bill`, or the demo's twin).
/// English only: the PDF uses the built-in Helvetica font, so the rupee sign is printed as "Rs." and any
/// character outside Latin-1 (e.g. a Hindi name) is replaced by "?". Nothing is calculated here: every number comes from the bill.

const _brand = PdfColor.fromInt(0xFFEA580C);
const _ink = PdfColor.fromInt(0xFF1C1917);
const _soft = PdfColor.fromInt(0xFF57534E);
const _line = PdfColor.fromInt(0xFFE7E5E4);

/// Helvetica only knows Latin-1.
String pdfSafe(Object? v) {
  final s = (v ?? '').toString();
  final b = StringBuffer();
  for (final c in s.runes) {
    b.write(c == 0x20B9 ? 'Rs.' : (c < 256 ? String.fromCharCode(c) : '?'));
  }
  return b.toString();
}

String _rs(int paise) => 'Rs. ${inrPaise(paise, symbol: false)}';

/// The text lines of the bill in reading order. The PDF is drawn from the same data; tests read this.
List<String> billTextLines(J bill) {
  final c = (bill['customer'] as Map).cast<String, dynamic>();
  final g = (bill['gst'] as Map).cast<String, dynamic>();
  final lines = <String>[
    'BuildCrew', 'Bill no: ${bill['bill_no']}', 'Date: ${bill['date']}',
    'Billed to: ${c['business'] ?? c['name']}', if (c['gstin'] != null) 'GSTIN: ${c['gstin']}',
    'Site: ${bill['site_address']}',
    for (final l in ((bill['lines'] as List).cast<Map>()))
      '${l['kind']}: ${l['amount_paise']}',
    'Total paid: ${_rs((bill['total_paise'] as num).toInt())}',
    if (g['type'] == 'igst') 'IGST ${pctLabel(g['rate_pct'] as num)}%: ${g['igst_paise']}' else ...['CGST ${pctLabel((g['rate_pct'] as num) / 2)}%: ${g['cgst_paise']}', 'SGST ${pctLabel((g['rate_pct'] as num) / 2)}%: ${g['sgst_paise']}'],
    if (g['labour_gst'] is Map) 'Govt GST on work (${pctLabel(labourGstPct(g['labour_gst'] as Map))}%): ${bill['labour_gst_paise']}',
    if (bill['direct_payment'] is Map) _directLine((bill['direct_payment'] as Map).cast<String, dynamic>()),
    if (bill['note'] != null) '${bill['note']}',
    'Verify at ${(bill['verify_url'] as String).replaceFirst('https://', '')}',
  ];
  return [for (final x in lines) pdfSafe(x)];
}

/// Payment v3: the non-tax note for the part paid directly to the worker (outside BuildCrew), with its status.
String _directLine(J d) {
  final st = switch (d['state']) {
    'marked' => 'customer says paid, waiting for the worker',
    'confirmed' => 'confirmed by the worker',
    'auto' => 'confirmed (no reply from the worker in 48 h)',
    'not_paid' => 'worker says not received',
    'settled' => 'settled by BuildCrew support',
    _ => 'not paid yet',
  };
  final how = d['method'] == null ? '' : ' by ${d['method'] == 'cash' ? 'cash' : 'UPI'}${d['utr'] != null ? ' (ref ${d['utr']})' : ''}';
  return 'Paid directly to worker: ${_rs((d['amount_paise'] as num).toInt())} (outside BuildCrew, not part of this bill)$how - $st';
}

Future<Uint8List> buildBillPdf(J bill) async {
  final doc = pw.Document(title: 'BuildCrew bill ${bill['bill_no']}', author: 'BuildCrew');
  final seller = (bill['seller'] as Map).cast<String, dynamic>();
  final cust = (bill['customer'] as Map).cast<String, dynamic>();
  final gst = (bill['gst'] as Map).cast<String, dynamic>();
  final pay = (bill['payment'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
  final lines = (bill['lines'] as List).cast<Map>().map((e) => e.cast<String, dynamic>()).toList();
  // labour lines (team / old bills) and the v3 "advance held for the worker" line share the worker table
  final labour = lines.where((l) => l['kind'] == 'labour' || l['kind'] == 'advance').toList();
  final others = lines.where((l) => l['kind'] != 'labour' && l['kind'] != 'advance').toList();
  final advance = lines.any((l) => l['kind'] == 'advance');
  final direct = (bill['direct_payment'] as Map?)?.cast<String, dynamic>();
  final igst = gst['type'] == 'igst';
  final inclusive = gst['inclusive'] == true; // bills from before the v2 fee model: GST included in the fee
  final labourGst = (gst['labour_gst'] as Map?)?.cast<String, dynamic>();
  int n(String k) => ((bill[k] as num?) ?? 0).toInt();
  final half = pctLabel((gst['rate_pct'] as num) / 2);
  final labPct = labourGstPct(labourGst); // the rate stored on the payment: 5% now (old bills 18%)
  final labHalf = pctLabel(labPct / 2);

  pw.Widget t(Object? s, {double size = 10, bool bold = false, PdfColor color = _ink, pw.TextAlign? align}) =>
      pw.Text(pdfSafe(s), textAlign: align, style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal, color: color));

  pw.Widget cell(Object? s, {bool bold = false, pw.Alignment align = pw.Alignment.centerLeft, PdfColor color = _ink}) => pw.Container(
        alignment: align,
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 5),
        child: t(s, bold: bold, color: color, size: 9.5, align: align == pw.Alignment.centerRight ? pw.TextAlign.right : pw.TextAlign.left),
      );

  pw.Widget kv(String k, Object? v, {bool bold = false}) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 2),
        child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.SizedBox(width: 92, child: t(k, color: _soft, size: 9.5)),
          pw.Expanded(child: t(v, bold: bold, size: 9.5)),
        ]),
      );

  pw.Widget amountRow(String label, int paise, {bool bold = false, PdfColor color = _ink}) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 3),
        child: pw.Row(children: [
          pw.Expanded(child: t(label, bold: bold, color: color, size: bold ? 12 : 10)),
          t(_rs(paise), bold: bold, color: color, size: bold ? 12 : 10),
        ]),
      );

  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(36),
    build: (ctx) => [
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Expanded(
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text('BuildCrew', style: pw.TextStyle(fontSize: 24, fontWeight: pw.FontWeight.bold, color: _brand)),
            pw.SizedBox(height: 2),
            t(seller['name'], size: 10, color: _soft),
            if (seller['address'] != null) t(seller['address'], size: 9, color: _soft),
            if (seller['gstin'] != null) t('GSTIN ${seller['gstin']}', size: 9, color: _soft),
          ]),
        ),
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          t('BILL', size: 16, bold: true),
          pw.SizedBox(height: 2),
          t('No. ${bill['bill_no']}', bold: true, size: 10.5),
          t('Date: ${bill['date']}', size: 10),
        ]),
      ]),
      pw.SizedBox(height: 10),
      pw.Divider(color: _line, thickness: 1),
      pw.SizedBox(height: 6),
      kv('Billed to', cust['business'] ?? cust['name'], bold: true),
      if (cust['business'] != null && cust['name'] != null) kv('Contact', cust['name']),
      if (cust['gstin'] != null) kv('Customer GSTIN', cust['gstin']),
      if (cust['billing_address'] != null) kv('Billing address', cust['billing_address']),
      kv('Site address', bill['site_address']),
      if (pay['ref'] != null && '${pay['ref']}'.isNotEmpty) kv('Payment ref', pay['ref']),
      if (pay['paid_at'] != null) kv('Paid on', '${pay['paid_at']}'.split('T').first),
      pw.SizedBox(height: 14),
      pw.Table(
        border: pw.TableBorder(horizontalInside: pw.BorderSide(color: _line, width: 0.6), bottom: pw.BorderSide(color: _line, width: 0.6)),
        columnWidths: {
          0: pw.FlexColumnWidth(3.2),
          1: pw.FlexColumnWidth(2),
          2: pw.FlexColumnWidth(1.6),
          3: pw.FlexColumnWidth(2),
          4: pw.FlexColumnWidth(2.2),
        },
        children: [
          pw.TableRow(
            decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFFEDD5)),
            children: [
              cell('Worker', bold: true),
              cell('Trade', bold: true),
              cell('Days / qty', bold: true, align: pw.Alignment.centerRight),
              cell('Rate', bold: true, align: pw.Alignment.centerRight),
              cell('Amount', bold: true, align: pw.Alignment.centerRight),
            ],
          ),
          for (final l in labour)
            pw.TableRow(children: [
              cell(l['worker']),
              cell(l['trade']),
              cell(l['kind'] == 'advance' ? '${l['advance_pct'] ?? 25}% of ${_rs(((l['price_paise'] as num?) ?? 0).toInt())}' : '${l['qty']} ${l['unit']}${(l['qty'] as num) == 1 ? '' : 's'}',
                  align: pw.Alignment.centerRight),
              cell(_rs((l['rate_paise'] as num).toInt()), align: pw.Alignment.centerRight),
              cell(_rs((l['amount_paise'] as num).toInt()), align: pw.Alignment.centerRight),
            ]),
          for (final l in others)
            pw.TableRow(children: [
              cell(l['description'], color: (l['amount_paise'] as num) < 0 ? PdfColors.green800 : _ink),
              cell(l['sac'] != null ? 'SAC ${l['sac']}' : ''),
              cell(''),
              cell(''),
              cell(_rs((l['amount_paise'] as num).toInt()), align: pw.Alignment.centerRight, color: (l['amount_paise'] as num) < 0 ? PdfColors.green800 : _ink),
            ]),
        ],
      ),
      pw.SizedBox(height: 12),
      pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.SizedBox(
          width: 250,
          child: pw.Column(children: [
            amountRow(advance ? 'Advance held for the worker' : 'Labour charges (100% to the worker)', n('labour_paise')),
            if (n('labour_gst_paise') > 0) amountRow('Govt GST on work (${pctLabel(labPct)}%)', n('labour_gst_paise')),
            if (inclusive)
              amountRow('Platform charges (incl. GST)', n('platform_fee_paise') + n('urgent_fee_paise'))
            else ...[
              amountRow('Platform fee', n('platform_fee_paise') + n('offer_paise')),
              if (n('offer_paise') > 0) amountRow('Offer', -n('offer_paise'), color: PdfColors.green800),
              if (n('visiting_fee_paise') > 0) amountRow('Visiting fee', n('visiting_fee_paise')),
              if (n('fee_gst_paise') > 0) amountRow(n('visiting_fee_paise') > 0 ? 'GST on fees' : 'GST on platform fee', n('fee_gst_paise')),
              if (n('urgent_fee_paise') > 0) amountRow('Urgent fee (incl. GST)', n('urgent_fee_paise')),
            ],
            if (n('discount_paise') > 0) amountRow('Referral discount', -n('discount_paise'), color: PdfColors.green800),
            if (n('card_charge_paise') > 0) amountRow('Payment charges (card)', n('card_charge_paise')),
            pw.Divider(color: _line),
            amountRow('Total paid', (bill['total_paise'] as num).toInt(), bold: true),
          ]),
        ),
      ),
      pw.SizedBox(height: 14),
      pw.Container(
        padding: const pw.EdgeInsets.all(10),
        decoration: pw.BoxDecoration(border: pw.Border.all(color: _line), borderRadius: pw.BorderRadius.all(pw.Radius.circular(6))),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          t(inclusive ? 'GST on BuildCrew platform charges (${gst['rate_pct']}% included in the amount)'
              : 'GST on BuildCrew platform charges (${gst['rate_pct']}%, added on top)', bold: true, size: 10),
          pw.SizedBox(height: 4),
          amountRow('Taxable value', (gst['taxable_paise'] as num).toInt()),
          if (igst)
            amountRow('IGST ${gst['rate_pct']}%', (gst['igst_paise'] as num).toInt())
          else ...[
            amountRow('CGST $half%', (gst['cgst_paise'] as num).toInt()),
            amountRow('SGST $half%', (gst['sgst_paise'] as num).toInt()),
          ],
          if (labourGst != null) ...[
            pw.SizedBox(height: 8),
            t('Govt GST on work (${pctLabel(labPct)}%, collected by BuildCrew for the government)', bold: true, size: 10),
            amountRow('Taxable value (labour)', ((labourGst['taxable_paise'] as num?) ?? 0).toInt()),
            if (igst)
              amountRow('IGST ${pctLabel(labPct)}%', ((labourGst['igst_paise'] as num?) ?? 0).toInt())
            else ...[
              amountRow('CGST $labHalf%', ((labourGst['cgst_paise'] as num?) ?? 0).toInt()),
              amountRow('SGST $labHalf%', ((labourGst['sgst_paise'] as num?) ?? 0).toInt()),
            ],
          ],
        ]),
      ),
      if (direct != null) ...[
        pw.SizedBox(height: 10),
        pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(color: const PdfColor.fromInt(0xFFDBEAFE), borderRadius: pw.BorderRadius.all(pw.Radius.circular(6))),
          child: t(_directLine(direct), size: 10, bold: true),
        ),
      ],
      pw.SizedBox(height: 12),
      t(bill['note'], size: 9, color: _soft),
      pw.SizedBox(height: 14),
      t('Verify this bill at ${(bill['verify_url'] as String).replaceFirst('https://', '')}', bold: true, size: 10),
      pw.SizedBox(height: 2),
      t('This is a computer generated bill and needs no signature.', size: 8.5, color: _soft),
    ],
  ));
  return doc.save();
}

/// Writes the PDF to the app's documents folder (`bills/`) and returns the file.
Future<File> saveBillPdf(J bill) async {
  final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/bills');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final f = File('${dir.path}/${billFileName(bill)}');
  await f.writeAsBytes(await buildBillPdf(bill), flush: true);
  return f;
}

/// Save, then open the share sheet (WhatsApp, Drive, "Save to files"...).
Future<void> shareBillPdf(J bill) async {
  final f = await saveBillPdf(bill);
  await Share.shareXFiles([XFile(f.path, mimeType: 'application/pdf', name: billFileName(bill))],
      subject: 'BuildCrew bill ${bill['bill_no']}', text: 'BuildCrew bill ${bill['bill_no']} - ${inrPaise((bill['total_paise'] as num).toInt())}');
}
