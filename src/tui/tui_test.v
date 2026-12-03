module tui

import agent
import term.ui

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

fn test_toast_show_expire_dismiss() {
	mut app := &App{}
	app.spin = 100
	assert app.has_toast() == false
	app.toast('Copied to clipboard')
	assert app.has_toast() == true
	app.spin = 100 + 75
	assert app.has_toast() == true
	app.spin = 100 + 76
	assert app.has_toast() == false
	app.spin = 0
	app.toast('hi')
	app.dismiss_toast()
	assert app.has_toast() == false
}

fn test_toast_click_dismisses() {
	mut app := &App{}
	app.spin = 0
	app.toast('hi')
	// rect normally set during draw; fake it here
	app.toast_x0 = 60
	app.toast_x1 = 80
	app.toast_y0 = 2
	app.toast_y1 = 5
	app.handle_click(75, 3)
	assert app.has_toast() == false
}

fn test_toast_layout_bounds() {
	for w in [20, 21, 52, 80, 90, 200] {
		for ml in [0, 1, 5, 19, 50, 200] {
			x0, mw, tlen := toast_layout(w, ml)
			assert x0 >= 1, 'x0 ${x0} w=${w} ml=${ml}'
			assert x0 + mw <= w - 1, 'right ${x0 + mw} w=${w} ml=${ml}'
			assert tlen >= 0 && tlen <= ml
			assert mw == tlen + 5
		}
	}
}

