module tui

import encoding.base64

// extract_selection returns the rune-wise text span [a..b] joined by newline.
fn extract_selection(lines []string, ar int, ac int, br int, bc int) string {
	if lines.len == 0 {
		return ''
	}
	mut r0 := ar
	mut c0 := ac
	mut r1 := br
	mut c1 := bc
	if r1 < r0 || (r1 == r0 && c1 < c0) {
		r0, r1 = r1, r0
		c0, c1 = c1, c0
	}
	if r0 < 0 {
		r0 = 0
		c0 = 0
	}
	if r1 >= lines.len {
		r1 = lines.len - 1
		c1 = lines[r1].runes().len
	}
	if r0 >= lines.len {
		return ''
	}
	mut out := []string{}
	for r in r0 .. r1 + 1 {
		rs := lines[r].runes()
		mut a := if r == r0 { c0 } else { 0 }
		mut b := if r == r1 { c1 } else { rs.len }
		if a < 0 {
			a = 0
		}
		if b > rs.len {
			b = rs.len
		}
		if b < a {
			b = a
		}
		out << rs[a..b].string()
	}
	return out.join('\n')
}

fn (mut app App) clear_selection() {
	app.sel_active = false
	app.isel_active = false
}

// row_selected reports whether absolute transcript row idx is selected.
fn (app &App) row_selected(idx int) bool {
	if !app.sel_active {
		return false
	}
	mut r0 := app.sel_arow
	mut r1 := app.sel_brow
	if r1 < r0 {
		r0, r1 = r1, r0
	}
	return idx >= r0 && idx <= r1
}

// sel_range returns the selected rune column span [s0..s1] on row idx,
// or (-1, -1) when the row has no selected cells.
fn (app &App) sel_range(idx int) (int, int) {
	if !app.row_selected(idx) || idx < 0 || idx >= app.drawn.len {
		return -1, -1
	}
	rs := app.drawn[idx].runes()
	mut r0 := app.sel_arow
	mut c0 := app.sel_acol
	mut r1 := app.sel_brow
	mut c1 := app.sel_bcol
	if r1 < r0 || (r1 == r0 && c1 < c0) {
		r0, r1 = r1, r0
		c0, c1 = c1, c0
	}
	mut a := if idx == r0 { c0 } else { 0 }
	mut b := if idx == r1 { c1 } else { rs.len }
	if a < 0 {
		a = 0
	}
	if b > rs.len {
		b = rs.len
	}
	if b <= a {
		return -1, -1
	}
	return a, b
}

fn (app &App) selected_text() string {
	if !app.sel_active {
		return ''
	}
	return extract_selection(app.drawn, app.sel_arow, app.sel_acol, app.sel_brow, app.sel_bcol)
}

// input_selected_text returns the selected input span (rune cols).
fn (app &App) input_selected_text() string {
	if !app.isel_active {
		return ''
	}
	rs := app.input.runes()
	mut a := app.isel_a
	mut b := app.isel_b
	if b < a {
		a, b = b, a
	}
	if a < 0 {
		a = 0
	}
	if b > rs.len {
		b = rs.len
	}
	if b <= a {
		return ''
	}
	return rs[a..b].string()
}

// copy_selection copies the active selection (input first) via OSC 52.
fn (mut app App) copy_selection() {
	itxt := app.input_selected_text()
	if itxt != '' {
		print('\x1b]52;c;' + base64.encode_str(itxt) + '\x1b\\')
		app.toast('Copied to clipboard')
		return
	}
	txt := app.selected_text()
	if txt == '' {
		return
	}
	print('\x1b]52;c;' + base64.encode_str(txt) + '\x1b\\')
	app.toast('Copied to clipboard')
}

// term_w returns the terminal width, defaulting to 80 when headless (tests).
fn (app &App) term_w() int {
	if voidptr(app.ctx) == unsafe { nil } {
		return 80
	}
	w := app.ctx.window_width
	if w <= 0 {
		return 80
	}
	return w
}

// input_rune_at_xy maps 0-based box coords to a whole-input rune idx.
fn (app &App) input_rune_at_xy(x int, y int) (int, bool) {
	if app.input_rows > 0 {
		mut base := 3
		mut off := 3 + 2
		mut vw := input_wrap_w(app.term_w())
		if app.input_bw > 0 {
			base = app.input_bx + 2
			off = app.input_bx + 4
			vw = app.input_vw()
		}
		if y < app.input_y0 || y >= app.input_y0 + app.input_rows || x < base {
			return 0, false
		}
		vis := input_visuals(app.input, vw)
		mut vr := app.input_scroll + (y - app.input_y0)
		if vr < 0 {
			vr = 0
		}
		if vr >= vis.len {
			vr = vis.len - 1
		}
		if vr < 0 {
			return 0, false
		}
		v := vis[vr]
		maxc := v.end - v.start
		mut col := x - off
		if col < 0 {
			col = 0
		}
		if col > maxc {
			col = maxc
		}
		return v.start + col, true
	}
	// fallback for tests without a drawn box (single row)
	if y == app.input_y && y > 0 && x >= app.input_x0 {
		n := app.input.runes().len
		mut col := x - app.input_x0
		if col < 0 {
			col = 0
		}
		if col > n {
			col = n
		}
		return col, true
	}
	return 0, false
}

