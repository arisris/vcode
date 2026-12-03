module tui

import agent
import term.ui

fn frame(x voidptr) {
	mut app := unsafe { &App(x) }
	for _ in 0 .. 256 {
		mut ev := agent.UiEvent{}
		if app.evch.try_pop(mut ev) != .success {
			break
		}
		app.apply(ev)
	}
	app.spin++
	if app.spin % 60 == 0 {
		app.git_branch = git_branch()
	}
	app.draw()
}

// empty_center_y returns the top-border row for the input box when the
// session is still empty: vertically centered between the header (row 0)
// and the footer (row h-1). Falls back to the bottom layout when the
// terminal is too short to center.
fn empty_center_y(h int, input_h int) int {
	avail_top := 1
	avail_bottom := h - 2 // footer lives at h-1
	avail_h := avail_bottom - avail_top + 1
	if avail_h <= 0 || avail_h < input_h {
		return h - 1 - input_h
	}
	return avail_top + (avail_h - input_h) / 2
}

fn (mut app App) draw() {
	mut ctx := app.ctx
	w := ctx.window_width
	h := ctx.window_height
	if w < 20 || h < 10 {
		return
	}
	ctx.clear()
	app.tab_hits = []TabHit{}
	app.perm_hits = []PermHit{}
	// header: session tabs only (no right-side text, no bottom border).
	// Inactive tabs are plain titles; the active tab is a tight pill
	// (state mark + title + cross) on a background block. No separators.
	// The mark is a bullet only while the session is still empty; while
	// streaming/loading a spinner runs in that same position.
	// The cross is always visible on the active pill; on other tabs it
	// appears while hovering anywhere over that tab. Hits stay active
	// regardless so clicks land even without a prior motion event.
	// A '+' button after the last tab opens a new session.
	mut rx := w - 1
	if rx < 4 {
		rx = 4
	}
	mut x := 1
	for i, s in app.sessions {
		// pending approval shows '?'; busy is shown by the spinner mark
		flag := if s.has_pending { '?' } else { '' }
		loading := s.busy || s.streaming != ''
		mark := tab_mark(loading, done_visible(i, app.active, s.just_done),
			i == app.active && session_empty(s), spin_frames[app.spin % spin_frames.len])
		if i == app.active {
			pill := active_pill(mark, s.title, flag)
			plen := pill.runes().len
			if x + plen > rx - 2 {
				ctx.set_color(c_dim)
				app.text(x, 0, '+${app.sessions.len - i}')
				break
			}
			ctx.reset()
			ctx.bold()
			ctx.set_color(c_bright)
			ctx.set_bg_color(c_tab_bg)
			app.text(x, 0, pill)
			// last two cells ('× ') close the tab
			app.tab_hits << TabHit{ x0: x, x1: x + plen - 2, idx: i }
			app.tab_hits << TabHit{ x0: x + plen - 2, x1: x + plen, idx: i, close: true }
			ctx.reset()
			x += plen + 2
			continue
		}
		body := inactive_tab_text(mark, s.title, flag)
		blen := body.runes().len
		if x + blen + 1 > rx - 2 {
			ctx.set_color(c_dim)
			app.text(x, 0, '+${app.sessions.len - i}')
			break
		}
		ctx.reset()
		ctx.set_color(c_dim)
		app.text(x, 0, body)
		app.tab_hits << TabHit{ x0: x, x1: x + blen, idx: i }
		cx := x + blen
		if show_close(app.hover_x, app.hover_y, x, cx + 1) {
			app.text(cx, 0, '×')
		}
		app.tab_hits << TabHit{ x0: cx, x1: cx + 1, idx: i, close: true }
		ctx.reset()
		x += blen + 1 + 2
	}
	// '+' new-session button snug after the last tab (generous 3-wide hit)
	if x + 1 <= rx {
		px := x - 1
		hovered := app.hover_y == 0 && app.hover_x >= px - 1 && app.hover_x < px + 2
		ctx.reset()
		if hovered {
			ctx.bold()
			ctx.set_color(c_bright)
		} else {
			ctx.set_color(c_dim)
		}
		app.text(px, 0, '+')
		app.tab_hits << TabHit{ x0: px - 1, x1: px + 2, idx: -1 }
	}
	ctx.reset()
	// build visible lines
	cands := app.completion_list()
	ms := filter_completions(cands, app.input)
	// @mention popup shares the same floating box; slash wins when active
	mm, _, _ := app.mention_matches()
	mut pop_ids := ms.clone()
	mut pop_is_mention := false
	if ms.len == 0 && mm.len > 0 {
		pop_ids = mm.clone()
		pop_is_mention = true
	}
	if app.comp_sel >= pop_ids.len {
		app.comp_sel = 0
	}
	// completion popup window: at most pop_n rows, scrolled to selection
	// NOTE: popup is a true floating overlay — input stays fixed at the
	// bottom once the session has content; on a fresh/empty session the
	// input itself is vertically centered.
	// approval card: dynamic height (top + tool + detail rows + buttons
	// + bottom). pending_h reserves exactly that so the input box below
	// never shifts while the card is open.
	mut perm_drows := []string{}
	mut pending_h := 0
	if app.has_pending {
		mut inner := w - 6
		if inner < 8 {
			inner = 8
		}
		perm_drows = perm_detail_rows(app.pending.detail, inner)
		pending_h = perm_card_h(perm_drows.len)
	}
	// empty session (no transcript yet): narrow centered box; otherwise full width.
	empty_now := app.transcript.len == 0 && app.streaming == '' && !app.busy
		&& !app.has_pending && app.open_tool < 0
	mut bx := 1
	mut bw := w - 2
	if empty_now {
		bw = empty_box_w(w)
		bx = empty_box_x(w, bw)
	}
	app.input_bx = bx
	app.input_bw = bw
	// multiline input: wrap, grow upward (max_input_vis), scroll the rest.
	mut vis_w := if empty_now { bw - 5 } else { input_wrap_w(w) }
	if vis_w < 8 {
		vis_w = 8
	}
	vis_all := input_visuals(app.input, vis_w)
	total_vis := vis_all.len
	cur_vis, cur_col := cursor_to_visual(app.input, app.cursor, vis_w)
	app.input_scroll = ensure_input_scroll(app.input_scroll, cur_vis, total_vis)
	mut vis_count := total_vis - app.input_scroll
	if vis_count > max_input_vis {
		vis_count = max_input_vis
	}
	if vis_count < 1 {
		vis_count = 1
	}
	mut input_h := vis_count + 3
	mut view_h := h - 1 - input_h - pending_h - 1
	for view_h < 1 && vis_count > 1 {
		vis_count--
		input_h = vis_count + 3
		view_h = h - 1 - input_h - pending_h - 1
	}
	if view_h < 1 {
		view_h = 1
	}
	mut pop_n := pop_ids.len
	mut pop_off := 0
	// y_div is the input border row (stable, no popup offset).
	// The input border is always drawn identically. The popup is an
	// open-bottom box: top + sides only, its content sits directly on
	// the input border — one shared line, no double line, no padding.
	mut y_div := 1 + view_h + if app.has_pending { pending_h } else { 0 }
	if pop_ids.len > 0 {
		mut max_n := y_div - 1 - 1
		if max_n < 1 {
			max_n = 1
		}
		if max_n > pop_ids.len {
			max_n = pop_ids.len
		}
		pop_n = max_n
		if app.comp_sel >= pop_off + pop_n {
			pop_off = app.comp_sel - pop_n + 1
		}
		if app.comp_sel < pop_off {
			pop_off = app.comp_sel
		}
	}
	mut comp_h := if pop_ids.len > 0 { pop_n + 1 } else { 0 }
	mut lines := []string{}
	mut colors := []ui.Color{}
	app.tool_heads = []ToolHead{}
	for bi, b in app.transcript {
		match b.kind {
			'user' {
				for wl in wrap(b.body, w - 4) {
					lines << wl
					colors << c_user
				}
			}
			'assistant' {
				for wl in wrap(b.body, w - 4) {
					lines << wl
					colors << ui.Color{ r: 230, g: 230, b: 230 }
				}
				lines << ''
				colors << c_dim
			}
			'tool' {
				sym := if b.open { '▾' } else { '▸' }
				hfirst := lines.len
				for wl in wrap('${sym} ' + b.head, w - 4) {
					lines << wl
					colors << c_tool
				}
				app.tool_heads << ToolHead{ blk: bi, first: hfirst, last: lines.len }
				// diff tools (edit/write) render a capped inline diff even
				// while collapsed; the head click (toggle_tool_at) expands
				// to the full capped body. Other tools keep the old
				// behavior: body only when expanded, never capped.
				if is_diff_tool(b.head) {
					for dl in render_tool_body(b.head, b.body, b.open) {
						for wl in wrap('  └ ' + dl.text, w - 4) {
							lines << wl
							colors << diff_color(dl.kind)
						}
					}
				} else if b.open {
					for wl in wrap('  └ ' + b.body, w - 4) {
						lines << wl
						colors << c_dim
					}
				}
			}
			'error' {
				for wl in wrap('✖ ' + b.body, w - 4) {
					lines << wl
					colors << c_err
				}
			}
			else {
				for wl in wrap('· ' + b.body, w - 4) {
					lines << wl
					colors << c_dim
				}
			}
		}
	}
	if app.streaming != '' {
		for wl in wrap(app.streaming, w - 4) {
			lines << wl
			colors << ui.Color{ r: 230, g: 230, b: 230 }
		}
	}
	if app.busy && app.streaming == '' && app.open_tool < 0 {
		lines << spin_frames[app.spin % spin_frames.len] + ' ' + app.status
		colors << c_dim
	}
	// empty session: center the input vertically instead of pinning it
	// to the bottom. The transcript is empty so there is nothing to scroll;
	// the welcome brand + input float in the middle of the screen.
	mut is_empty := lines.len == 0 && !app.has_pending
	if is_empty {
		y_div = empty_center_y(h, input_h)
		if y_div < 1 {
			y_div = 1
		}
		if y_div + input_h > h - 1 {
			y_div = h - 1 - input_h
		}
		if y_div < 1 {
			y_div = 1
		}
		if pop_ids.len > 0 {
			mut max_n := y_div - 2
			if max_n < 1 {
				max_n = 1
			}
			if max_n > pop_ids.len {
				max_n = pop_ids.len
			}
			pop_n = max_n
			if app.comp_sel >= pop_off + pop_n {
				pop_off = app.comp_sel - pop_n + 1
			}
			if app.comp_sel < pop_off {
				pop_off = app.comp_sel
			}
			comp_h = pop_n + 1
		}
		view_h = 0
		app.view_top = 0
		app.follow = true
	}
	if app.follow {
		app.view_top = lines.len - view_h
	}
	if app.view_top < 0 {
		app.view_top = 0
	}
	mut max_top := lines.len - view_h
	if max_top < 0 {
		max_top = 0
	}
	if app.view_top > max_top {
		app.view_top = max_top
		app.follow = true
	}
	if app.view_top == max_top {
		app.follow = true
	}
	for i in 0 .. view_h {
		idx := app.view_top + i
		if idx < 0 || idx >= lines.len {
			break
		}
		if app.row_selected(idx) {
			app.draw_selected_row(1, 1 + i, lines[idx], colors[idx], idx)
		} else {
			ctx.set_color(colors[idx])
			app.text(2, 1 + i, lines[idx])
		}
	}
	ctx.reset()
	// snapshot for mouse selection mapping
	app.drawn = lines
	app.tview_h = view_h
	app.tview_top = app.view_top
	mut y := if is_empty { y_div } else { 1 + view_h }
	// empty-state brand: ASCII logo + subtitle, centered above the input
	// (hidden while the completion popup floats there so they never overlap).
	// The logo is centered as one left-aligned block: every line is padded
	// to the widest line first, so per-line centering can never shear it.
	if is_empty && pop_ids.len == 0 {
		srs := empty_sub.runes()
		mut sx := (w - srs.len) / 2
		if sx < 1 {
			sx = 1
		}
		mut logo_w := 0
		for lline in logo_lines {
			lr := lline.runes().len
			if lr > logo_w {
				logo_w = lr
			}
		}
		logo_top := y - 2 - logo_lines.len
		if logo_top >= 1 && logo_w > 0 && logo_w <= w - 2 {
			mut lx := (w - logo_w) / 2
			if lx < 1 {
				lx = 1
			}
			for li, lline in logo_lines {
				lrs := lline.runes()
				padded := if lrs.len < logo_w {
					lline + ' '.repeat(logo_w - lrs.len)
				} else {
					lline
				}
				ctx.reset()
				ctx.bold()
				ctx.set_color(c_bright)
				app.text(lx, logo_top + li, padded)
				ctx.reset()
			}
		}
		if y - 2 >= 1 && sx + srs.len <= w - 1 {
			ctx.set_color(c_dim)
			app.text(sx, y - 2, empty_sub)
			ctx.reset()
		}
	}
	// approval card: warning frame, tool name, wrapped detail, and three
	// selectable buttons (arrows/tab + enter, y/a/n shortcuts, or click).
	// ASCII-only labels so rune count always equals hitbox width.
	if app.has_pending {
		x0 := 1
		cw := w - 2
		iw := cw - 4
		title := '? Approval'
		mut dash_n := cw - 5 - title.runes().len
		if dash_n < 1 {
			dash_n = 1
		}
		ctx.set_color(c_tool)
		ctx.bold()
		app.text(x0, y, '╭─ ${title} ' + '─'.repeat(dash_n) + '╮')
		ctx.reset()
		// tool row: Allow <tool> ?
		pre := 'Allow '
		post := ' ?'
		mut max_tl := iw - pre.runes().len - post.runes().len
		if max_tl < 2 {
			max_tl = 2
		}
		mut tname := app.pending.tool
		trs := tname.runes()
		if trs.len > max_tl {
			tname = trs[..max_tl - 1].string() + '…'
		}
		mut tfill := iw - pre.runes().len - tname.runes().len - post.runes().len
		if tfill < 0 {
			tfill = 0
		}
		ctx.set_color(c_tool)
		app.text(x0, y + 1, '│')
		app.text(x0 + cw - 1, y + 1, '│')
		ctx.set_color(c_dim)
		app.text(x0 + 2, y + 1, pre)
		ctx.reset()
		ctx.bold()
		ctx.set_color(c_bright)
		app.text(x0 + 2 + pre.runes().len, y + 1, tname)
		ctx.reset()
		ctx.set_color(c_dim)
		app.text(x0 + 2 + pre.runes().len + tname.runes().len, y + 1, post + ' '.repeat(tfill) + ' │')
		ctx.reset()
		// detail rows (wrapped, capped by perm_detail_rows)
		for i, ln in perm_drows {
			lrs := ln.runes()
			cell := if lrs.len < iw {
				ln + ' '.repeat(iw - lrs.len)
			} else if lrs.len > iw {
				lrs[..iw].string()
			} else {
				ln
			}
			ctx.set_color(c_tool)
			app.text(x0, y + 2 + i, '│')
			app.text(x0 + cw - 1, y + 2 + i, '│')
			ctx.set_color(c_dim)
			app.text(x0 + 2, y + 2 + i, cell)
			ctx.reset()
		}
		// button row: full labels when they fit, compact [y]/[a]/[n] else
		by := y + 2 + perm_drows.len
		ctx.set_color(c_tool)
		app.text(x0, by, '│')
		app.text(x0 + cw - 1, by, '│')
		mut labels := perm_labels.clone()
		if iw < 32 {
			labels = ['y', 'a', 'n']
		}
		mut bxx := x0 + 2
		for i, lb in labels {
			cell := '[${lb}]'
			clen := cell.runes().len
			if bxx + clen > x0 + cw - 1 {
				break
			}
			if app.perm_sel == i {
				ctx.bold()
				if perm_actions[i] == 'deny' {
					ctx.set_color(c_err)
				} else {
					ctx.set_color(c_user)
				}
				ctx.set_bg_color(c_tab_bg)
			} else {
				ctx.reset()
				ctx.set_color(c_dim)
			}
			app.text(bxx, by, cell)
			app.perm_hits << PermHit{ x0: bxx, x1: bxx + clen, y: by, action: perm_actions[i] }
			ctx.reset()
			bxx += clen + 2
		}
		hint := 'arrows select, enter ok'
		hrs := hint.runes()
		if bxx + hrs.len <= x0 + cw - 1 {
			ctx.set_color(c_dim)
			app.text(x0 + cw - 1 - hrs.len, by, hint)
			ctx.reset()
		}
		ctx.set_color(c_tool)
		app.text(x0, by + 1, '╰' + '─'.repeat(cw - 2) + '╯')
		ctx.reset()
		y += pending_h
	}
	// completion popup (slash commands or @mention files; same width as
	// the input box, open bottom: the static input border closes it —
	// single line, no gap, no padding)
	if pop_ids.len > 0 {
		px := if is_empty { bx } else { 1 }
		pw := if is_empty { bw } else { w - 2 }
		mut iw := pw - 4
		if iw < 10 {
			iw = 10
		}
		top := y - comp_h
		ctx.set_color(c_dim)
		app.text(px, top, '┌' + '─'.repeat(pw - 2) + '┐')
		for i in 0 .. pop_n {
			mi := pop_ids[pop_off + i]
			row := if pop_is_mention {
				'@' + app.mention_files[mi].path + if app.mention_files[mi].is_dir {
					'/'
				} else {
					''
				}
			} else if mi >= 0 && mi < cands.len {
				cands[mi].name + '  ' + cands[mi].desc
			} else {
				''
			}
			rs := row.runes()
			cell := if rs.len > iw { rs[..iw].string() } else { row + ' '.repeat(iw - rs.len) }
			ctx.reset()
			if pop_off + i == app.comp_sel {
				ctx.bold()
				ctx.set_color(c_user)
			} else {
				ctx.set_color(c_dim)
			}
			app.text(px, top + 1 + i, '│ ${cell} │')
		}
		ctx.reset()
	}
	// input box (rounded, opencode-style; grows upward, max max_input_vis rows;
	// narrow + centered on empty sessions, full-width once there is content)
	prompt := if app.busy { '· ' } else { '' }
	br := bx + bw - 1
	itx := bx + 2
	app.input_y0 = y + 1
	app.input_rows = vis_count
	app.input_y = app.input_y0 + (cur_vis - app.input_scroll)
	app.input_x0 = itx + prompt.runes().len
	ctx.set_color(c_dim)
	app.text(bx, y, '╭' + '─'.repeat(bw - 2) + '╮')
	for i in 0 .. vis_count {
		app.text(bx, y + 1 + i, '│')
		app.text(br, y + 1 + i, '│')
	}
	arow := y + 1 + vis_count
	app.text(bx, arow, '│')
	app.text(br, arow, '│')
	app.text(bx, arow + 1, '╰' + '─'.repeat(bw - 2) + '╯')
	ctx.reset()
	// input rows (prompt on first visual row, indent on continuations)
	mut sa := -1
	mut sb := -1
	if app.isel_active {
		sa = app.isel_a
		sb = app.isel_b
		if sb < sa {
			sa, sb = sb, sa
		}
		if sa < 0 {
			sa = 0
		}
	}
	ctx.bold()
	mspans := mention_spans_all(app.input)
	for i in 0 .. vis_count {
		g := app.input_scroll + i
		if g < 0 || g >= vis_all.len {
			continue
		}
		v := vis_all[g]
		row_y := y + 1 + i
		prefix := if g == 0 { prompt } else { '' }
		vrs := v.text.runes()
		if sa >= 0 && sb > sa && sb > v.start && sa < v.end {
			mut ovs := sa
			if ovs < v.start {
				ovs = v.start
			}
			mut ove := sb
			if ove > v.end {
				ove = v.end
			}
			if ove > ovs {
				lo := ovs - v.start
				hi := ove - v.start
				pre := prefix + vrs[..lo].string()
				mid := vrs[lo..hi].string()
				post := if hi < vrs.len { vrs[hi..].string() } else { '' }
				app.text(itx, row_y, pre)
				ctx.reset()
				ctx.set_color(c_sel_fg)
				ctx.set_bg_color(c_sel_bg)
				app.text(itx + pre.runes().len, row_y, mid)
				ctx.reset()
				ctx.bold()
				if post != '' {
					app.text(itx + pre.runes().len + mid.runes().len, row_y, post)
				}
				continue
			}
		}
		// @mentions draw in c_mention; the rest in the default input color.
		// (mouse selection above takes precedence while it overlaps a row)
		app.text(itx, row_y, prefix)
		mut mx := itx + prefix.runes().len
		mut ri := 0
		for sp in mspans {
			if sp.end <= v.start || sp.start >= v.end {
				continue
			}
			mut lo := sp.start - v.start
			if lo < 0 {
				lo = 0
			}
			mut hi := sp.end - v.start
			if hi > vrs.len {
				hi = vrs.len
			}
			if lo > ri {
				app.text(mx, row_y, vrs[ri..lo].string())
				mx += lo - ri
			}
			if hi > lo {
				ctx.reset()
				ctx.bold()
				ctx.set_color(c_mention)
				app.text(mx, row_y, vrs[lo..hi].string())
				mx += hi - lo
				ctx.reset()
				ctx.bold()
			}
			ri = hi
		}
		if ri < vrs.len {
			app.text(mx, row_y, vrs[ri..].string())
		}
	}
	ctx.reset()
	// agent row: active agent name + model
	ctx.bold()
	ctx.set_color(c_head)
	app.text(itx, arow, app.ag.agent_id)
	ctx.reset()
	ctx.set_color(c_dim)
	arow_info := '  ${app.cfg.model} · ${app.cfg.api}'
	app.text(itx + app.ag.agent_id.runes().len, arow, arow_info)
	ctx.reset()
	ctx.set_color(c_dim)
	app.text(bx, arow + 1, '╰' + '─'.repeat(bw - 2) + '╯')
	ctx.reset()
	// footer (replaces the old status bar): cwd:branch left, usage right.
	// transient status takes the left slot while it is not 'ready'.
	mut fleft := short_cwd()
	if app.git_branch != '' {
		fleft += ':' + app.git_branch
	}
	if app.status != 'ready' {
		fleft = app.status
	}
	hints := '/help'
	mut fright := usage_ph
	if fleft.runes().len + 1 + usage_ph.runes().len + 2 + hints.runes().len <= w - 2 {
		fright = usage_ph + '  ' + hints
	}
	fr := fright.runes()
	mut frx := w - 1 - fr.len
	if frx < 1 {
		frx = 1
	}
	max_fl := frx - 1 - 1
	flrs := fleft.runes()
	mut fcell := fleft
	if max_fl <= 0 {
		fcell = ''
	} else if flrs.len > max_fl {
		if max_fl > 8 {
			fcell = '…' + flrs[flrs.len - max_fl + 1..].string()
		} else {
			fcell = flrs[..max_fl].string()
		}
	}
	ctx.set_color(c_dim)
	if fcell != '' {
		app.text(1, h - 1, fcell)
	}
	app.text(frx, h - 1, fright)
	ctx.reset()
	// toast (top-right overlay, above transcript, below modal)
	if app.has_toast() {
		mrs := app.toast_msg.runes()
		tx0, tmw, tlen := toast_layout(w, mrs.len)
		tcell := if mrs.len > tlen { mrs[..tlen - 1].string() + '…' } else { app.toast_msg }
		ty0 := 1
		app.toast_x0 = tx0
		app.toast_x1 = tx0 + tmw
		app.toast_y0 = ty0
		app.toast_y1 = ty0 + 3
		ctx.set_color(c_dim)
		app.text(tx0, ty0, '╭' + '─'.repeat(tmw - 2) + '╮')
		app.text(tx0, ty0 + 2, '╰' + '─'.repeat(tmw - 2) + '╯')
		ctx.reset()
		ctx.bold()
		ctx.set_color(c_head)
		app.text(tx0, ty0 + 1, '│')
		ctx.reset()
		ctx.set_color(c_bright)
		app.text(tx0 + 1, ty0 + 1, ' ${tcell} ')
		ctx.set_color(c_dim)
		app.text(tx0 + 1 + 1 + tlen + 1, ty0 + 1, '×│')
		ctx.reset()
	}
	// modal dialog (centered overlay, drawn last so it floats on top)
	if app.has_modal {
		hint := if app.modal.selectable && app.modal.tag == 'sessions' {
			'up/down select · enter switch · ctrl+d delete · esc close'
		} else if app.modal.selectable {
			'up/down select · enter use · esc close'
		} else {
			'esc close'
		}
		mut mw := app.modal.title.runes().len + 4
		for ln in app.modal.lines {
			l := ln.runes().len + 4
			if l > mw {
				mw = l
			}
		}
		if mw < hint.runes().len + 6 {
			mw = hint.runes().len + 6
		}
		if mw > modal_max_w {
			mw = modal_max_w
		}
		if mw > w - 2 {
			mw = w - 2
		}
		if mw < 10 {
			mw = 10
		}
		iw := mw - 4
		mut vis := app.modal.lines.clone()
		mut max_vis := h - 9
		if max_vis < 1 {
			max_vis = 1
		}
		mut vis_off := 0
		if app.modal.selectable && app.modal.sel >= max_vis {
			vis_off = app.modal.sel - max_vis + 1
		}
		if vis.len > vis_off + max_vis {
			vis = vis[vis_off..vis_off + max_vis]
			vis << '…'
		} else if vis_off > 0 {
			vis = vis[vis_off..]
		}
		mh := vis.len + 4
		x0 := (w - mw) / 2
		y0 := (h - mh) / 2
		// opaque panel: every row carries c_modal_bg so whatever is behind
		// (centered input box, transcript) is fully covered. ctx.reset()
		// clears the bg, so it is re-set after every reset in this block.
		ctx.set_color(c_dim)
		ctx.set_bg_color(c_modal_bg)
		app.text(x0, y0, '┌' + '─'.repeat(mw - 2) + '┐')
		ctx.reset()
		ctx.bold()
		ctx.set_color(c_head)
		ctx.set_bg_color(c_modal_bg)
		trs := app.modal.title.runes()
		tcell := if trs.len > iw {
			trs[..iw].string()
		} else {
			app.modal.title + ' '.repeat(iw - trs.len)
		}
		app.text(x0, y0 + 1, '│ ${tcell} │')
		for i, ln in vis {
			ctx.reset()
			if app.modal.selectable && vis_off + i == app.modal.sel {
				ctx.bold()
				ctx.set_color(c_user)
			} else {
				ctx.set_color(c_dim)
			}
			ctx.set_bg_color(c_modal_bg)
			rs := ln.runes()
			cell := if rs.len > iw { rs[..iw].string() } else { ln + ' '.repeat(iw - rs.len) }
			app.text(x0, y0 + 2 + i, '│ ${cell} │')
		}
		ctx.reset()
		ctx.set_color(c_dim)
		ctx.set_bg_color(c_modal_bg)
		hrs := hint.runes()
		hcell := if hrs.len > iw { hrs[..iw].string() } else { hint + ' '.repeat(iw - hrs.len) }
		app.text(x0, y0 + 2 + vis.len, '│ ${hcell} │')
		app.text(x0, y0 + 3 + vis.len, '└' + '─'.repeat(mw - 2) + '┘')
		ctx.reset()
	}
	// cursor (multiline: col within its visual row)
	ccx := itx + prompt.runes().len + cur_col
	ccy := app.input_y0 + (cur_vis - app.input_scroll)
	ctx.set_cursor_position(ccx + 1, ccy + 1)
	ctx.flush()
}

// draw_selected_row draws one transcript row with the selected span highlighted.
fn (mut app App) draw_selected_row(x int, y int, line string, fg ui.Color, idx int) {
	mut ctx := app.ctx
	s0, s1 := app.sel_range(idx)
	if s0 < 0 {
		ctx.set_color(fg)
		app.text(x, y, line)
		return
	}
	rs := line.runes()
	before := rs[..s0].string()
	mid := rs[s0..s1].string()
	after := if s1 < rs.len { rs[s1..].string() } else { '' }
	ctx.reset()
	if before != '' {
		ctx.set_color(fg)
		app.text(x, y, before)
	}
	ctx.reset()
	ctx.set_color(c_sel_fg)
	ctx.set_bg_color(c_sel_bg)
	app.text(x + s0, y, mid)
	ctx.reset()
	if after != '' {
		ctx.set_color(fg)
		app.text(x + s1, y, after)
	}
}

// text draws at 0-based coords (term.ui passes them raw to 1-based ANSI CSI).
fn (mut app App) text(x int, y int, s string) {
	app.ctx.draw_text(x + 1, y + 1, s)
}
