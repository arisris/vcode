module tui

import os

fn test_mention_span_basic() {
	at, end, q, ok := mention_span('improve file ini @tui/tui.v', 27)
	assert ok
	assert at == 17
	assert end == 27
	assert q == 'tui/tui.v'
}

fn test_mention_span_empty_query() {
	at, end, q, ok := mention_span('see @', 5)
	assert ok && at == 4 && end == 5 && q == ''
}

fn test_mention_span_email_ignored() {
	_, _, _, ok := mention_span('mail a@b.com', 8)
	assert !ok
}

fn test_mention_span_starts_at_zero() {
	at, _, q, ok := mention_span('@ma', 3)
	assert ok && at == 0 && q == 'ma'
}

fn test_mention_span_space_closes() {
	_, _, _, ok := mention_span('hi @a b', 6)
	assert !ok
}

fn test_mention_span_cursor_mid_token() {
	// cursor after '@tui': query is the left part, end is the token end
	at, end, q, ok := mention_span('@tui/tui.v', 4)
	assert ok && at == 0 && q == 'tui' && end == 10
}

fn test_mention_span_multiline() {
	at, _, q, ok := mention_span('first line\nsecond @li', 21)
	assert ok && at == 18 && q == 'li'
}

fn test_mention_span_paren_not_opener() {
	_, _, _, ok := mention_span('see(@x', 6)
	assert !ok
}

fn test_ignore_rules_subset() {
	r := IgnoreRules{ patterns: ['build/', '*.log', 'secret.txt', '/rooted.txt', 'dist/*'] }
	assert r.ignored('build/out.o', false)
	assert r.ignored('build', true)
	assert r.ignored('a/debug.log', false)
	assert r.ignored('secret.txt', false)
	assert r.ignored('sub/secret.txt', false)
	assert r.ignored('rooted.txt', false)
	assert r.ignored('dist/bundle.js', false)
	assert !r.ignored('src/main.v', false)
	assert !r.ignored('dist', true)
	assert !r.ignored('a/build/code.v', false) == false // nested build/ is ignored
}

fn test_rank_prefix_before_substring() {
	files := [MentionItem{'tui/tui.v', false}, MentionItem{'main.v', false},
		MentionItem{'tui/mention.v', false}]
	mm := rank_mentions(files, 'tui', 50)
	assert mm.len == 2
	assert files[mm[0]].path == 'tui/tui.v'
	assert files[mm[1]].path == 'tui/mention.v'
}

fn test_rank_empty_query_dirs_first() {
	files := [MentionItem{'b.v', false}, MentionItem{'a', true}, MentionItem{'c.v', false}]
	mm := rank_mentions(files, '', 50)
	assert mm.len == 3
	assert files[mm[0]].path == 'a'
}

fn test_rank_cap() {
	mut files := []MentionItem{}
	for i in 0 .. 10 {
		files << MentionItem{'f${i}.v', false}
	}
	mm := rank_mentions(files, 'f', 3)
	assert mm.len == 3
}

fn test_collect_files_skips_hidden_git_and_ignored() {
	root := os.join_path(os.temp_dir(), 'vcode_mention_test')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'src')) or { panic(err) }
	os.mkdir_all(os.join_path(root, '.git')) or { panic(err) }
	os.write_file(os.join_path(root, 'src', 'a.v'), 'x') or { panic(err) }
	os.write_file(os.join_path(root, 'src', 'a.log'), 'x') or { panic(err) }
	os.write_file(os.join_path(root, '.hidden'), 'x') or { panic(err) }
	os.write_file(os.join_path(root, '.env'), 'x') or { panic(err) }
	os.write_file(os.join_path(root, '.gitignore'), '*.log\n') or { panic(err) }
	defer {
		os.rmdir_all(root) or {}
	}
	rules := load_ignore(root)
	got := collect_files(root, rules, 5000)
	mut paths := []string{}
	for f in got {
		paths << f.path
	}
	assert 'src/a.v' in paths
	assert !('src/a.log' in paths)
	assert !('.hidden' in paths)
	assert !('.env' in paths)
	assert !paths.any(it.starts_with('.git'))
}

fn test_accept_mention_file() {
	mut app := &App{
		input:  'improve @tui/t'
		cursor: 12
	}
	app.mention_files = [MentionItem{'tui/tui.v', false}, MentionItem{'tui/mention.v', false}]
	mm := rank_mentions(app.mention_files, 'tui/t', 50)
	assert mm.len > 0
	stayed := app.accept_mention(mm)
	assert !stayed
	assert app.input == 'improve @tui/tui.v '
	assert app.cursor == app.input.len
}

fn test_accept_mention_dir_drills_in() {
	mut app := &App{
		input:  'see @t'
		cursor: 5
	}
	app.mention_files = [MentionItem{'tui', true}, MentionItem{'tools.v', false}]
	mm := rank_mentions(app.mention_files, 't', 50)
	stayed := app.accept_mention(mm)
	assert stayed
	assert app.input == 'see @tui/'
	// mention still active for drill-in
	_, _, q, ok := mention_span(app.input, app.cursor)
	assert ok && q == 'tui/'
}

fn test_mention_matches_slash_wins() {
	mut app := &App{
		input:  '/mo'
		cursor: 3
	}
	mm, _, _ := app.mention_matches()
	assert mm.len == 0
}

fn test_spans_all_two_mentions() {
	sp := mention_spans_all('cek @a/b dan @c.v ok')
	assert sp.len == 2
	assert sp[0].start == 4 && sp[0].end == 8
	assert sp[1].start == 13 && sp[1].end == 17
}

fn test_spans_all_skips_email() {
	sp := mention_spans_all('mail a@b.com ke @c')
	assert sp.len == 1
	assert sp[0].start == 16 && sp[0].end == 18
}

fn test_spans_all_bare_at() {
	sp := mention_spans_all('cek @')
	assert sp.len == 1
	assert sp[0].start == 4 && sp[0].end == 5
}

fn test_spans_all_multiline() {
	sp := mention_spans_all('satu @a\ndua @b/c')
	assert sp.len == 2
	assert sp[0].start == 5 && sp[0].end == 7
	assert sp[1].start == 12 && sp[1].end == 16
}

fn test_spans_all_none() {
	assert mention_spans_all('plain text (a@b)').len == 0
	assert mention_spans_all('').len == 0
}