// handle_click processes a left-click in 0-based coords.
fn (mut app App) handle_click(x int, y int) {
	if y == 0 {
		pos := find_hit(x, app.tab_hits)
		if pos < 0 {
			return
		}
		h := app.tab_hits[pos]
		if h.idx == -1 {
			// '+' new-session button (same guards as /new)
			if app.has_pending {
				app.status = 'answer the pending approval first (y/a/n, arrows+enter)'
			} else if !app.has_modal {
				app.save_current()
				app.active = app.new_session()
				app.load_active()
			}
		} else if h.close {
			app.close_tab_at(h.idx)
		} else {
			app.switch_tab(h.idx)
		}
		return
	}
	app.clear_selection()
	// click on the toast dismisses it (selection already cleared above)
	if app.has_toast() && x >= app.toast_x0 && x < app.toast_x1 && y >= app.toast_y0
		&& y < app.toast_y1 {
		app.dismiss_toast()
		return
	}
	r, ok := app.input_rune_at_xy(x, y)
	if ok {
		app.isel_active = true
		app.isel_a = r
		app.isel_b = r
		return
	}
	if y >= 1 && y < 1 + app.tview_h {
		idx := app.tview_top + (y - 1)
		// tool head click toggles expanded/collapsed (wins over selection)
		if app.toggle_tool_at(idx) {
			return
		}
		if idx >= 0 && idx < app.drawn.len {
			n := app.drawn[idx].runes().len
			base := if idx < app.drawn_x.len { app.drawn_x[idx] } else { 2 }
			mut col := x - base
			if col < 0 {
				col = 0
			}
			if col > n {
				col = n
			}
			app.sel_active = true
			app.sel_arow = idx
			app.sel_acol = col
			app.sel_brow = idx
			app.sel_bcol = col
		}
	}
}

// toggle_tool_at flips the expanded state of the tool head covering drawn
// line idx. Group headers (ToolHead.group) toggle the whole run via
// App.group_open; member rows toggle their own output body. Returns false
// when idx hits no tool head.
// Anchors the viewport (follow=false) so the head stays on its screen row
// and the body pushes content downward; without this, draw() re-pins to
// the bottom and the clicked head jumps upward.
fn (mut app App) toggle_tool_at(idx int) bool {
	sid := if app.active >= 0 && app.active < app.sessions.len {
		app.sessions[app.active].id
	} else {
		''
	}
	for h in app.tool_heads {
		if idx >= h.first && idx < h.last && h.blk >= 0 && h.blk < app.transcript.len {
			if h.group {
				key := '${sid}:${h.blk}'
				app.group_open[key] = !(app.group_open[key] or { false })
			} else {
				app.transcript[h.blk].open = !app.transcript[h.blk].open
			}
			app.follow = false
			app.sync_live_to_active()
			return true
		}
	}
	return false
}

// drag_select extends the selection to 0-based coords (mouse drag).
fn (mut app App) drag_select(x int, y int) {
	if app.isel_active {
		if app.input_rows > 0 {
			mut yy := y
			if yy < app.input_y0 {
				yy = app.input_y0
			}
			if yy > app.input_y0 + app.input_rows - 1 {
				yy = app.input_y0 + app.input_rows - 1
			}
			ir, iok := app.input_rune_at_xy(x, yy)
			if iok {
				app.isel_b = ir
				return
			}
			// x left of the box: snap to row start/end
			vw := app.input_vw()
			vis := input_visuals(app.input, vw)
			mut vr := app.input_scroll + (yy - app.input_y0)
			if vr < 0 {
				vr = 0
			}
			if vr >= vis.len {
				vr = vis.len - 1
			}
			base := if app.input_bw > 0 { app.input_bx + 2 } else { 3 }
			if vr >= 0 && vr < vis.len {
				if x < base {
					app.isel_b = vis[vr].start
				} else {
					app.isel_b = vis[vr].end
				}
				return
			}
		}
		// fallback single row
		n := app.input.runes().len
		mut col := x - app.input_x0
		if col < 0 {
			col = 0
		}
		if col > n {
			col = n
		}
		app.isel_b = col
		return
	}
	if !app.sel_active {
		return
	}
	mut yy := y
	if yy < 1 {
		yy = 1
	}
	if yy > 1 + app.tview_h - 1 {
		yy = 1 + app.tview_h - 1
	}
	idx := app.tview_top + (yy - 1)
	if idx < 0 || idx >= app.drawn.len {
		return
	}
	n := app.drawn[idx].runes().len
	base := if idx < app.drawn_x.len { app.drawn_x[idx] } else { 2 }
	mut col := x - base
	if col < 0 {
		col = 0
	}
	if col > n {
		col = n
	}
	app.sel_brow = idx
	app.sel_bcol = col
}
