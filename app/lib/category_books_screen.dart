import 'dart:async';

import 'package:flutter/material.dart';

import 'book_card.dart';
import 'book_screen.dart';
import 'library_store.dart';
import 'reader_screen.dart' show openBook;
import 'theme.dart';
import 'ui.dart';

/// The books on one shelf, picked from 分类: a book opened to read, or read
/// aloud from here.
class CategoryBooksScreen extends StatefulWidget {
  const CategoryBooksScreen({super.key, required this.store, required this.category});

  final LibraryStore store;
  final Category category;

  @override
  State<CategoryBooksScreen> createState() => _CategoryBooksScreenState();
}

class _CategoryBooksScreenState extends State<CategoryBooksScreen> {
  List<LibraryEntry>? _books;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final idx = await widget.store.index();
    if (mounted) setState(() => _books = idx.inCategory(widget.category.id));
  }

  /// The book's own page: what it is, and the way into reading it.
  Future<void> _open(LibraryEntry e) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => BookScreen(store: widget.store, entry: e)),
    );
    if (mounted) await _load();
  }

  /// Straight into the reader, at the saved place.
  Future<void> _read(LibraryEntry e) async {
    await openBook(context, widget.store, e);
    if (mounted) await _load();
  }

  Future<void> _actions(LibraryEntry e) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(e.title),
            SheetAction(
              icon: Icons.menu_book_rounded,
              label: '打开',
              detail: '书本详情与阅读',
              onTap: () => Navigator.pop(ctx, 'open'),
            ),
            SheetAction(
              icon: Icons.play_arrow_rounded,
              label: '开始朗读',
              detail: '从上次读到的地方继续',
              onTap: () => Navigator.pop(ctx, 'read'),
            ),
            const SizedBox(height: Gap.s),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (picked == 'open') await _open(e);
    if (picked == 'read') await _read(e);
  }

  @override
  Widget build(BuildContext context) {
    final books = _books;
    return Scaffold(
      body: DecoratedBox(
        decoration: Skin.groundDecoration(context),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ScreenTopBar(title: widget.category.name, onBack: () => Navigator.of(context).maybePop()),
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.page, 0, Gap.page, Gap.m),
                child: Text(
                  books == null ? '正在打开…' : books.isEmpty ? '这个分类还没有书。' : '共 ${books.length} 本书。点一本书打开，或朗读。',
                  style: Skin.label(context, size: 14, color: Skin.inkFaintOn(context)),
                ),
              ),
              Expanded(
                child: books == null || books.isEmpty
                    ? const SizedBox.shrink()
                    : FadeIn(
                        child: ListView.separated(
                          padding: const EdgeInsets.fromLTRB(Gap.page, 0, Gap.page, Gap.xl),
                          itemCount: books.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 10),
                          itemBuilder: (context, i) {
                            final e = books[i];
                            return BookRow(
                              key: ValueKey(e.id),
                              entry: e,
                              onOpen: () => _open(e),
                              onMenu: () => _actions(e),
                              onLongPress: () => _actions(e),
                            );
                          },
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
