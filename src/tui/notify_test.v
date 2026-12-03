module tui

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
