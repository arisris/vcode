module tui

import os

// isolate_home points HOME at a fresh empty dir so global custom commands
// (~/.config/vcode) can't leak into completion tests. Returns old HOME.
fn isolate_home() string {
	old := os.getenv('HOME')
	tmp := os.join_path(os.vtmp_dir(), 'vcode_tui_complete_test')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err.msg()) }
	os.setenv('HOME', tmp, true)
	return old
}

fn test_input_visuals_basic() {
	v := input_visuals('', 10)
	assert v.len == 1 && v[0].text == '' && v[0].start == 0 && v[0].end == 0
	v2 := input_visuals('ab\ncd', 10)
	assert v2.len == 2
	assert v2[0].text == 'ab' && v2[0].start == 0 && v2[0].end == 2
	assert v2[1].text == 'cd' && v2[1].start == 3 && v2[1].end == 5
	v3 := input_visuals('0123456789', 5)
	assert v3.len == 2
	assert v3[0].text == '01234' && v3[0].start == 0 && v3[0].end == 5
	assert v3[1].text == '56789' && v3[1].start == 5 && v3[1].end == 10
	v4 := input_visuals('ab\n', 10)
	assert v4.len == 2 && v4[1].text == '' && v4[1].start == 3
}

fn test_cursor_visual_roundtrip() {
	// single line wrap: byte offsets are ascii here
	inp := '0123456789'
	row, col := cursor_to_visual(inp, 0, 5)
	assert row == 0 && col == 0
	row2, col2 := cursor_to_visual(inp, 5, 5)
	assert row2 == 1 && col2 == 0
	row3, col3 := cursor_to_visual(inp, 10, 5)
	assert row3 == 1 && col3 == 5
	assert visual_to_rune(inp, 1, 0, 5) == 5
	assert byte_at_rune_idx(inp, visual_to_rune(inp, 1, 5, 5)) == 10
	// multiline: end of first line vs start of next
	ml := 'ab\ncd'
	r1, c1 := cursor_to_visual(ml, 2, 10)
	assert r1 == 0 && c1 == 2
	r2, c2 := cursor_to_visual(ml, 3, 10)
	assert r2 == 1 && c2 == 0
	assert visual_to_rune(ml, 0, 2, 10) == 2
	assert visual_to_rune(ml, 1, 0, 10) == 3
	// unicode roundtrip
	u := 'héllo'
	rb := byte_at_rune_idx(u, 2)
	assert rune_idx_at_byte(u, rb) == 2
	assert byte_at_rune_idx(u, 99) == u.len
}

fn test_ensure_input_scroll() {
	assert ensure_input_scroll(0, 0, 3) == 0
	assert ensure_input_scroll(0, 7, 8) == 0
	assert ensure_input_scroll(0, 8, 9) == 1
	assert ensure_input_scroll(5, 2, 20) == 2
	assert ensure_input_scroll(0, 19, 20) == 12
}

fn test_input_selection() {
	mut app := &App{}
	app.input = 'hello world'
	app.input_y = 10
	app.input_y0 = 10
	app.input_rows = 1
	app.input_x0 = 5
	app.handle_click(5 + 0, 10)
	assert app.isel_active == true
	assert app.sel_active == false
	app.drag_select(5 + 5, 10)
	assert app.input_selected_text() == 'hello'
	// reversed: anchor at 5, drag back to 0
	app.handle_click(5 + 5, 10)
	app.drag_select(5 + 0, 10)
	assert app.input_selected_text() == 'hello'
	// clamp past end
	app.handle_click(5 + 0, 10)
	app.drag_select(5 + 99, 10)
	assert app.input_selected_text() == 'hello world'
	// Esc path clears both selections
	app.sel_active = true
	app.clear_selection()
	assert app.isel_active == false && app.sel_active == false
}

fn test_input_multiline_select() {
	mut app := &App{}
	app.input = 'ab\ncd'
	app.input_y0 = 10
	app.input_y = 10
	app.input_rows = 2
	app.input_x0 = 5
	app.input_scroll = 0
	// click start of second line, drag to its end
	app.handle_click(5 + 0, 11)
	app.drag_select(5 + 2, 11)
	assert app.input_selected_text() == 'cd'
	// span across the newline
	app.handle_click(5 + 1, 10)
	app.drag_select(5 + 1, 11)
	assert app.input_selected_text() == 'b\nc'
}

