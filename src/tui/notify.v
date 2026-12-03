module tui

// toast_layout returns (x0, width, text_len) for the toast box at
// terminal width w and message rune length msglen. Invariants:
// x0 >= 1 and x0 + width <= w - 1 (right edge inside the border col).
fn toast_layout(w int, msglen int) (int, int, int) {
	mut max_tw := w - 8
	if max_tw < 8 {
		max_tw = 8
	}
	mut tlen := msglen
	if tlen > max_tw {
		tlen = max_tw
	}
	if tlen < 0 {
		tlen = 0
	}
	mw := tlen + 5
	mut tx0 := w - 2 - mw
	if tx0 < 1 {
		tx0 = 1
	}
	return tx0, mw, tlen
}

// toast shows a top-right notification for ~2.5s (30fps frames).
fn (mut app App) toast(msg string) {
	app.toast_msg = msg
	app.toast_until = app.spin + 75
}

fn (app &App) has_toast() bool {
	return app.toast_msg != '' && app.spin <= app.toast_until
}

fn (mut app App) dismiss_toast() {
	app.toast_msg = ''
}
