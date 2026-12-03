module tui

import agent

// --- events from the agent thread (applied on the UI thread) ---

fn (mut app App) apply(ev agent.UiEvent) {
	// route background-session events to their session; live App mirrors active
	idx := app.sess_idx(ev.sid)
	if idx >= 0 && idx != app.active {
		app.apply_to_session(idx, ev)
		return
	}
	match ev.kind {
		'text_delta' {
			app.streaming += ev.text
			app.sessions[app.active].streaming = app.streaming
			app.follow = true
		}
		'tool_announce' {
			app.flush_stream()
			app.transcript << Block{
				kind: 'tool'
				head: '${ev.tool}(…)'
				body: 'running...'
			}
			app.open_tool = app.transcript.len - 1
			app.open_call = ev.call_id
			app.follow = true
			app.sync_live_to_active()
		}
		'tool_args' {
			if app.open_tool >= 0 && app.open_tool < app.transcript.len
				&& app.open_call == ev.call_id {
				app.transcript[app.open_tool].head = '${ev.tool}(${ev.text})'
				app.sync_live_to_active()
			}
		}
		'tool_result' {
			if app.open_tool >= 0 && app.open_tool < app.transcript.len {
				app.transcript[app.open_tool].body = '${ev.detail}: ${ev.text}'
			} else {
				app.transcript << Block{ kind: 'tool', head: ev.tool, body: ev.text }
			}
			app.open_tool = -1
			app.open_call = ''
			app.follow = true
			app.sync_live_to_active()
		}
		'approval_request' {
			app.pending = Pending{ tool: ev.tool, detail: ev.detail, call_id: ev.call_id }
			app.has_pending = true
			app.perm_sel = 0
			app.sync_live_to_active()
		}
		'status' {
			app.status = ev.text
			app.sessions[app.active].status = ev.text
		}
		'turn_done' {
			// streaming already holds the full text; just commit it.
			app.flush_stream()
			app.ag.history = ev.history
			app.busy = false
			app.status = 'ready'
			app.follow = true
			app.sessions[app.active].just_done = true
			app.sync_live_to_active()
			app.persist_active()
		}
		'turn_error' {
			app.flush_stream()
			app.transcript << Block{ kind: 'error', body: ev.text }
			app.busy = false
			app.status = 'error'
			app.follow = true
			app.sessions[app.active].just_done = true
			app.sync_live_to_active()
			app.persist_active()
		}
		else {}
	}
}

// apply_to_session folds a worker event into a background session. Text and
// tool blocks accumulate there; an approval pulls the user to that tab.
fn (mut app App) apply_to_session(idx int, ev agent.UiEvent) {
	mut s := &app.sessions[idx]
	match ev.kind {
		'text_delta' {
			s.streaming += ev.text
			s.follow = true
		}
		'tool_announce' {
			if s.streaming != '' {
				s.transcript << Block{ kind: 'assistant', body: s.streaming }
				s.streaming = ''
			}
			s.transcript << Block{ kind: 'tool', head: '${ev.tool}(…)', body: 'running...' }
			s.open_tool = s.transcript.len - 1
			s.open_call = ev.call_id
			s.follow = true
		}
		'tool_args' {
			if s.open_tool >= 0 && s.open_tool < s.transcript.len && s.open_call == ev.call_id {
				s.transcript[s.open_tool].head = '${ev.tool}(${ev.text})'
			}
		}
		'tool_result' {
			if s.open_tool >= 0 && s.open_tool < s.transcript.len {
				s.transcript[s.open_tool].body = '${ev.detail}: ${ev.text}'
			} else {
				s.transcript << Block{ kind: 'tool', head: ev.tool, body: ev.text }
			}
			s.open_tool = -1
			s.open_call = ''
			s.follow = true
		}
		'approval_request' {
			s.pending = Pending{ tool: ev.tool, detail: ev.detail, call_id: ev.call_id }
			s.has_pending = true
			s.perm_sel = 0
			// pull the user to the tab that needs a decision
			app.save_current()
			app.active = idx
			app.load_active()
			app.toast('Approval needed in tab ${idx + 1}')
		}
		'status' {
			s.status = ev.text
		}
		'turn_done' {
			if s.streaming != '' {
				s.transcript << Block{ kind: 'assistant', body: s.streaming }
				s.streaming = ''
			}
			s.history = ev.history
			s.busy = false
			s.status = 'ready'
			s.follow = true
			s.just_done = true
			persist_session(app.sessions[idx])
		}
		'turn_error' {
			if s.streaming != '' {
				s.transcript << Block{ kind: 'assistant', body: s.streaming }
				s.streaming = ''
			}
			s.transcript << Block{ kind: 'error', body: ev.text }
			s.busy = false
			s.status = 'error'
			s.follow = true
			s.just_done = true
			persist_session(app.sessions[idx])
		}
		else {}
	}
}

// sync_live_to_active mirrors live render state back into the active session.
fn (mut app App) sync_live_to_active() {
	if app.active < 0 || app.active >= app.sessions.len {
		return
	}
	app.sessions[app.active].transcript = app.transcript.clone()
	app.sessions[app.active].history = app.ag.history.clone()
	app.sessions[app.active].busy = app.busy
	app.sessions[app.active].streaming = app.streaming
	app.sessions[app.active].status = app.status
	app.sessions[app.active].pending = app.pending
	app.sessions[app.active].has_pending = app.has_pending
	app.sessions[app.active].perm_sel = app.perm_sel
	app.sessions[app.active].open_tool = app.open_tool
	app.sessions[app.active].open_call = app.open_call
	app.sessions[app.active].follow = app.follow
	app.sessions[app.active].agent = app.ag.agent_id
}

fn (mut app App) flush_stream() {
	if app.streaming != '' {
		app.transcript << Block{ kind: 'assistant', body: app.streaming }
		app.streaming = ''
	}
}

// --- input ---

fn worker(ag agent.Agent, prompt string) {
	mut m := ag
	m.run_turn(prompt)
}

fn (mut app App) reply(decision string) {
	app.replych <- decision
	app.has_pending = false
	if decision == 'allow-always' {
		app.ag.allow_always[app.pending.tool] = true
	}
	app.status = 'running ${app.pending.tool}...'
	app.sync_live_to_active()
}
