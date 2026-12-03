module tui

import agent
import llm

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
	assert app.status == 'answer the pending approval first (y/a/n, arrows+enter)'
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

fn test_tab_show_title_full_for_reference() {
	// reference header shows 'Pure V coding agent' in full — must not clip
	assert tab_show_title('Pure V coding agent', 24) == 'Pure V coding agent'
	assert tab_show_title('Pure V coding agent', 0) == 'Pure V coding agent'
	assert tab_show_title('abcdefghijklmnopqrstuvwxyz', 24) == 'abcdefghijklmnopqrstuvwx…'
	assert tab_show_title('hi', 24) == 'hi'
}

fn test_tab_texts_match_reference() {
	// reference: active pill is tight (single spaces), inactive is plain;
	// short titles pad to min_tab_w with a right-aligned cross
	assert active_pill('●', 'New Session', '') == ' ● New Session × '
	assert active_pill('●', 'New Session', '').runes().len >= min_tab_w
	assert active_pill('~', 'halo', '') == ' ~ halo       × '
	assert active_pill('~', 'halo', '').runes().len == min_tab_w
	assert active_pill(' ', 'fix', '?') == '   fix?       × '
	assert inactive_tab_text(' ', 'New Session', '') == '   New Session '
	assert inactive_tab_text(' ', 'halo', '') == '   halo        '
	assert inactive_tab_text(' ', 'halo', '').runes().len + 1 == min_tab_w
	assert inactive_tab_text(' ', 'x', '?') == '   x?          '
}

fn test_tab_mark_states() {
	// loading wins over everything and shows the spinner frame
	assert tab_mark(true, false, true, '⠋') == '⠋'
	assert tab_mark(true, false, false, '⠙') == '⠙'
	// '~' marks a finished turn until the tab is viewed
	assert tab_mark(false, true, false, '⠋') == '~'
	assert tab_mark(true, true, false, '⠋') == '⠋'
	// bullet only while the active session is still empty
	assert tab_mark(false, false, true, '⠋') == '●'
	assert tab_mark(false, false, false, '⠋') == ' '
}

fn test_sync_mirrors_busy_to_session() {
	// regression: busy never reached the session, so the header spinner
	// never showed during tool runs (streaming empty, s.busy stuck false)
	mut app := &App{}
	app.sessions = [Session{ id: 's1', title: 'New Session', model: 'm' }]
	app.active = 0
	app.busy = true
	app.sync_live_to_active()
	assert app.sessions[0].busy == true
	loading := app.sessions[0].busy || app.sessions[0].streaming != ''
	assert tab_mark(loading, false, false, spin_frames[0]) == spin_frames[0]
	app.busy = false
	app.sync_live_to_active()
	assert app.sessions[0].busy == false
}

fn test_done_mark_lifecycle() {
	mut app := &App{}
	app.sessions = [Session{ id: 's1', title: 'work', model: 'm' }]
	app.active = 0
	// finishing a turn stamps '~' on that session
	app.busy = true
	app.apply(agent.UiEvent{ kind: 'turn_done', sid: 's1', history: []llm.Message{} })
	assert app.sessions[0].just_done == true
	assert app.sessions[0].busy == false
	assert tab_mark(false, done_visible(0, 0, true), false, spin_frames[0]) == '~'
	// '~' shows only on the active tab (like the cross)
	assert done_visible(0, 0, true) == true
	assert done_visible(1, 0, true) == false
	assert done_visible(0, 0, false) == false
	// '~' is a persistent completion stamp: leaving and returning keeps it,
	// it only hides while the tab is inactive; /clear resets it
	app.sessions << Session{ id: 's2', title: 'other', model: 'm', just_done: true }
	assert app.switch_tab(1) == true
	assert app.sessions[0].just_done == true
	assert app.sessions[1].just_done == true
	assert done_visible(1, 1, true) == true
	assert done_visible(0, 1, true) == false
	assert app.switch_tab(0) == true
	assert app.sessions[0].just_done == true
	// /clear resets a fresh tab (no stale '~' on empty sessions)
	app.run_command('/clear')
	assert app.sessions[app.active].just_done == false
}

fn test_session_empty() {
	assert session_empty(Session{ id: 's1', title: 't', model: 'm' }) == true
	assert session_empty(Session{
		id:         's1'
		title:      't'
		model:      'm'
		transcript: [Block{ kind: 'user', body: 'hi' }]
	}) == false
	assert session_empty(Session{
		id:      's1'
		title:   't'
		model:   'm'
		history: [llm.Message{ role: 'user', content: 'hi' }]
	}) == false
}

fn test_show_close_hover_anywhere_on_tab() {
	// tab region [4, 12): hovering body, cross cell, or anywhere inside shows it
	assert show_close(4, 0, 4, 12) == true
	assert show_close(7, 0, 4, 12) == true
	assert show_close(11, 0, 4, 12) == true
	assert show_close(3, 0, 4, 12) == false
	assert show_close(12, 0, 4, 12) == false
	assert show_close(7, 1, 4, 12) == false
	assert show_close(-1, -1, 4, 12) == false
}

fn test_default_session_title_is_new_session() {
	mut app := &App{}
	app.sessions = [Session{ id: 's1', title: 'New Session', model: 'm' }]
	idx := app.new_session()
	assert app.sessions[idx].title == 'New Session'
	// closing the last tab resets to a fresh 'New Session', never empty
	app.sessions = [Session{ id: 's9', title: 'work', model: 'm' }]
	app.active = 0
	app.close_tab_at(0)
	assert app.sessions.len == 1
	assert app.sessions[0].title == 'New Session'
}

fn test_plus_button_opens_new_session() {
	mut app := &App{}
	app.sessions = [Session{ id: 's1', title: 'New Session', model: 'm' }]
	app.active = 0
	// synthetic header hits: tab body + '+' sentinel (idx == -1)
	app.tab_hits = [TabHit{ x0: 1, x1: 10, idx: 0 }, TabHit{ x0: 10, x1: 13, idx: -1 }]
	app.handle_click(11, 0)
	assert app.sessions.len == 2
	assert app.active == 1
	assert app.sessions[1].title == 'New Session'
	// plus is blocked while an approval is pending (same guard as /new)
	app.has_pending = true
	app.handle_click(11, 0)
	assert app.sessions.len == 2
	assert app.status == 'answer the pending approval first (y/a/n, arrows+enter)'
}
