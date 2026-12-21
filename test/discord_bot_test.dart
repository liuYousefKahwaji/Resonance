import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonance/l10n/app_strings.dart';
import 'package:resonance/screens/settings/discord_bot_screen.dart';
import 'package:resonance/services/discord_bot/controller.dart';
import 'package:resonance/services/discord_bot/protocol.dart';
import 'package:resonance/services/discord_bot/transport.dart';
import 'package:resonance/widgets/player/play_in_discord.dart';

class _RealHttpOverrides extends HttpOverrides {}

HttpClient _realClient() => _RealHttpOverrides().createHttpClient(null);

const _id = '11111111-1111-4111-8111-111111111111';
const _second = '22222222-2222-4222-8222-222222222222';
const _identity = DiscordIdentity('100000000000000001', '200000000000000002', 'استوديو Studio');
const _voice = DiscordVoice('300000000000000003', 'غرفة الموسيقى Music Room');
const _url = 'https://www.youtube.com/watch?v=abcdefghijk';

Matcher _problem(String code) => isA<DiscordProblem>().having((e) => e.code, 'code', code);

class _MemoryStore implements DiscordLinkStore {
  String? value;
  bool failWrites = false;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String value) async {
    if (failWrites) throw StateError('Unavailable storage');
    this.value = value;
  }

  @override
  Future<void> clear() async => value = null;
}

class _Bot extends DiscordTransport {
  int submits = 0, revocations = 0, lookups = 0;
  bool loseResponse = false, committed = false, nullVoice = false, revokeOffline = false;
  DiscordVoice? lastVoice;
  DiscordBody? firstBody;
  String? lastId;
  Completer<void>? pause;
  DiscordReceipt get accepted => const DiscordReceipt(_id, DiscordQueueState.queued, _voice, 1, null);

  @override
  Future<DiscordSession> pair(Uri origin, String code, String platform, DiscordCancellation cancel) async =>
      DiscordSession(origin, 'rb1_${'A' * 43}', _identity);
  @override
  Future<DiscordLinkInfo> link(DiscordSession session, DiscordCancellation cancel) async =>
      DiscordLinkInfo(_identity, nullVoice ? null : _voice);
  @override
  Future<DiscordReceipt> enqueue(
    DiscordSession session,
    String id,
    DiscordVoice voice,
    DiscordBody body,
    DiscordCancellation cancel, {
    required void Function(int, int) progress,
  }) async {
    submits++;
    firstBody ??= body;
    lastVoice = voice;
    lastId = id;
    if (pause != null) await pause!.future;
    if (loseResponse) throw const DiscordProblem('NETWORK');
    return accepted;
  }

  @override
  Future<DiscordReceipt> lookup(DiscordSession session, String id, DiscordCancellation cancel) async {
    lookups++;
    if (!committed) throw const DiscordProblem('REQUEST_NOT_FOUND', status: 404);
    return accepted;
  }

  @override
  Future<void> disconnect(DiscordSession session, DiscordCancellation cancel) async {
    revocations++;
    if (revokeOffline) throw const DiscordProblem('NETWORK');
  }
}

DiscordBotController _controller(_Bot bot, _MemoryStore store) =>
    DiscordBotController(transport: bot, store: store, requestId: () => _id, delay: (_) async {});