fn test_insert_text_and_vert_move() {
	mut app := &App{}
	app.insert_text('ab')
	assert app.input == 'ab' && app.cursor == 2
	app.cursor = 1
	app.insert_newline()
	assert app.input == 'a\nb' && app.cursor == 2
	// cursor sits at start of line 2; up goes to start of line 1, down back
	assert app.move_cursor_vert(true, 80) == true
	assert app.cursor == 0
	assert app.move_cursor_vert(false, 80) == true
	assert app.cursor == 2
	// paste with CRLF normalizes
	app.input = ''
	app.cursor = 0
	app.insert_text('x\r\ny')
	assert app.input == 'x\ny'
	// line bounds
	app.cursor = 1
	a, b := app.line_bounds()
	assert a == 0 && b == 1
}

// feed_keys with no newline is a plain insert (paced typing, single read).
fn test_feed_keys_plain_insert() {
	mut app := &App{}
	app.feed_keys('hello')
	assert app.input == 'hello'
	assert app.cursor == 5
}

// a batch whose only newline is trailing is a typed line plus Enter: the
// line submits like a paced Enter instead of landing as a literal newline.
// busy refuses the submit and keeps the draft (no worker spawned).
fn test_feed_keys_single_newline_submits() {
	mut app := &App{}
	app.busy = true
	app.feed_keys('hello\n')
	assert app.input == 'hello'
	assert app.status == 'busy — this tab is already running'
}

// length is irrelevant: real prompts routinely exceed 72 chars and still
// arrive batched with their Enter (scripted input, tmux, post-freeze flush).
fn test_feed_keys_long_line_submits() {
	mut app := &App{}
	app.busy = true
	long := 'x'.repeat(200) + '\n'
	app.feed_keys(long)
	assert app.input == 'x'.repeat(200)
	assert app.status == 'busy — this tab is already running'
}

// slash batches complete + run: '/compact' buried in a burst still executes
// (when idle it would run the command; busy refuses with input cleared).
fn test_feed_keys_slash_batch_runs_command() {
	mut app := &App{}
	app.busy = true
	app.feed_keys('/compact\n')
	assert app.input == ''
	assert app.status == 'tab is busy — wait for the turn to finish'
}

// batches with interior newlines are pastes: newlines stay as draft.
fn test_feed_keys_paste_keeps_newlines() {
	mut app := &App{}
	app.busy = true
	app.feed_keys('l1\nl2\nl3')
	assert app.input == 'l1\nl2\nl3'
	app.input = ''
	app.cursor = 0
	app.feed_keys('l1\nl2\nl3\n')
	assert app.input == 'l1\nl2\nl3\n'
}

fn test_cmd_list_ascending() {
	old_home := isolate_home()
	defer {
		os.setenv('HOME', old_home, true)
	}
	for i in 1 .. cmd_list.len {
		assert cmd_list[i - 1].name < cmd_list[i].name
	}
	// '/' alone lists every command in that order
	mut app := &App{}
	app.input = '/'
	assert app.cmd_matches().len == cmd_list.len
}

fn test_cmd_matches_mcp_between_help_and_model() {
	old_home := isolate_home()
	defer {
		os.setenv('HOME', old_home, true)
	}
	mut app := &App{}
	app.input = '/m'
	cands := app.completion_list()
	ms := filter_completions(cands, app.input)
	mut names := []string{}
	for i in ms {
		names << cands[i].name
	}
	assert names == ['/mcp', '/model']
}

fn test_empty_box_geometry() {
	assert empty_box_w(200) == 72
	assert empty_box_w(100) == 72
	assert empty_box_w(40) == 38
	assert empty_box_w(8) == 10
	assert empty_box_x(100, 72) == 14
	assert empty_box_x(40, 38) == 1
	// narrow box wraps tighter than full width
	mut app := &App{}
	app.input_bw = 72
	assert app.input_vw() == 67
	app.input_bw = 0
	assert app.input_vw() == input_wrap_w(80)
}

fn test_logo_lines_ascii_width() {
	assert logo_lines.len == 5
	for ln in logo_lines {
		for ch in ln.runes() {
			// pure ASCII only: unambiguously single-cell on every
			// terminal (no block/ambiguous-width chars that can shear)
			assert int(ch) >= 32 && int(ch) < 127
		}
		assert ln.runes().len <= 32
	}
	mut lw := 0
	for ln in logo_lines {
		if ln.runes().len > lw {
			lw = ln.runes().len
		}
	}
	// block-centering pads every line to the widest, so the art
	// can never shear from per-line centering
	for ln in logo_lines {
		padded := if ln.runes().len < lw { ln + ' '.repeat(lw - ln.runes().len) } else { ln }
		assert padded.runes().len == lw
	}
}

fn test_empty_sub_ascii_centered() {
	// the subtitle is screen-centered under the logo: it must stay pure
	// ASCII (rune count == cell width) or it drifts off the logo axis
	for ch in empty_sub.runes() {
		assert int(ch) >= 32 && int(ch) < 127
	}
	assert empty_sub == 'New Session - type to begin'
}