fn test_parse_git_head() {
	assert parse_git_head('ref: refs/heads/master\n') == 'master'
	assert parse_git_head('ref: refs/heads/feat/x\n') == 'x'
	assert parse_git_head('abc1234def5678\n') == 'abc1234'
	assert parse_git_head('') == ''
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

fn test_extract_selection_single_row() {
	lines := ['hello world']
	assert extract_selection(lines, 0, 0, 0, 5) == 'hello'
	assert extract_selection(lines, 0, 6, 0, 11) == 'world'
	// reversed anchor
	assert extract_selection(lines, 0, 5, 0, 0) == 'hello'
	// empty span
	assert extract_selection(lines, 0, 3, 0, 3) == ''
	// clamped to row
	assert extract_selection(lines, 0, 6, 0, 99) == 'world'
}

fn test_extract_selection_multi_row() {
	lines := ['aaa', 'bbb', 'ccc']
	assert extract_selection(lines, 0, 1, 2, 2) == 'aa\nbbb\ncc'
	assert extract_selection(lines, 2, 2, 0, 1) == 'aa\nbbb\ncc'
	// out-of-range rows clamp
	assert extract_selection(lines, -5, 0, 99, 99) == 'aaa\nbbb\nccc'
	assert extract_selection([], 0, 0, 0, 1) == ''
}

fn test_click_drag_selects_text() {
	mut app := &App{}
	app.drawn = ['hello world', 'second line']
	app.tview_h = 10
	app.tview_top = 0
	// click on 'hello' (x=2 is line start, col 0 = 'h')
	app.handle_click(2 + 0, 2)
	assert app.sel_active == true
	app.drag_select(2 + 5, 2)
	assert app.selected_text() == 'hello'
	// click outside transcript clears
	app.handle_click(5, 19)
	assert app.sel_active == false
	// empty selection copies nothing (status untouched)
	app.copy_selection()
	assert app.status == ''
}

fn test_find_hit_body_and_close() {
	hits := [
		TabHit{ x0: 1, x1: 9, idx: 0 },
		TabHit{ x0: 9, x1: 10, idx: 0, close: true },
		TabHit{ x0: 11, x1: 19, idx: 1 },
		TabHit{ x0: 19, x1: 20, idx: 1, close: true },
	]
	assert find_hit(0, hits) == -1
	assert find_hit(1, hits) == 0
	assert find_hit(8, hits) == 0
	// x1 is exclusive: 9 belongs to the close box
	assert find_hit(9, hits) == 1
	assert find_hit(10, hits) == -1
	assert find_hit(11, hits) == 2
	assert find_hit(19, hits) == 3
	assert find_hit(20, hits) == -1
	assert hits[find_hit(9, hits)].close == true
	assert hits[find_hit(8, hits)].close == false
}

fn test_session_lines_marks_active() {
	mut app := &App{}
	app.sessions = [
		Session{ id: 's1', title: 'main', model: 'm' },
		Session{ id: 's2', title: 'fix', model: 'm' },
	]
	app.active = 1
	lines := app.session_lines()
	assert lines.len == 2
	assert lines[0].starts_with('○ 1 main')
	assert lines[1].starts_with('● 2 fix')
}

fn test_close_last_tab_resets_fresh() {
	mut app := &App{}
	app.sessions = [Session{ id: 's1', title: 'hello', model: 'm' }]
	app.sessions[0].transcript = [Block{ kind: 'user', body: 'hi' }]
	app.active = 0
	app.close_tab_at(0)
	assert app.sessions.len == 1
	assert app.active == 0
	assert app.sessions[0].transcript.len == 0
	assert app.transcript.len == 0
	assert app.status == 'session closed'
}

fn test_close_active_moves_to_neighbor() {
	mut app := &App{}
	app.sessions = [
		Session{ id: 's1', title: 'a', model: 'm' },
		Session{ id: 's2', title: 'b', model: 'm' },
		Session{ id: 's3', title: 'c', model: 'm' },
	]
	app.active = 1
	app.close_tab_at(1)
	assert app.sessions.len == 2
	assert app.sessions[app.active].title == 'c'
}

fn test_switch_tab_swaps_state() {
	mut app := &App{}
	app.sessions = [
		Session{ id: 's1', title: 'a', model: 'm', transcript: [Block{ kind: 'user', body: 'hi' }] },
		Session{ id: 's2', title: 'b', model: 'm' },
	]
	app.transcript = [Block{ kind: 'user', body: 'live' }]
	app.active = 0
	assert app.switch_tab(1) == true
	assert app.active == 1
	assert app.sessions[0].transcript.len == 1
	assert app.sessions[0].transcript[0].body == 'live'
	assert app.transcript.len == 0
}

fn test_switch_tab_allowed_when_busy() {
	mut app := &App{}
	app.sessions = [
		Session{ id: 's1', title: 'a', model: 'm' },
		Session{ id: 's2', title: 'b', model: 'm' },
	]
	app.active = 0
	app.sessions[0].busy = true
	app.busy = true
	assert app.switch_tab(1) == true
	assert app.active == 1
}

fn test_switch_tab_refused_when_pending() {
	mut app := &App{}
	app.sessions = [
		Session{ id: 's1', title: 'a', model: 'm' },
		Session{ id: 's2', title: 'b', model: 'm' },
	]
	app.active = 0
	app.has_pending = true
	assert app.switch_tab(1) == false
	assert app.active == 0
	assert app.status == 'answer the pending approval first (y/a/n)'
}

fn test_wheel_direction_compensates_v_inversion() {
	mut app := &App{}
	app.view_top = 10
	app.follow = true
	// physical wheel-up arrives as .down (V maps SGR Cb=64 to .down):
	// it must move toward older content (view_top decreases)
	on_event(&ui.Event{ typ: .mouse_scroll, direction: .down }, app)
	assert app.view_top == 7
	assert app.follow == false
	// physical wheel-down arrives as .up: toward newer content
	on_event(&ui.Event{ typ: .mouse_scroll, direction: .up }, app)
	assert app.view_top == 10
	// clamps at zero
	app.view_top = 1
	on_event(&ui.Event{ typ: .mouse_scroll, direction: .down }, app)
	assert app.view_top == 0
}

fn test_toggle_tool_at() {
	mut app := &App{
		transcript: [
			Block{ kind: 'user', body: 'hi' },
			Block{ kind: 'tool', head: 'read(f)', body: 'content here' },
		]
	}
	// head occupies drawn lines [1..2) in a fresh draw layout
	app.tool_heads = [ToolHead{ blk: 1, first: 1, last: 2 }]
	assert app.transcript[1].open == false
	assert app.toggle_tool_at(1) == true
	assert app.transcript[1].open == true
	assert app.toggle_tool_at(1) == true
	assert app.transcript[1].open == false
	// misses: body line, user block, out of range
	assert app.toggle_tool_at(0) == false
	assert app.toggle_tool_at(2) == false
	assert app.toggle_tool_at(99) == false
	assert app.transcript[1].open == false
}

fn test_toggle_tool_anchors_viewport() {
	mut app := &App{
		transcript: [
			Block{ kind: 'tool', head: 'read(f)', body: 'content here' },
		]
	}
	app.tool_heads = [ToolHead{ blk: 0, first: 0, last: 1 }]
	// expanding from a pinned-bottom view must anchor: head keeps its row,
	// body pushes downward instead of yanking the viewport to the bottom
	app.follow = true
	app.view_top = 0
	assert app.toggle_tool_at(0) == true
	assert app.transcript[0].open == true
	assert app.follow == false
	assert app.view_top == 0
}

fn test_close_busy_tab_refused() {
	mut app := &App{}
	app.sessions = [
		Session{ id: 's1', title: 'a', model: 'm' },
		Session{ id: 's2', title: 'b', model: 'm', busy: true },
	]
	app.active = 0
	app.close_tab_at(1)
	assert app.sessions.len == 2
	assert app.status == 'tab is busy — wait for the turn to finish'
}

fn test_background_event_routes_to_session() {
	mut app := &App{}
	app.sessions = [
		Session{ id: 's1', title: 'a', model: 'm', busy: true },
		Session{ id: 's2', title: 'b', model: 'm', busy: true },
	]
	app.active = 0
	app.apply(agent.UiEvent{ kind: 'text_delta', text: 'hi', sid: 's2' })
	assert app.sessions[1].streaming == 'hi'
	assert app.streaming == ''
	app.apply(agent.UiEvent{ kind: 'turn_done', text: 'done', history: [], sid: 's2' })
	assert app.sessions[1].busy == false
	assert app.sessions[1].transcript.len == 1
}

fn test_session_lines_show_agent_and_busy() {
	mut app := &App{}
	app.sessions = [
		Session{ id: 's1', title: 'a', model: 'm', agent: 'plan' },
		Session{ id: 's2', title: 'b', model: 'm', agent: 'build', busy: true },
	]
	app.active = 0
	lines := app.session_lines()
	assert lines[0].contains('[plan]')
	assert lines[1].contains('[build]') && lines[1].contains('running')
}

fn test_cmd_list_ascending() {
	for i in 1 .. cmd_list.len {
		assert cmd_list[i - 1].name < cmd_list[i].name
	}
	// '/' alone lists every command in that order
	mut app := &App{}
	app.input = '/'
	assert app.cmd_matches().len == cmd_list.len
}
