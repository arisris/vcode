module tui

// tab_show_title clips a session title to max runes (no clip when it fits).
// Titles are stored at most 24+1 runes, so max=24 shows them in full —
// e.g. 'Pure V coding agent' (19) must never render as 'Pure V codin…'.
// max <= 0 falls back to 24.
fn tab_show_title(title string, max int) string {
	m := if max <= 0 { 24 } else { max }
	tr := title.runes()
	if tr.len > m {
		return tr[..m].string() + '…'
	}
	return title
}

// min_tab_w is the minimum tab item width (body + cross cell). Short
// titles are padded so tabs look uniform and the '+' sits predictably.
const min_tab_w = 16

// active_pill renders the active session tab: a pill with the state mark,
// the title padded to the minimum width, and a right-aligned cross, drawn
// with the tab background. (Single spaces — double padding is what
// looked broken.)
fn active_pill(mark string, title string, flag string) string {
	core := ' ${mark} ${tab_show_title(title, 24)}${flag} '
	mut pad := min_tab_w - core.runes().len - '× '.runes().len
	if pad < 0 {
		pad = 0
	}
	return core + ' '.repeat(pad) + '× '
}

// inactive_tab_text renders a non-active tab: mark slot plus title padded
// to the minimum width and one pad cell (the cross cell itself is drawn
// separately, hover-only). The mark slot keeps titles aligned when tabs
// switch active state.
fn inactive_tab_text(mark string, title string, flag string) string {
	core := ' ${mark} ${tab_show_title(title, 24)}${flag} '
	mut pad := min_tab_w - core.runes().len - 1 // 1 for the cross cell
	if pad < 0 {
		pad = 0
	}
	return core + ' '.repeat(pad)
}

// session_empty reports whether a session has no content yet.
fn session_empty(s Session) bool {
	return s.transcript.len == 0 && s.history.len == 0
}

// tab_mark picks the 1-rune state mark at the bullet position: a spinner
// frame while loading, '~' once loading finished, a bullet when the active
// session is still empty, blank otherwise. Single rune keeps tab widths stable.
fn tab_mark(loading bool, done bool, active_empty bool, frame string) string {
	if loading {
		return frame
	}
	if done {
		return '~'
	}
	if active_empty {
		return '●'
	}
	return ' '
}

// done_visible: the '~' completion stamp shows whenever its tab is
// active and hides while inactive (same display rule as the cross).
fn done_visible(i int, active int, just_done bool) bool {
	return i == active && just_done
}

// show_close reports whether a tab's close cross is visible: it appears
// while the mouse hovers anywhere over that tab (body or cross cell).
// x0/x1 bound the whole tab region (body + cross cell, x1 exclusive).
fn show_close(hover_x int, hover_y int, x0 int, x1 int) bool {
	return hover_y == 0 && hover_x >= x0 && hover_x < x1
}

// find_hit returns the position in hits covering x, or -1.
fn find_hit(x int, hits []TabHit) int {
	for i, h in hits {
		if x >= h.x0 && x < h.x1 {
			return i
		}
	}
	return -1
}

// save_current snapshots live state into the active session.
fn (mut app App) save_current() {
	if app.active < 0 || app.active >= app.sessions.len {
		return
	}
	app.sessions[app.active].transcript = app.transcript.clone()
	app.sessions[app.active].history = app.ag.history.clone()
	app.sessions[app.active].model = app.cfg.model
	app.sessions[app.active].agent = app.ag.agent_id
	app.sessions[app.active].view_top = app.view_top
	app.sessions[app.active].follow = app.follow
	app.sessions[app.active].busy = app.busy
	app.sessions[app.active].streaming = app.streaming
	app.sessions[app.active].status = app.status
	app.sessions[app.active].pending = app.pending
	app.sessions[app.active].has_pending = app.has_pending
	app.sessions[app.active].perm_sel = app.perm_sel
	app.sessions[app.active].question = app.question
	app.sessions[app.active].has_question = app.has_question
	app.sessions[app.active].open_tool = app.open_tool
	app.sessions[app.active].open_call = app.open_call
	app.persist_active()
}

