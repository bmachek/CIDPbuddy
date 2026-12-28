import 'package:cidpbuddy/core/utils/number_text.dart';
import 'package:cidpbuddy/features/diary/services/batch_number_parser.dart';
import 'package:cidpbuddy/features/diary/services/label_photos.dart';
import 'package:cidpbuddy/features/diary/services/premed_timer_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('batch number from a label', () {
    final cases = <String, (List<String>, String?)>{
      'the labelled number beats the product name': (
        ['HYQVIA', '100 mg/ml', 'LOT: LE12A345'],
        'LE12A345',
      ),
      'German label': (['HIZENTRA 20 %', 'Ch.-B.: P100123456'], 'P100123456'),
      'both labels in one line': (['Lot/Ch.-B.: ab12c'], 'AB12C'),
      'number below its label': (['LOT', 'LE12A345'], 'LE12A345'),
      'label without a number is skipped': (['LOT', 'EXP 08 2027'], null),
      'no label: capitals alone are no batch number': (['PRIVIGEN'], null),
      'no label: letters and digits': (
        ['PRIVIGEN', '4362100012'],
        '4362100012',
      ),
      'the PZN is not a batch number': (['PZN 12345678'], null),
    };
    cases.forEach((name, c) {
      test(name, () => expect(BatchNumberParser.fromLabel(c.$1), c.$2));
    });
  });

  group('batch number from a code', () {
    const gs = '\u001d';
    const gtin = '04150123456782';
    final cases = <String, (String, String?)>{
      'GS1, batch last': (
        '01${gtin}21SER123${gs}1727063010LE12A345',
        'LE12A345',
      ),
      'GS1, batch before the serial': (
        '${gs}01${gtin}1727063010LE12A345${gs}21SER10X',
        'LE12A345',
      ),
      'GS1 with symbology prefix': (']d201${gtin}10B1${gs}17270630', 'B1'),
      'GS1 with brackets': ('(01)$gtin(21)S1(10)LE12(17)270630', 'LE12'),
      'GS1 without a batch': ('01${gtin}17270630', null),
      'GS1 whose serial never ends': ('01${gtin}21SER1727063010LE12', null),
      'IFA': (
        '[)>\u001e06${gs}9N111234567842${gs}1TLE12A345${gs}D270630\u001e\u0004',
        'LE12A345',
      ),
      'plain code': ('LE12A345', 'LE12A345'),
      'plain code that starts like GS1': ('0112345', '0112345'),
      'empty': ('  ', null),
    };
    cases.forEach((name, c) {
      test(name, () => expect(BatchNumberParser.fromCode(c.$1), c.$2));
    });
  });

  test('numbers are shown as they are stored', () {
    expect(numberText(12.5), '12.5');
    expect(numberText(0.25), '0.25');
    expect(numberText(100.0), '100');
    expect(numberText(0.1 + 0.2), '0.3');
    expect(numberText(null), '');
  });

  test('photos are stored without their folder', () {
    const old =
        '/var/mobile/Containers/Data/Application/X/Documents/charge_1.jpg';
    expect(LabelPhotos.storedName(old), 'charge_1.jpg');
    expect(LabelPhotos.isPhotoName(LabelPhotos.newName()), isTrue);
    expect(LabelPhotos.isPhotoName('../charge_1.jpg'), isFalse);
    expect(LabelPhotos.isPhotoName('charge_/../x.jpg'), isFalse);
  });

  group('timer settings', () {
    Future<SharedPreferences> prefs(Map<String, Object> values) {
      SharedPreferences.setMockInitialValues(values);
      return SharedPreferences.getInstance();
    }

    test('the settings page and the timer share one value', () async {
      final p = await prefs({});
      expect(
        PremedTimerSettings.minutes(p),
        PremedTimerSettings.defaultMinutes,
      );
      await PremedTimerSettings.setMinutes(p, 30);
      expect(PremedTimerSettings.minutes(p), 30);
      expect(PremedTimerSettings.volumeMl(p), 31);
    });

    test('a duration set in an earlier build counts', () async {
      final p = await prefs({'hyqvia_timer_duration': 20});
      expect(PremedTimerSettings.minutes(p), 20);
      await PremedTimerSettings.setVolumeMl(p, 10);
      expect(PremedTimerSettings.minutes(p), 9);
    });
  });
}
