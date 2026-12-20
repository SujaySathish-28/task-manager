import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow_mobile/core/errors/api_exception.dart';
import 'package:taskflow_mobile/features/assistant/data/contact_matcher.dart';
import 'package:taskflow_mobile/features/assistant/data/local_intent_fast_path.dart';
import 'package:taskflow_mobile/features/assistant/data/speech_audio_processor.dart';
import 'package:taskflow_mobile/features/assistant/data/speech_transcript_cleaner.dart';
import 'package:taskflow_mobile/features/assistant/data/voice_api.dart';
import 'package:taskflow_mobile/features/assistant/data/voice_platform.dart';

ContactCandidate contact(String id, String name, String number) =>
    ContactCandidate(contactId: id, name: name, number: number);

void main() {
  group('contact matcher', () {
    test('phonetic names match across spelling differences', () {
      final matches = rankContacts('Stephen', [
        contact('1', 'Steven', '111'),
        contact('2', 'Priya', '222'),
      ]);

      expect(matches.map((c) => c.name), ['Steven']);
    });

    test('exact matches suppress weaker phonetic neighbors', () {
      final matches = rankContacts('Stephen', [
        contact('1', 'Steven', '111'),
        contact('2', 'Stephen', '222'),
      ]);

      expect(matches.map((c) => c.name), ['Stephen']);
    });

    test('duplicate names and numbers remain ambiguous', () {
      final matches = rankContacts('Mom', [
        contact('1', 'Mom', '111'),
        contact('2', 'Mom', '222'),
      ]);

      expect(matches, hasLength(2));
    });

    test('full names and apostrophe spelling variants match', () {
      final full = rankContacts('Steven Jones', [
        contact('1', 'Steven Jones', '111'),
        contact('2', 'Stephen Jones', '222'),
      ]);
      expect(full.map((c) => c.name), ['Steven Jones']);

      final apostrophe = rankContacts("O'Connor", [
        contact('1', "Sean O'Connor", '333'),
        contact('2', 'Priya', '444'),
      ]);
      expect(apostrophe.map((c) => c.name), ["Sean O'Connor"]);

      final compact = rankContacts('oconnor', [
        contact('1', "Sean O'Connor", '333'),
      ]);
      expect(compact.map((c) => c.name), ["Sean O'Connor"]);
    });

    test('close spelling variants match without offering unrelated names', () {
      final matches = rankContacts('Katherine', [
        contact('1', 'Catherine', '111'),
        contact('2', 'Priya', '222'),
      ]);

      expect(matches.map((c) => c.name), ['Catherine']);
    });

    test('normalizes accents and punctuation', () {
      expect(normalizeContactName('  José-María  '), 'jose maria');
    });
  });

  group('speech transcript cleaner', () {
    test('collapses repeated sentences', () {
      expect(
        cleanSpeechTranscript('Open YouTube. Open YouTube.'),
        'Open YouTube.',
      );
    });

    test('collapses repeated multi-word blocks', () {
      expect(
        cleanSpeechTranscript('call Steven Jones call Steven Jones'),
        'call Steven Jones',
      );
    });

    test('preserves intentional double words and normal commands', () {
      expect(cleanSpeechTranscript('call Mom please'), 'call Mom please');
      expect(cleanSpeechTranscript('no no'), 'no no');
      expect(cleanSpeechTranscript('very very good'), 'very very good');
      expect(cleanSpeechTranscript('Play Play by Sia'), 'Play Play by Sia');
    });

    test('collapses token loops at three or more repetitions', () {
      expect(cleanSpeechTranscript('yes yes yes'), 'yes');
    });
  });

  group('speech audio processor', () {
    Float32List silence(int samples, [double amplitude = 0]) =>
        Float32List.fromList(List<double>.filled(samples, amplitude));

    test('trims leading and trailing near-silence', () {
      const rate = 16000;
      final samples = Float32List(rate);
      // Keep 0.2s of silence, 0.3s of speech, then 0.5s of silence.
      for (var i = rate ~/ 5; i < rate ~/ 5 + rate * 3 ~/ 10; i++) {
        samples[i] = 0.4;
      }

      final prepared = prepareSpeechSamples(samples, sampleRate: rate);

      expect(prepared.length, lessThan(samples.length));
      expect(prepared.length, greaterThan(rate * 3 ~/ 10));
      expect(prepared.any((s) => s > 0.1), isTrue);
    });

    test('boosts quiet speech without clipping', () {
      const rate = 16000;
      final samples = Float32List(rate);
      for (var i = rate ~/ 4; i < rate ~/ 2; i++) {
        samples[i] = 0.01;
      }

      final prepared = prepareSpeechSamples(samples, sampleRate: rate);
      final peak = prepared.fold<double>(
        0,
        (m, s) => s.abs() > m ? s.abs() : m,
      );

      expect(peak, greaterThan(0.01));
      expect(peak, lessThanOrEqualTo(1.0));
    });

    test('leaves silence-only audio unchanged', () {
      final samples = silence(16000);
      expect(prepareSpeechSamples(samples, sampleRate: 16000), same(samples));
    });
  });

  group('on-device voice API', () {
    test('fails closed instead of contacting a cloud voice service', () async {
      const api = OnDeviceVoiceApi();
      final chat = api.chat(
        transcript: 'Open YouTube',
        history: const [],
        timezone: 'UTC',
      );
      final confirm = api.confirm('pending-1');
      final speech = api.synthesizeSpeech('Hello');

      await expectLater(chat, throwsA(isA<ApiException>()));
      await expectLater(confirm, throwsA(isA<ApiException>()));
      await expectLater(speech, throwsA(isA<ApiException>()));
      api.close();
    });
  });

  group('fast local intent', () {
    test('routes clear call, find, and open commands', () {
      final call = fastLocalIntent('Call Stephen');
      expect(call?.action, 'initiate_call');
      expect(call?.arguments['contact_name'], 'Stephen');

      final find = fastLocalIntent('Look up the contact Steven');
      expect(find?.action, 'find_contact');
      expect(find?.arguments['contact_name'], 'Steven');

      final open = fastLocalIntent('Open YouTube');
      expect(open?.action, 'open_application');
      expect(open?.arguments['app_name'], 'YouTube');
    });

    test('leaves settings, data, and conversation to the model', () {
      expect(fastLocalIntent('Open Wi-Fi settings'), isNull);
      expect(fastLocalIntent('Open my tasks'), isNull);
      expect(fastLocalIntent('Create a task to buy milk'), isNull);
      expect(fastLocalIntent('What can you do?'), isNull);
    });
  });
}