// load_active restores live state from the active session.
fn (mut app App) load_active() {
	if app.active < 0 || app.active >= app.sessions.len {
		return
	}
	app.clear_selection()
	s := app.sessions[app.active]
	app.transcript = s.transcript.clone()
	app.ag.history = s.history.clone()
	app.ag.agent_id = s.agent
	app.cfg.model = s.model
	app.ag.cfg.model = s.model
	app.ag.client.model = s.model
	app.view_top = s.view_top
	app.follow = s.follow
	app.busy = s.busy
	app.streaming = s.streaming
	app.status = s.status
	app.pending = s.pending
	app.has_pending = s.has_pending
	app.perm_sel = s.perm_sel
	app.question = s.question
	app.has_question = s.has_question
	app.open_tool = s.open_tool
	app.open_call = s.open_call
}

// sess_idx finds a session by id, or -1.
fn (app &App) sess_idx(sid string) int {
	if sid == '' {
		return app.active
	}
	for i, s in app.sessions {
		if s.id == sid {
			return i
		}
	}
	return -1
}

// any_pending reports whether any session waits for approval or answers.
fn (app &App) any_pending() bool {
	for s in app.sessions {
		if s.has_pending || s.has_question {
			return true
		}
	}
	return app.has_pending || app.has_question
}

// switch_tab moves to sessions[i]. Always allowed except while the active tab
// waits for approval (that decision must be answered first). Busy tabs keep
// running in the background.
fn (mut app App) switch_tab(i int) bool {
	if i == app.active {
		return true
	}
	if i < 0 || i >= app.sessions.len {
		return false
	}
	if app.has_pending || app.has_question {
		app.status = 'answer the pending approval first (y/a/n, arrows+enter)'
		return false
	}
	app.save_current()
	app.active = i
	app.load_active()
	return true
}

fn (mut app App) new_session() int {
	id := 's${app.next_sid}'
	app.next_sid++
	app.sessions << Session{ id: id, title: 'New Session', model: app.cfg.model, agent: app.ag.agent_id, status: 'ready' }
	return app.sessions.len - 1
}

// close_tab_at deletes sessions[i]; the list never becomes empty.
// A busy or approval-waiting tab cannot be closed (its worker is live).
fn (mut app App) close_tab_at(i int) {
	if app.sessions.len == 0 || i < 0 || i >= app.sessions.len {
		return
	}
	if app.sessions[i].busy || app.sessions[i].has_pending || app.sessions[i].has_question {
		app.status = 'tab is busy — wait for the turn to finish'
		return
	}
	if app.sessions.len == 1 {
		app.sessions[0] = Session{ id: 's${app.next_sid}', title: 'New Session', model: app.cfg.model, agent: app.ag.agent_id, status: 'ready' }
		app.next_sid++
		app.active = 0
	} else {
		app.sessions.delete(i)
		if app.active > i {
			app.active--
		} else if app.active == i {
			if app.active >= app.sessions.len {
				app.active = app.sessions.len - 1
			}
		}
	}
	app.load_active()
	app.status = 'session closed'
}

fn (mut app App) close_active_tab() {
	app.close_tab_at(app.active)
}

// session_lines builds /sessions modal rows (index-aligned).
fn (app &App) session_lines() []string {
	mut out := []string{}
	for i, s in app.sessions {
		mark := if i == app.active { '●' } else { '○' }
		busy := if s.busy { ' …running' } else { '' }
		pend := if s.has_pending { ' [approval]' } else if s.has_question { ' [question]' } else { '' }
		out << '${mark} ${i + 1} ${s.title} [${s.agent}] (${s.history.len} msgs)${busy}${pend}'
	}
	return out
}