void main() {
  test('strict origins, generated IDs, ASCII codes, and source URL boundaries', () {
    expect(parseDiscordOrigin('  HTTPS://Music.Example.org:8443/  ').toString(), 'https://music.example.org:8443');
    for (final bad in [
      'http://a.org',
      'https://a.org//',
      'https://u@a.org',
      'https://a.org?',
      'https://a.org#',
      'https://127.0.0.1',
      'https://a.org:65536',
      'https://a.org/api',
      'https://[::1]',
    ]) {
      expect(() => parseDiscordOrigin(bad), throwsA(_problem('ORIGIN')), reason: bad);
    }
    expect(normalizeDiscordCode(' abcd-efgh-jklm '), 'ABCDEFGHJKLM');
    expect(() => normalizeDiscordCode('abcd\tefgh-jklm'), throwsA(_problem('CODE_FORMAT')));
    final ids = List.generate(20, (_) => newDiscordRequestId());
    expect(ids.toSet().length, 20);
    expect(ids.every(validRequestId), isTrue);
    expect(discordPublicLink('https://music.youtube.com/watch?v=abcdefghijk&list=x'), _url);
    expect(discordPublicLink('https://youtu.be/abcdefghijk'), _url);
    const direct = 'https://media.example.org/Song%2bName.MP3';
    expect(discordPublicLink(direct), direct);
    for (final bad in [
      'https://example.org/watch?v=abcdefghijk',
      'https://youtu.be.evil.org/abcdefghijk',
      'https://music.youtube.com/playlist?list=x',
      'https://@www.youtube.com/watch?v=abcdefghijk',
      'https://example.org/audio.mp3?signature=x',
      'https://example.org:880/audio.mp3',
      'https://example.org/audio.mp3\n',
      'https://example.org/%a.mp3',
    ]) {
      expect(discordPublicLink(bad), isNull, reason: bad);
    }
  });

  test('lost POST receipt is recovered and concurrent taps cannot add a second item', () async {
    final bot = _Bot()
      ..pause = Completer<void>()
      ..loseResponse = true
      ..committed = true;
    final store = _MemoryStore();
    final controller = _controller(bot, store);
    addTearDown(controller.dispose);
    await controller.pair('https://music.example.org', 'ABCD-EFGH-JKLM');
    final session = controller.session!;
    final sending = controller.submit(
      owner: Object(),
      destination: _voice,
      confirmedSession: session,
      publicLink: _url,
    );
    await expectLater(
      controller.submit(owner: Object(), destination: _voice, confirmedSession: session, publicLink: _url),
      throwsA(_problem('BUSY')),
    );
    bot.pause!.complete();
    await sending;
    expect(bot.submits, 1);
    expect(bot.lookups, 1);
    expect(controller.receipt?.position, 1);
    final restored = _controller(bot, store);
    addTearDown(restored.dispose);
    await restored.restore();
    expect(restored.session?.origin, session.origin);
    expect(restored.session?.latest?.id, _id);
    expect(restored.session?.latest?.uncertain, false);
  });

  test('ambiguous upload retries identical file, key and channel and cleans only its export', () async {
    final bot = _Bot()..loseResponse = true;
    final controller = _controller(bot, _MemoryStore());
    addTearDown(controller.dispose);
    final root = await Directory.systemTemp.createTemp('discord-upload-');
    addTearDown(() async => root.delete(recursive: true));
    final folder = await root.createTemp('export-');
    final audio = File('${folder.path}/test.mp3');
    await audio.writeAsBytes([73, 68, 51, 7]);
    final source = File('${root.path}/original.mp3');
    await source.writeAsBytes([73, 68, 51, 7]);
    await controller.pair('https://music.example.org', 'ABCD-EFGH-JKLM');
    final owner = Object();
    controller.setVisible(owner, true);
    await expectLater(
      controller.submit(
        owner: owner,
        destination: _voice,
        confirmedSession: controller.session!,
        export: (_) async => audio,
      ),
      throwsA(_problem('UNCERTAIN')),
    );
    expect(bot.lookups, 4);
    expect(controller.canRetry(owner), isTrue);
    expect(await audio.exists(), isTrue);
    bot.loseResponse = false;
    await controller.retry(owner);
    expect(bot.submits, 2);
    expect(bot.lastId, _id);
    expect(bot.lastVoice?.id, _voice.id);
    expect(bot.firstBody?.file?.path, audio.path);
    expect(await audio.exists(), isFalse);
    expect(await source.exists(), isTrue);
    controller.setVisible(owner, false);
  });

  test('failed secure write revokes new link, offline disconnect retains it until Forget', () async {
    final bot = _Bot();
    final store = _MemoryStore()..failWrites = true;
    final controller = _controller(bot, store);
    addTearDown(controller.dispose);
    await expectLater(
      controller.pair('https://music.example.org', 'ABCD-EFGH-JKLM'),
      throwsA(_problem('PAIR_STORAGE')),
    );
    expect(bot.revocations, 1);
    expect(controller.session, isNull);
    store.failWrites = false;
    await controller.pair('https://music.example.org', 'ABCD-EFGH-JKLM');
    bot.revokeOffline = true;
    await expectLater(controller.disconnect(), throwsA(_problem('NETWORK')));
    expect(store.value, isNotNull);
    await controller.disconnect(forget: true);
    expect(store.value, isNull);
    expect(controller.session, isNull);
  });

  test('MP3 body checks the inclusive size boundary and detects a changed export', () async {
    final dir = await Directory.systemTemp.createTemp('discord-size-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/fixture.mp3');
    final output = await file.open(mode: FileMode.write);
    try {
      await output.truncate(discordUploadLimit);
      final valid = DiscordBody.mp3(file, await file.stat());
      await valid.verify();
      await output.truncate(discordUploadLimit + 1);
      await expectLater(valid.verify(), throwsA(_problem('SOURCE_CHANGED')));
      await expectLater(DiscordBody.mp3(file, await file.stat()).verify(), throwsA(_problem('TOO_LARGE')));
      await output.truncate(0);
      await expectLater(DiscordBody.mp3(file, await file.stat()).verify(), throwsA(_problem('INVALID_AUDIO')));
    } finally {
      await output.close();
    }
  });

  test('rejects redirects, oversized responses and protocol mismatches', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var mode = 'redirect';
    var hits = 0;
    server.listen((request) async {
      hits++;
      await request.drain<void>();
      final response = request.response;
      response.headers.contentType = ContentType.json;
      if (mode == 'redirect') {
        response.statusCode = 307;
        response.headers.set('location', '/other');
      } else if (mode == 'large') {
        response.write(jsonEncode({'padding': 'X' * 32768}));
      } else {
        response.statusCode = 201;
        response.write(jsonEncode({..._identity.toJson(), 'protocol': 'resobot.v2', 'token': 'rb1_${'A' * 43}'}));
      }
      await response.close();
    });
    final transport = DiscordTransport.loopbackForTest(server.port, clientFactory: _realClient);
    final origin = parseDiscordOrigin('https://music.example.org');
    for (final value in ['redirect', 'large', 'version']) {
      mode = value;
      await expectLater(
        transport.pair(origin, 'ABCD-EFGH-JKLM', 'android', DiscordCancellation()),
        throwsA(_problem('SERVICE')),
      );
    }
    expect(hits, 3);
  });

  test(
    'unmodified v1 fixture accepts real Dart requests and a real MP3',
    () async {
      const audioPath = String.fromEnvironment('RESOBOT_TEST_MP3');
      final transport = DiscordTransport.loopbackForTest(8787, clientFactory: _realClient);
      final cancel = DiscordCancellation();
      final origin = parseDiscordOrigin('https://fixture.example.org');
      final session = await transport.pair(origin, 'ABCD-EFGH-JKLM', 'windows', cancel);
      await expectLater(transport.pair(origin, 'ABCD-EFGH-JKLM', 'windows', cancel), throwsA(_problem('INVALID_CODE')));
      final info = await transport.link(session, cancel);
      await expectLater(transport.lookup(session, _id, cancel), throwsA(_problem('REQUEST_NOT_FOUND')));
      final body = DiscordBody.link(_url);
      void noProgress(int sent, int total) {}
      await expectLater(
        transport.enqueue(
          session,
          _id,
          const DiscordVoice('300000000000000004', ''),
          body,
          cancel,
          progress: noProgress,
        ),
        throwsA(_problem('VOICE_CHANGED')),
      );
      final sample = File(audioPath);
      final mp3 = DiscordBody.mp3(sample, await sample.stat());
      for (final (key, payload, index) in [(_id, body, 1), (_second, mp3, 2)]) {
        var bytes = 0;
        final receipt = await transport.enqueue(
          session,
          key,
          info.voice!,
          payload,
          cancel,
          progress: (sent, _) => bytes = sent,
        );
        expect(bytes, payload.length);
        expect(receipt.position, index);
        expect(receipt.voice.name, 'Music Room');
        expect(
          (await transport.enqueue(session, key, info.voice!, payload, cancel, progress: noProgress)).position,
          index,
        );
        expect((await transport.lookup(session, key, cancel)).position, index);
      }
      await expectLater(
        transport.enqueue(
          session,
          _id,
          info.voice!,
          DiscordBody.link('${_url.substring(0, _url.length - 1)}z'),
          cancel,
          progress: noProgress,
        ),
        throwsA(_problem('KEY_REUSED')),
      );
      await transport.disconnect(session, cancel);
      await expectLater(transport.link(session, cancel), throwsA(_problem('INVALID_TOKEN')));
    },
    skip: const String.fromEnvironment('RESOBOT_TEST_MP3').isEmpty
        ? 'Requires the supplied loopback fixture and a real MP3'
        : false,
  );

  testWidgets('Arabic settings fit a narrow screen and show the join prompt', (tester) async {
    final bot = _Bot()..nullVoice = true;
    final controller = _controller(bot, _MemoryStore());
    addTearDown(controller.dispose);
    await controller.pair('https://music.example.org', 'ABCD-EFGH-JKLM');
    tester.view.physicalSize = const Size(330, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: const [
          AppStrings.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: DiscordBotScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('بوت ديسكورد'), findsOneWidget);
    expect(find.text(_identity.guildName), findsOneWidget);
    expect(find.text('انضم إلى قناة صوتية ثم تحقق مجددًا.'), findsOneWidget);
    expect(Directionality.of(tester.element(find.text(_identity.guildName))), TextDirection.rtl);
    expect(tester.takeException(), isNull);
  });

  testWidgets('track action confirms destination before submitting', (tester) async {
    final bot = _Bot();
    final controller = _controller(bot, _MemoryStore());
    addTearDown(controller.dispose);
    await controller.pair('https://music.example.org', 'ABCD-EFGH-JKLM');
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: controller,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => playInDiscord(context, _url, 'Fixture track'),
                child: const Text('Open action'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open action'));
    await tester.pumpAndSettle();
    expect(bot.submits, 0);
    expect(find.text('Fixture track'), findsOneWidget);
    expect(find.text('Voice channel: ${_voice.name}'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pumpAndSettle();
    expect(bot.submits, 1);
    expect(find.text('Queued in ${_voice.name} · #1'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  });
}
