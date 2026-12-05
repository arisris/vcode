module tui

import term.ui

fn on_event(e &ui.Event, x voidptr) {
	mut app := unsafe { &App(x) }
	// mouse: left = tabs/select, right = copy selection, drag = extend,
	// move = hover only (drives hover-only UI like the tab close cross)
	if e.typ == .mouse_move {
		app.hover_x = e.x - 1
		app.hover_y = e.y - 1
		return
	}
	if e.typ == .mouse_down {
		app.hover_x = e.x - 1
		app.hover_y = e.y - 1
		if e.button == .left && !app.has_modal && !app.has_pending && !app.has_question {
			app.handle_click(e.x - 1, e.y - 1)
		} else if e.button == .left && !app.has_modal && app.has_pending {
			app.click_perm(e.x - 1, e.y - 1)
		} else if e.button == .right && !app.has_modal && !app.has_pending && !app.has_question {
			app.copy_selection()
		}
		return
	}
	if e.typ == .mouse_drag {
		app.hover_x = e.x - 1
		app.hover_y = e.y - 1
		if !app.has_modal && !app.has_pending && !app.has_question {
			app.drag_select(e.x - 1, e.y - 1)
		}
		return
	}
	if e.typ == .mouse_scroll {
		if !app.has_modal && !app.has_pending && !app.has_question {
			// NOTE: V term.ui inverts the wheel: SGR Cb=64 (physical
			// wheel-up) arrives as .down and Cb=65 (wheel-down) as .up
			// (termios_nix.c.v: `if typ & 1 == 0 { down } else { up }`).
			// Swap here so wheel-up shows older content. If V ever fixes
			// the mapping, this swap must be reverted.
			if e.direction == .down {
				app.follow = false
				app.view_top -= 3
				if app.view_top < 0 {
					app.view_top = 0
				}
			} else if e.direction == .up {
				app.view_top += 3
			}
		}
		return
	}
	if e.typ != .key_down {
		return
	}
	if app.has_question {
		mut st := &app.question
		match e.code {
			.up {
				n := st.rows()
				if n > 0 {
					st.opt_sel = (st.opt_sel - 1 + n) % n
					app.sync_live_to_active()
				}
				return
			}
			.down {
				n := st.rows()
				if n > 0 {
					st.opt_sel = (st.opt_sel + 1) % n
					app.sync_live_to_active()
				}
				return
			}
			.space {
				// on the custom row space is text, not confirm: otherwise a
				// multi-word answer submits truncated at the first space.
				if st.is_custom() {
					st.custom += ' '
					app.sync_live_to_active()
					return
				}
				if st.q_idx >= 0 && st.q_idx < st.multi.len && st.multi[st.q_idx] {
					if st.opt_sel >= 0 && st.opt_sel < st.picked.len {
						st.picked[st.opt_sel] = !st.picked[st.opt_sel]
						app.sync_live_to_active()
					}
					return
				}
				app.question_confirm()
				return
			}
			.enter {
				app.question_confirm()
				return
			}
			.escape {
				app.question_cancel()
				return
			}
			.backspace {
				if st.custom.len > 0 {
					prev := prev_rune_start(st.custom, st.custom.len)
					st.custom = st.custom[..prev]
					app.sync_live_to_active()
				}
				return
			}
			else {}
		}
		mut s := ''
		if e.utf8 != '' {
			s = e.utf8
		} else if e.ascii >= 32 && e.ascii < 127 {
			s = e.ascii.ascii_str()
		}
		if s != '' {
			// typing jumps to the custom row and edits it
			if !st.is_custom() {
				st.opt_sel = st.rows() - 1
			}
			// same batch artifact as the input box: a single trailing
			// newline is an Enter (confirm); interior newlines mean a paste
			// (keep as draft).
			mut t := s.replace('\r\n', '\n').replace('\r', '\n')
			if t.count('\n') == 1 && t.ends_with('\n') {
				t = t[..t.len - 1]
				if t != '' {
					st.custom += t
				}
				app.sync_live_to_active()
				app.question_confirm()
				return
			}
			st.custom += t
			app.sync_live_to_active()
		}
		return
	}
	if app.has_pending {
		// arrows/tab move between Yes/Always/No, enter confirms, and the
		// classic y/a/n shortcuts + esc (deny) keep working.
		match e.code {
			.left {
				app.perm_sel = (app.perm_sel + 2) % 3
				app.sessions[app.active].perm_sel = app.perm_sel
				return
			}
			.right, .tab {
				app.perm_sel = (app.perm_sel + 1) % 3
				app.sessions[app.active].perm_sel = app.perm_sel
				return
			}
			.enter, .space {
				app.reply(perm_reply(app.perm_sel))
				return
			}
			.escape {
				app.reply('deny')
				return
			}
			else {}
		}
		ch := if e.utf8 != '' { e.utf8 } else { e.ascii.ascii_str() }
		match ch.to_lower() {
			'y' {
				app.reply('allow')
			}
			'a' {
				app.reply('allow-always')
			}
			'n' {
				app.reply('deny')
			}
			else {}
		}
		return
	}
	is_ctrl := (int(e.modifiers) & int(ui.Modifiers.ctrl)) != 0
	is_shift := (int(e.modifiers) & int(ui.Modifiers.shift)) != 0
	is_alt := (int(e.modifiers) & int(ui.Modifiers.alt)) != 0
	// newline fallbacks that carry modifiers (terminals vary; shift may not arrive)
	if e.code == .enter && (is_ctrl || is_alt) {
		app.insert_newline()
		return
	}
	if is_ctrl {
		// ctrl+o is the guaranteed newline fallback: ctrl+j/ctrl+m are
		// indistinguishable from enter (ICRNL maps them all to \n),
		// and shift+enter only arrives distinctly on kitty-protocol terms.
		if e.code == .o {
			app.insert_newline()
			return
		}
		match e.code {
			.c { app.quit() }
			.d {
				// sessions modal steals ctrl+d to delete the marked item
				if app.has_modal && app.modal.selectable && app.modal.tag == 'sessions' {
					app.delete_marked_session()
				} else {
					app.quit()
				}
			}
			.w {
				if !app.has_modal && !app.has_pending {
					app.close_active_tab()
				}
			}
			else {}
		}
		return
	}
	// modal dialog open: picker keys or close keys, rest swallowed
	if app.has_modal {
		if app.modal.selectable {
			match e.code {
				.escape {
					app.close_modal()
					return
				}
				.enter {
					app.apply_modal()
					return
				}
				.up {
					// len==0 guard: % 0 panics (SIGFPE kills the app);
					// reachable via /mcp with no servers configured.
					if app.modal.lines.len == 0 {
						return
					}
					if app.modal.sel < 0 || app.modal.sel >= app.modal.lines.len {
						app.modal.sel = 0
					} else if app.modal.sel > 0 {
						app.modal.sel--
					} else {
						app.modal.sel = app.modal.lines.len - 1
					}
					return
				}
				.down {
					if app.modal.lines.len == 0 {
						return
					}
					if app.modal.sel < 0 || app.modal.sel >= app.modal.lines.len {
						app.modal.sel = 0
					} else {
						app.modal.sel = (app.modal.sel + 1) % app.modal.lines.len
					}
					return
				}
				.left {
					// /perms: cycle the selected tool allow -> ask -> deny
					if app.modal.tag == 'perms' {
						app.perm_cycle(-1)
					}
					return
				}
				.right {
					if app.modal.tag == 'perms' {
						app.perm_cycle(1)
					}
					return
				}
				else {}
			}
			mut ch := ''
			if e.utf8 != '' {
				ch = e.utf8
			} else if e.ascii >= 32 && e.ascii < 127 {
				ch = e.ascii.ascii_str()
			}
			if app.modal.tag == 'mcp' && (ch == 'r' || ch == 'R') {
				app.mcp_reconnect()
				return
			}
			if ch == 'q' || ch == 'Q' {
				app.close_modal()
			}
			return
		}
		if e.code == .escape || e.code == .enter {
			app.close_modal()
			return
		}
		mut ch2 := ''
		if e.utf8 != '' {
			ch2 = e.utf8
		} else if e.ascii >= 32 && e.ascii < 127 {
			ch2 = e.ascii.ascii_str()
		}
		if ch2 == 'q' || ch2 == 'Q' || ch2 == ' ' {
			app.close_modal()
		}
		return
	}
	match e.code {
		.enter {
			if is_shift || is_alt {
				app.insert_newline()
				return
			}
			// term.ui merges one read() into one event: an Enter batched with
			// surrounding text arrives as code=.enter with the whole batch in
			// utf8. Honor the Enter first, then feed the rest through the
			// batch splitter; a lone Enter (or a kitty-protocol Enter without
			// \n) takes the normal path.
			if e.utf8.contains('\n') && e.utf8 != '\n' {
				app.press_enter()
				mut rest := e.utf8.replace('\r\n', '\n').replace('\r', '\n')
				rest = rest.trim_string_left('\n')
				if rest != '' {
					app.feed_keys(rest)
				}
				return
			}
			app.press_enter()
		}
		.escape {
			app.input = ''
			app.cursor = 0
			app.comp_sel = 0
			app.sel_active = false
			app.isel_active = false
			app.input_scroll = 0
		}
		.tab {
			if !app.has_pending && !app.busy {
				ms := app.cmd_matches()
				if ms.len > 0 {
					app.accept_completion(ms)
				} else {
					mm, _, _ := app.mention_matches()
					if mm.len > 0 {
						app.accept_mention(mm)
					}
				}
			}
		}
		.backspace {
			if app.cursor > 0 && app.input.len > 0 {
				prev := prev_rune_start(app.input, app.cursor)
				app.input = app.input[..prev] + app.input[app.cursor..]
				app.cursor = prev
				app.comp_sel = 0
			}
		}
		.delete {
			if app.cursor < app.input.len {
				nxt := next_rune_start(app.input, app.cursor)
				app.input = app.input[..app.cursor] + app.input[nxt..]
				app.comp_sel = 0
			}
		}
		.home {
			a, _ := app.line_bounds()
			app.cursor = a
		}
		.end {
			_, b := app.line_bounds()
			app.cursor = b
		}
		.up {
			vw := app.input_vw()
			if input_visuals(app.input, vw).len > 1 && app.move_cursor_vert(true, vw) {
				return
			}
			ms := app.cmd_matches()
			if ms.len > 0 {
				app.comp_sel = (app.comp_sel - 1 + ms.len) % ms.len
			} else {
				mm, _, _ := app.mention_matches()
				if mm.len > 0 {
					app.comp_sel = (app.comp_sel - 1 + mm.len) % mm.len
				} else {
					app.follow = false
					app.view_top -= 5
					if app.view_top < 0 {
						app.view_top = 0
					}
				}
			}
		}
		.down {
			vw := app.input_vw()
			if input_visuals(app.input, vw).len > 1 && app.move_cursor_vert(false, vw) {
				return
			}
			ms := app.cmd_matches()
			if ms.len > 0 {
				app.comp_sel = (app.comp_sel + 1) % ms.len
			} else {
				mm, _, _ := app.mention_matches()
				if mm.len > 0 {
					app.comp_sel = (app.comp_sel + 1) % mm.len
				} else {
					app.view_top += 5
				}
			}
		}
		.page_up {
			app.follow = false
			app.view_top -= 20
			if app.view_top < 0 {
				app.view_top = 0
			}
		}
		.page_down {
			app.view_top += 20
		}
		.left {
			if app.cursor > 0 {
				app.cursor = prev_rune_start(app.input, app.cursor)
			}
		}
		.right {
			if app.cursor < app.input.len {
				app.cursor = next_rune_start(app.input, app.cursor)
			}
		}
		else {
			mut s := ''
			if e.utf8 != '' {
				s = e.utf8
			} else if e.ascii >= 32 && e.ascii < 127 {
				s = e.ascii.ascii_str()
			}
			if s != '' {
				// batches may carry newlines (fast bursts, post-freeze
				// flush): feed_keys submits completed lines like paced
				// Enters and keeps pastes as draft.
				app.feed_keys(s)
			}
		}
	}
}

fn prev_rune_start(s string, at int) int {
	mut i := at - 1
	for i > 0 && !is_utf8_leading(s[i]) {
		i--
	}
	return i
}

fn next_rune_start(s string, at int) int {
	mut i := at + 1
	for i < s.len && !is_utf8_leading(s[i]) {
		i++
	}
	return i
}

fn is_utf8_leading(b u8) bool {
	return b & 0xC0 != 0x80
}
