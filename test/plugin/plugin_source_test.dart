import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/comments.dart';
import 'package:yesplaymusic/music/models.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/plugin/diagnostics.dart';
import 'package:yesplaymusic/plugin/plugin_source.dart';

import 'fixture.dart';

Matcher sourceError(SourceErrorKind k) =>
    throwsA(isA<SourceError>().having((e) => e.kind, 'kind', k));

void main() {
  late Directory tmp;
  late HttpServer server;
  late String plugins, data;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('ypm_psrc_');
    server = await fixtureServer();
    plugins = p.join(tmp.path, 'plugins');
    data = p.join(tmp.path, 'data');
  });
  tearDown(() async {
    await server.close(force: true);
    tmp.deleteSync(recursive: true);
  });

  // 插件在独立 isolate 里跑：搜索结果转成模型，歌曲标上插件 id；
  // 设置写进数据目录，重启后还在；没导出的操作 can() 为 false。
  test('plugin as a Source', () async {
    final s = await PluginSource.start(writeFixture(plugins), dataRoot: data);
    addTearDown(s.close);
    expect(s.can(Op.search), isTrue);
    expect(s.can(Op.album), isFalse);
    expect(s.ops, isNot(contains('misc')));
    await expectLater(s.album('x'), sourceError(SourceErrorKind.unsupported));

    await s.setSetting('server', 'http://127.0.0.1:${server.port}');
    if (!Platform.isWindows) {
      final settings = File(p.join(data, 'fixture', 'settings.json'));
      expect(settings.statSync().mode & 0x1FF, 0x180);
    }
    final r = await s.search('Hammer', SearchKind.tracks);
    expect(r.tracks.single.name, 'Hammer|1');
    expect(r.tracks.single.key, 'fixture:1');

    final st = await Sources()
        .let((ss) => ss..add(s))
        .stream(r.tracks.single, quality: 'lossless');
    expect(st.url, endsWith('/bin?q=lossless'));
    await expectLater(s.stream('bad'), sourceError(SourceErrorKind.failed));
    expect((await s.stream('own')).url, endsWith('/fixture/index.js'));
    await expectLater(s.lyrics('1'), sourceError(SourceErrorKind.signIn));

    await s.close();
    final again = await PluginSource.start(
      p.join(plugins, 'fixture'),
      dataRoot: data,
    );
    addTearDown(again.close);
    expect(again.setting('server'), 'http://127.0.0.1:${server.port}');
    await expectLater(
      again.close().then((_) => again.home()),
      sourceError(SourceErrorKind.failed),
    );
  });

  // Scrobbling：歌曲（含来源）、开始时间（UTC ISO 8601）和收听时长都传到插件。
  test('nowPlaying / scrobble', () async {
    final s = await PluginSource.start(writeFixture(plugins), dataRoot: data);
    addTearDown(s.close);
    expect(s.can(Op.nowPlaying), isTrue);
    expect(s.can(Op.scrobble), isTrue);
    const t = Track(id: '7', name: '晚风', source: 'local', duration: 200000);
    await s.nowPlaying(t);
    expect(await s.invoke('store', {'v': null}), [
      'now',
      {
        'id': '7',
        'source': 'local',
        'name': '晚风',
        'album': <String, Object?>{},
        'duration': 200000,
      },
    ]);
    await s.scrobble(
      t,
      startedAt: DateTime.utc(2026, 11, 24, 8, 30),
      playedMs: 100000,
    );
    final got = await s.invoke('store', {'v': null}) as List;
    expect(got[0], 'scrobble');
    expect((got[1] as Map)['startedAt'], '2026-11-24T08:30:00.000Z');
    expect((got[1] as Map)['played'], 100000);
    expect(((got[1] as Map)['track'] as Map)['source'], 'local');

    expect(s.can(Op.playEnded), isTrue);
    await s.playEnded(
      t,
      startedAt: DateTime.utc(2026, 11, 24, 8, 30),
      playedMs: 42000,
    );
    final ended = await s.invoke('store', {'v': null}) as List;
    expect(ended[0], 'playEnded');
    expect((ended[1] as Map)['startedAt'], '2026-11-24T08:30:00.000Z');
    expect((ended[1] as Map)['played'], 42000);
    expect(((ended[1] as Map)['track'] as Map)['id'], '7');
  });

  test('lookupLyrics sends only metadata and bounds the result', () async {
    final s = await PluginSource.start(writeFixture(plugins), dataRoot: data);
    addTearDown(s.close);
    expect(s.can(Op.lookupLyrics), isTrue);

    final hit = await s.lookupLyrics(
      title: 'plain',
      artists: ['A', 'B'],
      album: 'Al',
      durationMs: 1234,
    );
    expect(hit, isNotNull);
    expect(hit!.untimed, isTrue);
    expect(hit.lines.map((l) => l.text), ['line one', 'line two']);
    final sent = await s.invoke('store', {'v': null}) as List;
    expect(sent[0], 'lookup');
    expect(sent[1], {
      'title': 'plain',
      'artists': ['A', 'B'],
      'album': 'Al',
      'duration': 1234,
    });

    expect(
      await s.lookupLyrics(
        title: 'miss',
        artists: const [],
        album: '',
        durationMs: 0,
      ),
      isNull,
    );
    expect(
      await s.lookupLyrics(
        title: 'big',
        artists: const [],
        album: '',
        durationMs: 0,
      ),
      isNull,
      reason: 'over the 256 KiB bound is a miss',
    );
  });

  test(
    'followedArtists parses array and object forms and tags following',
    () async {
      final s = await PluginSource.start(writeFixture(plugins), dataRoot: data);
      addTearDown(s.close);
      expect(s.can(Op.followedArtists), isTrue);

      final (page1, more1) = await s.followedArtists(offset: 0);
      expect(page1.map((a) => a.id), ['fa1', 'fa2']);
      expect(page1.every((a) => a.following), isTrue);
      expect(more1, isTrue);

      final (page2, more2) = await s.followedArtists(offset: 2);
      expect(page2.map((a) => a.id), ['fa3']);
      expect(page2.single.following, isTrue);
      expect(more2, isFalse);

      await expectLater(
        s.followedArtists(offset: 99),
        throwsA(isA<SourceError>()),
      );
    },
  );

  // 评论：分页取、发评论带上被回复的 id、点赞；源报错时 CommentFeed 改回去。
  test('comments', () async {
    final s = await PluginSource.start(writeFixture(plugins), dataRoot: data);
    addTearDown(s.close);
    expect(s.can(Op.comments), isTrue);
    expect(s.can(Op.postComment), isTrue);

    final p1 = await s.comments('t1', sort: 'new');
    expect(p1.total, 3);
    expect(p1.more, isTrue);
    final c = p1.comments.single;
    expect(c.id, 'new-0');
    expect(c.userName, '晚风');
    expect(c.likes, 2);
    expect(c.replyTo?.userName, 'Sea');
    expect(c.replyTo?.text, '隔着一层水');

    final posted = await s.postComment('t1', '你好', replyTo: 'c9');
    expect(posted?.text, 't1:你好:c9');

    final feed = CommentFeed(s, 't1', CommentSort.hot);
    addTearDown(feed.dispose);
    while (feed.loading) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(feed.items.map((c) => c.id), ['hot-0']);
    await feed.loadMore();
    expect(feed.items.map((c) => c.id), ['hot-0', 'hot-1']);
    expect(feed.more, isFalse);

    await feed.like(feed.items.first);
    expect(feed.items.first.liked, isTrue);
    expect(feed.items.first.likes, 3);

    feed.items.add(const Comment(id: 'bad', text: ''));
    await expectLater(feed.like(feed.items.last), throwsA(anything));
    expect(feed.items.last.liked, isFalse);

    await feed.post('嗨');
    expect(feed.items.first.id, 'new');
    expect(feed.total, 4);
  });

  // 加载插件目录：坏的插件、重复 id 不影响其他插件，原因记下来。
  test('startPlugins skips bad ones', () async {
    writeFixture(plugins, id: 'good');
    Directory(p.join(plugins, 'broken')).createSync(recursive: true);
    File(p.join(plugins, 'broken', 'plugin.json')).writeAsStringSync('{');
    writeFixture(plugins, id: 'bad-main');
    File(p.join(plugins, 'bad-main', 'index.js'))
        .writeAsStringSync('export function search( {');
    final failed = <String, String>{};
    final ss = await startPlugins(plugins, dataRoot: data, failed: failed);
    for (final s in ss) {
      addTearDown(s.close);
    }
    expect(ss.map((s) => s.id), ['good']);
    expect(
      failed.keys.map(p.basename),
      unorderedEquals(['broken', 'bad-main']),
    );
    expect(failed[p.join(plugins, 'broken')], contains('不是合法 JSON'));
    expect(failed[p.join(plugins, 'bad-main')], contains('SyntaxError'));
  });

  // plugin.json 字段类型不对只算这一个插件失败，后面的照常启动。
  test('startPlugins: odd manifest fails alone', () async {
    Directory(p.join(plugins, 'a-odd')).createSync(recursive: true);
    File(p.join(plugins, 'a-odd', 'plugin.json'))
        .writeAsStringSync('{"id": 123, "name": ["x"]}');
    writeFixture(plugins, id: 'good');
    final failed = <String, String>{};
    final ss = await startPlugins(plugins, dataRoot: data, failed: failed);
    for (final s in ss) {
      addTearDown(s.close);
    }
    expect(ss.map((s) => s.id), ['good']);
    expect(failed.keys.map(p.basename), ['a-odd']);
  });

  // 诊断追踪记录成功和失败调用、保留堆栈，且绝不保存参数与返回值。
  test('call tracing preserves stacks without values', () async {
    final s = await PluginSource.start(writeFixture(plugins), dataRoot: data);
    addTearDown(s.close);
    final traces = <PluginCallTrace>[];
    s.onTrace = traces.add;

    await s.invoke('diagOk', {'secret': 'param-secret'});
    expect(traces.single.op, 'diagOk');
    expect(traces.single.success, isTrue);
    expect(traces.single.duration, greaterThanOrEqualTo(Duration.zero));
    expect(traces.single.error, isNot(contains('param-secret')));
    expect(traces.single.detail, isNot(contains('return-secret')));

    traces.clear();
    await expectLater(
      s.invoke('diagFail', {'secret': 'param-secret'}),
      throwsA(isA<SourceError>()),
    );
    final failed = traces.single;
    expect(failed.op, 'diagFail');
    expect(failed.success, isFalse);
    expect(failed.error, contains('diagnostic boom'));
    expect(failed.detail, contains('diagFail'));
    expect(failed.error, isNot(contains('param-secret')));
    expect(failed.detail, isNot(contains('param-secret')));
  });

  // 插件 console 输出会连同目录传回，以便归入对应诊断日志。
  test('console output reaches the plugin source listener', () async {
    final dir = writeFixture(plugins);
    final logs = <String>[];
    final s = await PluginSource.start(
      dir,
      dataRoot: data,
      onLog: (level, message) => logs.add('$level $message'),
    );
    addTearDown(s.close);
    await s.invoke('diagLog');
    expect(logs, contains('log diag visible'));
  });

  // 插件死循环被停用：调用方拿到原因，onStopped 告诉应用，之后的调用都失败。
  test('runaway plugin reports why it stopped', () async {
    final s = await PluginSource.start(writeFixture(plugins), dataRoot: data);
    addTearDown(s.close);
    final stopped = <String?>[];
    s.onStopped = (x) => stopped.add(x.stopped);
    await expectLater(s.invoke('spin'), throwsA(anything));
    await pumpEventQueue();
    expect(stopped, hasLength(1));
    expect(stopped.single, contains('5'));
    await expectLater(s.invoke('wait', {'ms': 1}), throwsA(anything));
    // 主动关闭不算「中途停掉」
    await s.close();
    expect(stopped, hasLength(1));
  }, timeout: const Timeout(Duration(seconds: 30)));
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
