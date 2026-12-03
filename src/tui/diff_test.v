module tui

fn test_is_diff_tool_matches_edit_write_heads() {
	assert is_diff_tool('edit(path, old, new)') == true
	assert is_diff_tool('write(path, content)') == true
	// other tools render as plain context
	assert is_diff_tool('read(path)') == false
	assert is_diff_tool('bash(ls)') == false
	assert is_diff_tool('') == false
}

fn test_classify_diff_line_marks_add_del_hunk() {
	assert classify_diff_line('+new line') == .add
	assert classify_diff_line('-old line') == .del
	assert classify_diff_line('@@ -1,3 +1,4 @@') == .hunk
	// file headers are meta, not add/del
	assert classify_diff_line('--- a/file') == .hunk
	assert classify_diff_line('+++ b/file') == .hunk
	assert classify_diff_line(' context') == .ctx
	assert classify_diff_line('plain output') == .ctx
	assert classify_diff_line('') == .ctx
}

fn test_diff_texts_prefix_suffix_stay_context() {
	out := diff_texts('a\nb\nc', 'a\nB\nc', 60)
	assert out.len == 4
	assert out[0] == DiffLine{ text: ' a', kind: .ctx }
	assert out[1] == DiffLine{ text: '-b', kind: .del }
	assert out[2] == DiffLine{ text: '+B', kind: .add }
	assert out[3] == DiffLine{ text: ' c', kind: .ctx }
}

fn test_diff_texts_identical_is_all_context() {
	out := diff_texts('a\nb', 'a\nb', 60)
	assert out.len == 2
	for dl in out {
		assert dl.kind == .ctx
	}
}

fn test_diff_texts_caps_long_output() {
	old_t := 'l1\nl2\nl3\nl4\nl5'
	new_t := 'm1\nm2\nm3\nm4\nm5'
	out := diff_texts(old_t, new_t, 4)
	assert out.len == 5 // 4 rows + trailer
	assert out.last().kind == .hunk
	assert out.last().text.contains('more lines')
}

fn test_render_tool_body_classifies_only_diff_tools() {
	body := '+added\n-removed\nplain'
	diff_rows := render_tool_body('edit(f, o, n)', body, true)
	assert diff_rows[0].kind == .add
	assert diff_rows[1].kind == .del
	assert diff_rows[2].kind == .ctx
	plain_rows := render_tool_body('read(f)', body, true)
	for r in plain_rows {
		assert r.kind == .ctx
	}
}

fn test_render_tool_body_collapsed_caps_with_hint() {
	mut body := ''
	for i in 0 .. 20 {
		body += '+line${i}\n'
	}
	collapsed := render_tool_body('write(f, c)', body.trim_space(), false)
	assert collapsed.len == diff_collapsed_lines + 1
	assert collapsed.last().kind == .hunk
	assert collapsed.last().text.contains('click head to expand')
	opened := render_tool_body('write(f, c)', body.trim_space(), true)
	assert opened.len == 20 // under the open cap: no trailer
}

fn test_render_tool_body_open_caps_hard() {
	mut body := ''
	for i in 0 .. 100 {
		body += '-line${i}\n'
	}
	opened := render_tool_body('edit(f, o, n)', body.trim_space(), true)
	assert opened.len == diff_open_lines + 1
	assert opened.last().text.contains('capped at')
}

fn test_diff_color_reuses_palette() {
	assert diff_color(.add) == c_user
	assert diff_color(.del) == c_err
	assert diff_color(.hunk) == c_tool
	assert diff_color(.ctx) == c_dim
}
