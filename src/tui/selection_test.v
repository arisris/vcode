module tui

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
	// click on 'hello' (x=2 is line start, col 0 = 'h'; transcript row 1)
	app.handle_click(2 + 0, 1)
	assert app.sel_active == true
	app.drag_select(2 + 5, 1)
	assert app.selected_text() == 'hello'
	// click outside transcript clears
	app.handle_click(5, 19)
	assert app.sel_active == false
	// empty selection copies nothing (status untouched)
	app.copy_selection()
	assert app.status == ''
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
