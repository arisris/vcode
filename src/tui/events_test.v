module tui

import term.ui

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

fn test_modal_nav_empty_lines_no_crash() {
	// regression: /mcp with no servers had zero rows and down-arrow
	// computed sel % 0 (SIGFPE killed the app)
	mut app := &App{}
	app.has_modal = true
	app.modal = Modal{
		title:      'mcp — servers'
		lines:      []
		selectable: true
		sel:        0
		tag:        'mcp'
	}
	on_event(&ui.Event{ typ: .key_down, code: .down }, app)
	assert app.has_modal == true
	assert app.modal.sel == 0
	on_event(&ui.Event{ typ: .key_down, code: .up }, app)
	assert app.modal.sel == 0
	// stale sel clamps into range instead of drifting out of bounds
	app.modal.lines = ['a', 'b']
	app.modal.sel = 99
	on_event(&ui.Event{ typ: .key_down, code: .down }, app)
	assert app.modal.sel == 0
	app.modal.sel = 99
	on_event(&ui.Event{ typ: .key_down, code: .up }, app)
	assert app.modal.sel == 0
	// normal wrap still works
	app.modal.sel = 1
	on_event(&ui.Event{ typ: .key_down, code: .down }, app)
	assert app.modal.sel == 0
	on_event(&ui.Event{ typ: .key_down, code: .up }, app)
	assert app.modal.sel == 1
}

fn test_mouse_move_tracks_hover() {
	mut app := &App{}
	on_event(&ui.Event{ typ: .mouse_move, x: 11, y: 1 }, app)
	assert app.hover_x == 10
	assert app.hover_y == 0
}
