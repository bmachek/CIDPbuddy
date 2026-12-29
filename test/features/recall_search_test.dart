import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/features/diary/pages/recall_search_page.dart';
import 'package:cidpbuddy/features/diary/services/batch_search.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_harness.dart';

InfusionLogData _log(int id, String? batch, {int medication = 1}) =>
    InfusionLogData(
      id: id,
      date: DateTime(2026, 1, id),
      medicationId: medication,
      dosage: 4,
      batchNumber: batch,
    );

void main() {
  List<List<int>> search(String query, List<String?> batches) {
    final result = BatchSearch.find(query, [
      for (final (i, batch) in batches.indexed) _log(i + 1, batch),
    ]);
    return [
      [for (final log in result.exact) log.id],
      [for (final log in result.similar) log.id],
    ];
  }

  test('spelling does not matter, newest first', () {
    expect(
      search('P100-412 345', [
        'p100412345',
        null,
        '',
        'LOT: P100412345',
        'X9999',
      ]),
      [
        [4, 1],
        [],
      ],
    );
    expect(search('Ch.-B.: ab123', ['AB123']), [
      [1],
      [],
    ]);
    // Only a label when something separates it from the number.
    expect(BatchSearch.normalize('LOT123'), 'LOT123');
    expect(BatchSearch.normalize('CHB77'), 'CHB77');
  });

  test('a dose from several batches is found by each of them', () {
    expect(search('P1235', ['P1234, P1235; P1236']), [
      [1],
      [],
    ]);
  });

  test('numbers that may be the same are listed as similar', () {
    for (final (query, recorded) in [
      ('P1O0412', 'P100412'), // letter O
      ('SB12345', '5812345'),
      ('P10412', 'P100412'), // one missing
      ('P1004122', 'P100412'), // one too many
      ('P100142', 'P100412'), // swapped
      ('100412', 'P100412'), // prefix left out
      ('P100412', '01040123456789011727063010P100412'), // whole code scanned
    ]) {
      expect(search(query, [recorded]), [
        [],
        [1],
      ], reason: query);
    }
  });

  test('neighbouring batches are not confused', () {
    expect(search('P100412', ['P100413', 'P100422', 'K7']), [[], []]);
  });

  test('input is split into separate numbers', () {
    expect(BatchSearch.queries(' P123, p-123 ;;\nLOT P124, - '), [
      'P123',
      'LOT P124',
    ]);
    expect(search('P1', ['P1']), [[], []]);
  });

  test('recorded batches are grouped', () {
    final recorded = BatchSearch.recorded([
      _log(1, 'P123'),
      _log(2, 'P124'),
      _log(3, 'p 123'),
      _log(4, ''),
    ]);
    expect(
      [
        for (final (:batch, :logs) in recorded)
          (batch, logs.map((l) => l.id).join(',')),
      ],
      [('p 123', '3,1'), ('P124', '2')],
    );
  });

  group('page', () {
    final app = AppHarness();
    setUpAll(app.setUpAll);
    setUp(app.setUp);
    tearDown(app.tearDown);

    testWidgets('finds a batch, and never gives the all-clear', (tester) async {
      await app.db.delete(app.db.infusionLog).go();
      for (final (day, medication, batch) in [
        (1, app.seeded.infusionMedicationId, 'P100412'),
        (8, app.seeded.infusionMedicationId, null),
        (9, app.seeded.pillMedicationId, null),
      ]) {
        await app.db.insertInfusionLog(
          InfusionLogCompanion.insert(
            date: DateTime(2026, 6, day, 8),
            medicationId: medication,
            dosage: 4,
            batchNumber: Value(batch),
          ),
        );
      }
      await app.pumpPage(
        tester,
        const RecallSearchPage(),
        size: const Size(390, 1600),
      );
      expect(find.text('All recorded batches'), findsOneWidget);
      expect(find.text('1 infusion without a batch number'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'p100 412, X777777');
      await tester.pump();
      expect(find.text('p100 412: you had this batch'), findsOneWidget);
      expect(find.text('X777777: not recorded in the app'), findsOneWidget);
      expect(find.textContaining('This is not an all-clear'), findsOneWidget);
      expect(find.text('All recorded batches'), findsNothing);

      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump();
      expect(find.text('All recorded batches'), findsOneWidget);
      await app.unmount(tester);
    });
  });
}
