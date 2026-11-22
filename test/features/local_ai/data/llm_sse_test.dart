import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_sse.dart';

void main() {
  test('multibyte UTF-8 and frames split across chunks stay intact', () async {
    const body = 'data: {"text":"你好"}\n\n';
    final bytes = utf8.encode(body);
    final cut = bytes.indexOf(utf8.encode('你')[0]) + 1;
    final events = await LlmSseDecoder()
        .decode(
          Stream.fromIterable([bytes.sublist(0, cut), bytes.sublist(cut)]),
        )
        .toList();

    expect(events.single.data, '{"text":"你好"}');
  });

  test('CRLF, multiline data and unknown event names are preserved', () async {
    final events = await LlmSseDecoder()
        .decode(
          Stream.value(
            utf8.encode('event: ping\r\ndata: a\r\ndata: b\r\n\r\n'),
          ),
        )
        .toList();

    expect(events.single.event, 'ping');
    expect(events.single.data, 'a\nb');
  });

  test('comments are ignored and colons in data are preserved', () async {
    const body =
        ': keep-alive\n'
        'event: custom\n'
        'id: 42\n'
        'retry: 1000\n'
        'data:value: with: colons\n\n';
    final events = await LlmSseDecoder()
        .decode(Stream.value(utf8.encode(body)))
        .toList();

    expect(events.single.event, 'custom');
    expect(events.single.data, 'value: with: colons');
  });

  test('a trailing frame is emitted at EOF without a blank line', () async {
    final events = await LlmSseDecoder()
        .decode(Stream.value(utf8.encode('event: ping\ndata: last')))
        .toList();

    expect(events.single.event, 'ping');
    expect(events.single.data, 'last');
  });

  test('a frame with only comments or fields is not emitted', () async {
    final events = await LlmSseDecoder()
        .decode(Stream.value(utf8.encode(': comment\nevent: ping\nid: 1\n\n')))
        .toList();

    expect(events, isEmpty);
  });

  test('an empty data field is still a frame', () async {
    final events = await LlmSseDecoder()
        .decode(Stream.value(utf8.encode('data:\n\n')))
        .toList();

    expect(events.single.data, '');
  });
}
