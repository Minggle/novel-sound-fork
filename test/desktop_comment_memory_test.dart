import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/comment_reply.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/comment_images.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';

Future<void> _show(
  WidgetTester tester,
  ReaderIdeasMemory memory,
  Future<BookCommentPage> Function(ParagraphIdeas, String?) comments, {
  Future<CommentReplyPage> Function(BookComment, String?)? replies,
  bool hideImages = false,
  Future<String> Function()? loadAuthorId,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 416,
          child: ReaderIdeasSheet(
            key: ObjectKey(memory),
            memory: memory,
            loadAuthorId: loadAuthorId,
            onDockClose: () {},
            ideas: const ChapterIdeas(
              paragraphs: [ParagraphIdeas(paraIndex: 1, count: 1)],
            ),
            preset: ReaderThemePreset.light,
            hideImages: hideImages,
            loadComments: comments,
            pagedReplyLoader: replies,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('restored replies use the current book author and thread owner', (
    tester,
  ) async {
    final memory = ReaderIdeasMemory();
    var pageLoads = 0;
    var replyLoads = 0;
    Future<void> open(String authorId) => _show(
      tester,
      memory,
      (_, _) async {
        pageLoads++;
        return const BookCommentPage(
          comments: [
            BookComment(
              id: 'thread',
              userId: '42',
              userName: '听海',
              text: '灯亮了吗？',
              authorLiked: true,
              replyCount: 2,
            ),
          ],
        );
      },
      replies: (_, _) async {
        replyLoads++;
        return const CommentReplyPage(
          replies: [
            CommentReply(id: 'a', userId: '123', userName: '夜航', text: '再等一章'),
            CommentReply(id: 'b', userId: '42', userName: '听海', text: '好'),
          ],
        );
      },
      loadAuthorId: () async => authorId,
    );

    await open('');
    await tester.tap(find.byKey(const Key('reader_reply_toggle_thread')));
    await tester.pumpAndSettle();
    expect(find.text('本书作者'), findsNothing);
    await _close(tester);
    await open('2_123');

    expect(pageLoads, 1);
    expect(replyLoads, 1);
    expect(find.text('作者赞过'), findsOneWidget);
    expect(find.text('楼主'), findsOneWidget);
    expect(find.text('本书作者'), findsOneWidget);
    expect(
      tester.getCenter(find.text('本书作者')).dy,
      closeTo(tester.getCenter(find.text('夜航')).dy, 1),
    );
    expect(find.text('作者'), findsNothing);
  });

  testWidgets(
    'restores scroll and loaded pages and resumes from the last cursor',
    (tester) async {
      final memory = ReaderIdeasMemory();
      final loads = <String?>[];
      Future<BookCommentPage> load(ParagraphIdeas _, String? cursor) async {
        loads.add(cursor);
        return switch (cursor) {
          null => const BookCommentPage(
            comments: [BookComment(id: 'one', text: '第一页')],
            hasMore: true,
            nextOffset: 11,
          ),
          '11' => BookCommentPage(
            comments: [
              for (int i = 0; i < 24; i++)
                BookComment(id: 'two-$i', text: '第二页 $i'),
            ],
            hasMore: true,
            nextOffset: 47,
          ),
          '47' => const BookCommentPage(
            comments: [BookComment(id: 'last', text: '最后一页')],
          ),
          _ => throw StateError('unexpected cursor'),
        };
      }

      ScrollController scroll() => tester
          .widget<ListView>(find.byKey(const Key('reader-ideas-comments')))
          .controller!;

      await _show(tester, memory, load);
      await tester.tap(find.text('加载更多评论'));
      await tester.pumpAndSettle();
      scroll().jumpTo(665);
      await tester.pumpAndSettle();
      expect(loads, [null, '11']);
      final row = find.byKey(const Key('reader-ideas-body-two-7'));
      final before = tester.getTopLeft(row);
      await _show(
        tester,
        ReaderIdeasMemory(),
        (_, _) async => const BookCommentPage(
          comments: [BookComment(id: 'one', text: '另一段')],
        ),
      );
      expect(scroll().offset, 0);
      expect(find.text('另一段', findRichText: true), findsOneWidget);
      await _show(tester, memory, load);
      expect(scroll().offset, 665);
      expect(tester.getTopLeft(row), before);
      expect(loads, [null, '11']);
      scroll().jumpTo(scroll().position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(loads, [null, '11', '47']);
      expect(find.text('最后一页', findRichText: true), findsOneWidget);
    },
  );

  testWidgets(
    'expanded and explicitly collapsed replies retain pages independently',
    (tester) async {
      final memory = ReaderIdeasMemory();
      final loads = <String?>[];
      Future<void> open() => _show(
        tester,
        memory,
        (_, _) async => const BookCommentPage(
          comments: [BookComment(id: 'one', text: '主评论', replyCount: 2)],
        ),
        replies: (_, cursor) async {
          loads.add(cursor);
          return cursor == null
              ? const CommentReplyPage(
                  replies: [CommentReply(id: 'a', text: '第一条')],
                  cursor: 'next',
                  hasMore: true,
                )
              : const CommentReplyPage(
                  replies: [CommentReply(id: 'b', text: '下一条')],
                );
        },
      );

      final toggle = find.byKey(const Key('reader_reply_toggle_one'));
      final replies = find.byKey(const Key('reader_reply_list_one'));
      await open();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await _close(tester);
      await open();
      expect(replies, findsOneWidget);
      await tester.tap(find.text('继续展开'));
      await tester.pumpAndSettle();
      expect(loads, [null, 'next']);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await _close(tester);
      await open();
      expect(replies, findsNothing);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.textContaining('第一条', findRichText: true), findsOneWidget);
      expect(find.textContaining('下一条', findRichText: true), findsOneWidget);
      expect(loads, [null, 'next']);
    },
  );

  testWidgets(
    'restoring never reveals folded bodies or previously revealed images',
    (tester) async {
      final memory = ReaderIdeasMemory();
      Future<void> open() => _show(
        tester,
        memory,
        (_, _) async => const BookCommentPage(
          comments: [
            BookComment(
              id: 'fold',
              text: '被折叠',
              collapsedByServer: true,
              replyCount: 1,
            ),
            BookComment(
              id: 'photo',
              text: '主评论',
              imageUrls: ['https://example.invalid/photo'],
            ),
          ],
        ),
        hideImages: true,
        replies: (_, _) async => const CommentReplyPage(
          replies: [CommentReply(id: 'a', text: '折叠的回复')],
        ),
      );

      final photo = find.byKey(const Key('reader_ideas_hidden_images_photo'));
      final folded = find.byKey(const Key('reader_ideas_expand_fold'));
      final replies = find.byKey(const Key('reader_reply_list_fold'));
      await open();
      await tester.tap(folded);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reader_reply_toggle_fold')));
      await tester.pumpAndSettle();
      expect(replies, findsOneWidget);
      await tester.tap(photo);
      await tester.pump();
      expect(find.byType(CommentImages), findsOneWidget);
      await _close(tester);
      await open();
      expect(find.byKey(const Key('reader-ideas-body-fold')), findsNothing);
      expect(replies, findsNothing);
      expect(photo, findsOneWidget);
      expect(find.byType(CommentImages), findsNothing);
      await tester.tap(folded);
      await tester.pumpAndSettle();
      expect(replies, findsNothing);
    },
  );

  testWidgets(
    'an empty page and a stale response do not replace a newer thread',
    (tester) async {
      final memory = ReaderIdeasMemory();
      final pending = Completer<BookCommentPage>();
      var loads = 0;
      Future<void> open() => _show(tester, memory, (_, _) async {
        loads++;
        if (loads == 1) return const BookCommentPage();
        if (loads == 2) return pending.future;
        return const BookCommentPage(
          comments: [BookComment(id: 'new', text: '新评论')],
        );
      });
      await open();
      await _close(tester);
      await open();
      await _close(tester);
      await open();
      pending.complete(
        const BookCommentPage(
          comments: [BookComment(id: 'old', text: '旧评论')],
        ),
      );
      await tester.pumpAndSettle();
      await _close(tester);
      await open();
      expect(loads, 3);
      expect(find.byKey(const Key('reader-ideas-body-new')), findsOneWidget);
      expect(find.byKey(const Key('reader-ideas-body-old')), findsNothing);
    },
  );
}
