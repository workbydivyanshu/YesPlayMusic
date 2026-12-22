import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/music/models.dart';

void main() {
  // 插件返回的 JSON（MyGo 插件协议的形状）能直接解析：嵌套对象、
  // 字符串形式的数字、缺省字段都要容忍。
  test('parses plugin-shaped album page', () {
    final page = AlbumPage.fromJson({
      'album': {
        'id': 'a1',
        'name': 'SOS',
        'artists': [
          {'id': 'sza', 'name': 'SZA'},
        ],
        'released': '2022-12-09',
      },
      'tracks': [
        {
          'id': 't1',
          'name': 'Kill Bill',
          'artists': [
            {'id': 'sza', 'name': 'SZA'},
          ],
          'album': {'id': 'a1', 'name': 'SOS'},
          'duration': '153947',
        },
        {'id': 't2', 'name': 'Snooze', 'unavailable': true},
        'not an object',
      ],
    });
    expect(page.album.year, 2022);
    expect(page.tracks.map((t) => (t.id, t.duration, t.unavailable)), [
      ('t1', 153947, false),
      ('t2', 0, true),
    ]);
    expect(page.tracks.first.artistNames, 'SZA');
  });

  // 同一个 id 在不同源里是不同的歌，key 要带上源。
  test('track key includes source', () {
    const t = Track(id: '1', name: 'x');
    expect(t.withSource('demo').key, isNot(t.withSource('other').key));
  });

  // toJson 省略空值，fromJson 读回来不丢字段。
  test('track json round trip omits empties', () {
    const t = Track(
      id: '1',
      name: 'Moon River',
      source: 'local',
      artists: [Artist(id: 'f', name: 'Frank Ocean')],
      album: Album(id: 'a', name: 'Neon Nights', released: '2018'),
      duration: 188000,
    );
    final j = t.toJson();
    expect(j.containsKey('unavailable'), isFalse);
    expect(j.containsKey('url'), isFalse);
    final back = Track.fromJson(j);
    expect(
      (back.key, back.artistNames, back.album.year, back.duration),
      (t.key, t.artistNames, 2018, 188000),
    );
  });

  // plugin.json 的 playback/settings 解析，不认识的设置类型按 text。
  // 旧插件仍可能带 navigation 字段，会被忽略（侧边栏从不读它）。
  test('source info from manifest', () {
    final info = SourceInfo.fromJson({
      'id': 'example',
      'name': 'Example',
      'playback': 'remote',
      'settings': [
        {'key': 'apiKey', 'label': 'API Key'},
        {
          'key': 'q',
          'label': 'Quality',
          'type': 'select',
          'options': [
            {'value': 'hi', 'label': 'High'},
          ],
        },
      ],
    });
    expect(info.playback, Playback.remote);
    expect(info.settings.map((s) => s.type), ['text', 'select']);
    expect(info.settings.last.options.single.value, 'hi');
  });

  // 宿主从不渲染的字段已从协议移除；旧插件仍发送时按原样解析，只是忽略这些字段。
  test('browse ignores removed header, links and section fields', () {
    final b = Browse.fromJson({
      'title': 'Charts',
      'subtitle': 'Weekly',
      'imageUrl': 'https://example.com/h.jpg',
      'description': 'Top songs',
      'sections': [
        {
          'title': 'New',
          'subtitle': 'This week',
          'links': [
            {'title': 'More', 'page': 'more'},
          ],
          'morePage': 'new',
          'empty': 'Nothing yet',
          'pageTitle': 'New releases',
          'albums': [
            {'id': 'a', 'name': 'A'},
          ],
        },
      ],
    });
    final s = b.sections.single;
    expect(
      (s.title, s.subtitle, s.albums.single.id),
      ('New', 'This week', 'a'),
    );
    final acc = Account.fromJson({'id': 'u', 'name': 'U', 'page': 'mine'});
    expect((acc.id, acc.name), ('u', 'U'));
  });

  test('home sections carry a style and special modes', () {
    final b = Browse.fromJson({
      'sections': [
        {
          'style': 'modes',
          'modes': [
            {
              'title': '每日推荐',
              'note': '每天 6:00 更新',
              'tracks': [
                {'id': '1', 'name': 'A'},
              ],
            },
            {'title': '私人漫游', 'station': 'fm'},
            {'title': '私人雷达', 'playlist': '42'},
          ],
        },
        {
          'title': '推荐歌单',
          'style': 'shelf',
          'playlists': [
            {'id': 'p', 'name': 'P', 'subtitle': '2.7 万次播放'},
          ],
        },
      ],
    });
    final modes = b.sections.first.modes;
    expect(b.sections.first.style, 'modes');
    expect(modes.map((m) => m.title), ['每日推荐', '私人漫游', '私人雷达']);
    expect(modes[0].note, '每天 6:00 更新');
    expect(modes[0].tracks.single.name, 'A');
    expect(modes[1].station, 'fm');
    expect(modes[2].playlist, '42');
    expect(b.sections.last.playlists.single.subtitle, '2.7 万次播放');
  });

  test('track menu and menu results from plugins', () {
    final list = TrackMenu.fromJson([
      {'id': 'a', 'title': '复制链接', 'icon': 'arrow-right'},
    ]);
    expect(list.items.single.title, '复制链接');
    expect(list.hide, isEmpty);

    final full = TrackMenu.fromJson({
      'hide': ['similar'],
      'items': [
        {'id': 'b', 'title': '删除', 'danger': true},
      ],
    });
    expect(full.hide, {'similar'});
    expect(full.items.single.danger, isTrue);
    expect(TrackMenu.fromJson(null).items, isEmpty);

    final r = MenuResult.fromJson({
      'copy': 'https://x',
      'open': {'kind': 'artist', 'id': 7},
      'station': {'id': 'similar', 'seed': '9'},
    });
    expect(r.copy, 'https://x');
    expect((r.openKind, r.openId), ('artist', '7'));
    expect((r.station, r.seed), ('similar', '9'));
    expect(MenuResult.fromJson('nope').toast, '');
  });

  group('AudioStream.expiresAt', () {
    AudioStream stream(Object? expiresAt, {String url = 'https://x/a.mp3'}) {
      final j = <String, Object?>{'url': url, 'type': 'mp3'};
      if (expiresAt != null) j['expiresAt'] = expiresAt;
      return AudioStream.fromJson(j);
    }

    test('accepts finite positive safe-integer millisecond timestamps', () {
      expect(stream(1700000000000).expiresAt, 1700000000000);
      expect(stream(1700000000000.0).expiresAt, 1700000000000);
      expect(stream(9007199254740991).expiresAt, 9007199254740991);
      expect(stream(null).expiresAt, isNull);
    });

    test('rejects non-integers, non-positive, overflow, strings, bools', () {
      for (final v in [
        0,
        -5,
        1.5,
        '1700000000000',
        true,
        9007199254740992,
        double.infinity,
        double.nan,
      ]) {
        expect(stream(v).expiresAt, isNull, reason: '$v');
      }
    });

    test('file URLs never carry an expiry', () {
      expect(
        stream(1700000000000, url: 'file:///music/a.mp3').expiresAt,
        isNull,
      );
    });

    test('isExpired is true at and after the deadline', () {
      final s = stream(1000);
      expect(s.isExpired(DateTime.fromMillisecondsSinceEpoch(999)), isFalse);
      expect(s.isExpired(DateTime.fromMillisecondsSinceEpoch(1000)), isTrue);
      expect(s.isExpired(DateTime.fromMillisecondsSinceEpoch(1001)), isTrue);
      expect(
        stream(null).isExpired(DateTime.fromMillisecondsSinceEpoch(0)),
        isFalse,
      );
    });
  });

  test('hot searches from plugins', () {
    final hs = HotSearch.listFrom([
      {'word': '晚风', 'hint': '新歌'},
      {'word': ''},
      '稻香',
      3,
    ]);
    expect(hs.map((h) => h.word), ['晚风', '稻香']);
    expect(hs.first.hint, '新歌');
    expect(HotSearch.listFrom(null), isEmpty);
  });

  group('ContentRating', () {
    test('parseContentRating only accepts exact clean or explicit', () {
      expect(parseContentRating('clean'), ContentRating.clean);
      expect(parseContentRating('explicit'), ContentRating.explicit);
      for (final v in [null, '', 'Explicit', 'CLEAN', 'unknown', 1, true]) {
        expect(parseContentRating(v), isNull, reason: '$v');
      }
    });

    test('Track and Album round-trip contentRating without affecting availability', () {
      final track = Track.fromJson({
        'id': 't1',
        'name': 'Song [Explicit]',
        'contentRating': 'explicit',
      });
      expect(track.contentRating, ContentRating.explicit);
      expect(track.unavailable, isFalse);
      expect(track.toJson()['contentRating'], 'explicit');
      expect(Track.fromJson(track.toJson()).contentRating, ContentRating.explicit);

      final cleanTitleExplicitText = Track.fromJson({
        'id': 't2',
        'name': 'Song [Explicit]',
      });
      expect(cleanTitleExplicitText.contentRating, isNull);
      expect(cleanTitleExplicitText.unavailable, isFalse);
      expect(cleanTitleExplicitText.toJson().containsKey('contentRating'), isFalse);

      final album = Album.fromJson({
        'id': 'a1',
        'name': 'Album',
        'contentRating': 'clean',
      });
      expect(album.contentRating, ContentRating.clean);
      expect(album.toJson()['contentRating'], 'clean');
      expect(Album.fromJson(album.toJson()).contentRating, ContentRating.clean);
    });
  });
}
