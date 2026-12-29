// How StellarToml requests its files in a browser: without a client of the app
// the browser revalidates its cached copy, and any other client sends the
// request itself. The tests stand in for the `fetch` of the page.

@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/browser_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';
import 'package:web/web.dart' as web;

typedef FetchCall = ({String url, web.RequestInit init});

void main() {
  late List<FetchCall> calls;
  late JSPromise<web.Response> Function() answer;

  setUp(() {
    calls = [];
    final pageFetch = globalContext['fetch'];
    addTearDown(() => globalContext['fetch'] = pageFetch);
    globalContext['fetch'] = ((JSString url, web.RequestInit init) {
      calls.add((url: url.toDart, init: init));
      return answer();
    }).toJS;
  });

  void answerWith(String body, {int status = 200}) {
    answer = () => Future.value(
      web.Response(body.toJS, web.ResponseInit(status: status)),
    ).toJS;
  }

  final functions =
      <
        (
          String,
          String,
          Future<String?> Function({
            http.Client? httpClient,
            Map<String, String>? httpRequestHeaders,
          }),
        )
      >[
        (
          'fromDomain',
          'https://example.com/.well-known/stellar.toml',
          ({httpClient, httpRequestHeaders}) async =>
              (await StellarToml.fromDomain(
                'example.com',
                httpClient: httpClient,
                httpRequestHeaders: httpRequestHeaders,
              )).generalInformation.version,
        ),
        (
          'currencyFromUrl',
          'https://example.com/USD.toml',
          ({httpClient, httpRequestHeaders}) async =>
              (await StellarToml.currencyFromUrl(
                'https://example.com/USD.toml',
                httpClient: httpClient,
                httpRequestHeaders: httpRequestHeaders,
              )).name,
        ),
      ];

  for (final (name, url, read) in functions) {
    group(name, () {
      const body = 'VERSION = "Zürich €"\nname = "Zürich €"';

      test('revalidates the cached copy of the browser', () async {
        answerWith(body);

        expect(await read(), 'Zürich €');

        final (url: requested, :init) = calls.single;
        expect(requested, url);
        expect(init.cache, 'no-cache');
        expect(init.credentials, 'same-origin');
        expect(init.headers.dartify(), isEmpty);
      });

      test('sends the request headers of the app and no other', () async {
        answerWith(body);

        await read(
          httpRequestHeaders: {
            'X-Test': 'toml',
            'accept': '*/*',
            'Accept': 'a',
          },
        );

        expect(calls.single.init.headers.dartify(), {
          'X-Test': 'toml',
          'accept': 'a',
        });
      });

      test('reports the status of the answer', () async {
        answerWith(body, status: 404);

        await expectLater(
          read(),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'message',
              contains('status code 404'),
            ),
          ),
        );
      });

      test('reports a network error as the http package does', () async {
        globalContext['fetch'] =
            ((JSAny url, JSAny init) => globalContext
                    .getProperty<JSObject>('Promise'.toJS)
                    .callMethod<JSPromise>(
                      'reject'.toJS,
                      globalContext
                          .getProperty<JSFunction>('TypeError'.toJS)
                          .callAsConstructor<JSObject>('Failed to fetch'.toJS),
                    ))
                .toJS;

        final failures = <http.ClientException>[];
        for (final client in [null, BrowserClient()]) {
          try {
            await read(httpClient: client);
          } on http.ClientException catch (e) {
            failures.add(e);
          }
        }

        expect(failures.map((e) => e.message), [
          'Failed to fetch',
          'Failed to fetch',
        ]);
        expect(failures.map((e) => e.uri.toString()), [url, url]);
      });

      test('a browser client of the app sends the request itself', () async {
        answerWith(body);

        expect(await read(httpClient: BrowserClient()), 'Zürich €');

        final (url: requested, :init) = calls.single;
        expect(requested, url);
        expect(init.has('cache'), isFalse);
      });

      test('another client of the app sends the request itself', () async {
        final requested = <String>[];
        final client = MockClient((request) async {
          requested.add(request.url.toString());
          return http.Response('', 200);
        });

        await read(httpClient: client);

        expect(requested, [url]);
        expect(calls, isEmpty);
      });

      test('a client of runWithClient sends the request itself', () async {
        final requested = <String>[];
        await http.runWithClient(
          () => read(httpRequestHeaders: {'X-Test': 'toml'}),
          () => MockClient((request) async {
            requested.add('${request.url} ${request.headers['x-test']}');
            return http.Response('', 200);
          }),
        );

        expect(requested, ['$url toml']);
        expect(calls, isEmpty);
      });
    });
  }
}
