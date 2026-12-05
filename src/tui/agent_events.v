module tui

import agent
import tools

// --- events from the agent thread (applied on the UI thread) ---

// find_tool_row returns the index of the still-open tool row for call_id
// (scan from the end; nested subagent children interleave rows), or -1.
// Rows are matched by wire call id, not by the single open_tool slot, so a
// child tool completing never orphans its parent's row as forever-running.
fn find_tool_row(transcript []Block, call_id string) int {
	if call_id == '' {
		return -1
	}
	for i := transcript.len - 1; i >= 0; i-- {
		b := transcript[i]
		if b.kind == 'tool' && b.call_id == call_id
			&& (b.status == 'running' || b.status == 'approval') {
			return i
		}
	}
	return -1
}

// close_stale_tools marks orphaned running rows failed so spinners always
// stop on turn end (worker crash, missed result). Normal flow closes every
// row via its own tool_result; this only fires on the abnormal path.
// Returns true when it changed anything (frame healer uses it to resync).
fn close_stale_tools(mut transcript []Block) bool {
	mut changed := false
	for i in 0 .. transcript.len {
		if transcript[i].kind == 'tool'
			&& (transcript[i].status == 'running' || transcript[i].status == 'approval') {
			if transcript[i].body == '' || transcript[i].body == 'running...' {
				transcript[i].body = '(interrupted — no result reported)'
			}
			transcript[i].status = 'failed'
			changed = true
		}
	}
	return changed
}

// find_pending_tool_row returns the most recent still-open row for the same
// tool whose head is still the pending verb (args never landed), or -1.
// This heals announce/args id mismatches: the ids differ so find_tool_row
// misses, but the tool matches and the head proves args never arrived.
fn find_pending_tool_row(transcript []Block, tool string) int {
	if tool == '' {
		return -1
	}
	pending := tools.tool_summary(tool, '')
	for i := transcript.len - 1; i >= 0; i-- {
		b := transcript[i]
		if b.kind == 'tool' && b.tool == tool && b.head == pending
			&& (b.status == 'running' || b.status == 'approval') {
			return i
		}
	}
	return -1
}

// find_open_tool_row returns the most recent still-open row for the same
// tool regardless of head, or -1. Result-side last resort: an id-mismatched
// result still closes the right tool instead of stranding a spinner.
fn find_open_tool_row(transcript []Block, tool string) int {
	if tool == '' {
		return -1
	}
	for i := transcript.len - 1; i >= 0; i-- {
		b := transcript[i]
		if b.kind == 'tool' && b.tool == tool
			&& (b.status == 'running' || b.status == 'approval') {
			return i
		}
	}
	return -1
}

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
				kind:    'tool'
				tool:    ev.tool
				head:    tools.tool_summary(ev.tool, ev.text)
				body:    'running...'
				status:  'running'
				call_id: ev.call_id
			}
			app.open_tool = app.transcript.len - 1
			app.open_call = ev.call_id
			app.follow = true
			app.sync_live_to_active()
		}
		'tool_args' {
			args_idx := find_tool_row(app.transcript, ev.call_id)
			if args_idx >= 0 {
				app.transcript[args_idx].tool = ev.tool
				app.transcript[args_idx].head = tools.tool_summary(ev.tool, ev.text)
				app.sync_live_to_active()
			} else if app.open_tool >= 0 && app.open_tool < app.transcript.len
				&& app.open_call == ev.call_id {
				app.transcript[app.open_tool].tool = ev.tool
				app.transcript[app.open_tool].head = tools.tool_summary(ev.tool, ev.text)
				app.sync_live_to_active()
			} else if app.open_tool >= 0 && app.open_tool < app.transcript.len
				&& app.open_call == '' && app.transcript[app.open_tool].call_id == ''
				&& (app.transcript[app.open_tool].status == 'running'
					|| app.transcript[app.open_tool].status == 'approval') {
				// late-id adoption: the announce fired before the wire id
				// arrived (empty call_id, pending-verb head like
				// `Reading file…`). Claim that orphan for this call so the
				// later result matches instead of stranding a spinner.
				app.transcript[app.open_tool].tool = ev.tool
				app.transcript[app.open_tool].head = tools.tool_summary(ev.tool, ev.text)
				app.transcript[app.open_tool].call_id = ev.call_id
				app.open_call = ev.call_id
				app.sync_live_to_active()
			} else {
				// id-mismatch fallback BEFORE creating anything: same
				// tool with a still-pending head means args never landed
				// on the announce row (announce id != args id). Claim
				// the most recent such orphan; only when none exists is
				// this a truly announceless call (subagent child) that
				// needs a fresh row.
				fb := find_pending_tool_row(app.transcript, ev.tool)
				if fb >= 0 {
					app.transcript[fb].tool = ev.tool
					app.transcript[fb].head = tools.tool_summary(ev.tool, ev.text)
					app.transcript[fb].call_id = ev.call_id
					if fb == app.open_tool {
						app.open_call = ev.call_id
					}
					app.sync_live_to_active()
				} else if ev.call_id != '' {
					// no announce row (e.g. subagent child tools emit no
					// announce): create the running row here so tool_result
					// has something to close with a proper head.
					app.transcript << Block{
						kind:    'tool'
						tool:    ev.tool
						head:    tools.tool_summary(ev.tool, ev.text)
						body:    'running...'
						status:  'running'
						call_id: ev.call_id
					}
					app.open_tool = app.transcript.len - 1
					app.open_call = ev.call_id
					app.follow = true
					app.sync_live_to_active()
				}
			}
		}
		'tool_result' {
			res_idx := find_tool_row(app.transcript, ev.call_id)
			if res_idx >= 0 {
				app.transcript[res_idx].body = ev.text
				app.transcript[res_idx].status = ev.detail
				if app.open_call == ev.call_id {
					app.open_tool = -1
					app.open_call = ''
				}
			} else if app.open_tool >= 0 && app.open_tool < app.transcript.len
				&& (ev.call_id == '' || app.open_call == ev.call_id) {
				app.transcript[app.open_tool].body = ev.text
				app.transcript[app.open_tool].status = ev.detail
				app.open_tool = -1
				app.open_call = ''
			} else if find_open_tool_row(app.transcript, ev.tool) >= 0 {
				// id-mismatch fallback: same tool still open, wrong id.
				// Close it instead of stranding a spinner + appending a
				// headless duplicate.
				fb_res := find_open_tool_row(app.transcript, ev.tool)
				app.transcript[fb_res].body = ev.text
				app.transcript[fb_res].status = ev.detail
				if fb_res == app.open_tool {
					app.open_tool = -1
					app.open_call = ''
				}
			} else {
				// last-resort row (args event was never seen): never leave
				// head empty — an empty head renders a blank spinner line
				// and breaks grouping. Pending-verb summary is the honest
				// fallback when the real args preview is gone.
				app.transcript << Block{
					kind:    'tool'
					tool:    ev.tool
					head:    tools.tool_summary(ev.tool, '')
					body:    ev.text
					status:  ev.detail
					call_id: ev.call_id
				}
				if app.open_call == ev.call_id {
					app.open_tool = -1
					app.open_call = ''
				}
			}
			app.follow = true
			app.sync_live_to_active()
		}
		'approval_request' {
			app.pending = Pending{ tool: ev.tool, detail: ev.detail, call_id: ev.call_id }
			app.has_pending = true
			app.perm_sel = 0
			// the tool row goes amber until the user decides (opencode
			// permission-warning parity)
			appr_idx := find_tool_row(app.transcript, ev.call_id)
			if appr_idx >= 0 {
				app.transcript[appr_idx].status = 'approval'
			} else if app.open_tool >= 0 && app.open_tool < app.transcript.len
				&& app.open_call == ev.call_id {
				app.transcript[app.open_tool].status = 'approval'
			}
			app.sync_live_to_active()
		}
		'question_request' {
			st := question_from_args(ev.text, ev.call_id, ev.sid) or {
				qfail_idx := find_tool_row(app.transcript, ev.call_id)
				if qfail_idx >= 0 {
					app.transcript[qfail_idx].tool = 'question'
					app.transcript[qfail_idx].head = tools.tool_summary('question',
						ev.text)
					app.transcript[qfail_idx].body = 'failed: ${err.msg()}'
					app.transcript[qfail_idx].status = 'failed'
					if app.open_call == ev.call_id {
						app.open_tool = -1
						app.open_call = ''
					}
				} else if app.open_tool >= 0 && app.open_tool < app.transcript.len
					&& app.open_call == ev.call_id {
					app.transcript[app.open_tool].tool = 'question'
					app.transcript[app.open_tool].head = tools.tool_summary('question',
						ev.text)
					app.transcript[app.open_tool].body = 'failed: ${err.msg()}'
					app.transcript[app.open_tool].status = 'failed'
					app.open_tool = -1
					app.open_call = ''
				} else {
					app.transcript << Block{
						kind:    'tool'
						tool:    'question'
						head:    tools.tool_summary('question', ev.text)
						body:    'failed: ${err.msg()}'
						status:  'failed'
						call_id: ev.call_id
					}
				}
				app.replych <- 'cancel'
				app.sync_live_to_active()
				return
			}
			app.flush_stream()
			// reuse the tool_announce row (opencode `→ Asked N questions`
			// parity); the tool_result fills body/status once
			// answered/dismissed. Appending a second row here orphans the
			// announce row as a forever-`running...` ghost.
			q_idx := find_tool_row(app.transcript, ev.call_id)
			if q_idx >= 0 {
				app.transcript[q_idx].tool = 'question'
				app.transcript[q_idx].head = tools.tool_summary('question',
					ev.text)
				app.transcript[q_idx].body = 'running...'
				app.transcript[q_idx].status = 'running'
			} else if app.open_tool >= 0 && app.open_tool < app.transcript.len
				&& app.open_call == ev.call_id {
				app.transcript[app.open_tool].tool = 'question'
				app.transcript[app.open_tool].head = tools.tool_summary('question',
					ev.text)
				app.transcript[app.open_tool].body = 'running...'
				app.transcript[app.open_tool].status = 'running'
			} else {
				app.transcript << Block{
					kind:    'tool'
					tool:    'question'
					head:    tools.tool_summary('question', ev.text)
					body:    'running...'
					status:  'running'
					call_id: ev.call_id
				}
				app.open_tool = app.transcript.len - 1
				app.open_call = ev.call_id
			}
			app.question = st
			app.has_question = true
			app.follow = true
			app.sync_live_to_active()
		}
		'status' {
			app.status = ev.text
			app.sessions[app.active].status = ev.text
		}
		'turn_done' {
			// streaming already holds the full text; just commit it.
			app.flush_stream()
			// safety net: no row may stay open past turn end (missed result
			// would spin its spinner forever).
			close_stale_tools(mut app.transcript)
			app.open_tool = -1
			app.open_call = ''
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
			close_stale_tools(mut app.transcript)
			app.open_tool = -1
			app.open_call = ''
			app.transcript << Block{ kind: 'error', body: ev.text }
			app.busy = false
			app.status = 'error'
			app.follow = true
			app.sessions[app.active].just_done = true
			app.sync_live_to_active()
			app.persist_active()
		}
		'compact_done' {
			// stale event (tab closed mid-flight): never touch live state.
			app.compacting = false
			if app.sess_idx(ev.sid) != app.active {
				return
			}
			new_hist, before, after := apply_compact_done(app.ag.history, ev.text)
			app.ag.history = new_hist
			if after == before {
				app.status = 'compact finished — nothing to compact (${before} msgs)'
			} else {
				app.transcript << Block{ kind: 'info', body: 'compacted ${before} → ${after} messages' }
				app.status = 'compacted ${before} → ${after} msgs'
			}
			app.follow = true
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
			s.transcript << Block{
				kind:    'tool'
				tool:    ev.tool
				head:    tools.tool_summary(ev.tool, ev.text)
				body:    'running...'
				status:  'running'
				call_id: ev.call_id
			}
			s.open_tool = s.transcript.len - 1
			s.open_call = ev.call_id
			s.follow = true
		}
		'tool_args' {
			sargs_idx := find_tool_row(s.transcript, ev.call_id)
			if sargs_idx >= 0 {
				s.transcript[sargs_idx].tool = ev.tool
				s.transcript[sargs_idx].head = tools.tool_summary(ev.tool, ev.text)
			} else if s.open_tool >= 0 && s.open_tool < s.transcript.len
				&& s.open_call == ev.call_id {
				s.transcript[s.open_tool].tool = ev.tool
				s.transcript[s.open_tool].head = tools.tool_summary(ev.tool, ev.text)
			} else if s.open_tool >= 0 && s.open_tool < s.transcript.len
				&& s.open_call == '' && s.transcript[s.open_tool].call_id == ''
				&& (s.transcript[s.open_tool].status == 'running'
					|| s.transcript[s.open_tool].status == 'approval') {
				// late-id adoption (same as live path): claim the empty-id
				// orphan so the later result closes it.
				s.transcript[s.open_tool].tool = ev.tool
				s.transcript[s.open_tool].head = tools.tool_summary(ev.tool, ev.text)
				s.transcript[s.open_tool].call_id = ev.call_id
				s.open_call = ev.call_id
			} else {
				sfb := find_pending_tool_row(s.transcript, ev.tool)
				if sfb >= 0 {
					s.transcript[sfb].tool = ev.tool
					s.transcript[sfb].head = tools.tool_summary(ev.tool, ev.text)
					s.transcript[sfb].call_id = ev.call_id
					if sfb == s.open_tool {
						s.open_call = ev.call_id
					}
				} else if ev.call_id != '' {
					// no announce row (subagent child): create it here.
					s.transcript << Block{
						kind:    'tool'
						tool:    ev.tool
						head:    tools.tool_summary(ev.tool, ev.text)
						body:    'running...'
						status:  'running'
						call_id: ev.call_id
					}
					s.open_tool = s.transcript.len - 1
					s.open_call = ev.call_id
					s.follow = true
				}
			}
		}
		'tool_result' {
			sres_idx := find_tool_row(s.transcript, ev.call_id)
			if sres_idx >= 0 {
				s.transcript[sres_idx].body = ev.text
				s.transcript[sres_idx].status = ev.detail
				if s.open_call == ev.call_id {
					s.open_tool = -1
					s.open_call = ''
				}
			} else if s.open_tool >= 0 && s.open_tool < s.transcript.len
				&& (ev.call_id == '' || s.open_call == ev.call_id) {
				s.transcript[s.open_tool].body = ev.text
				s.transcript[s.open_tool].status = ev.detail
				s.open_tool = -1
				s.open_call = ''
			} else if find_open_tool_row(s.transcript, ev.tool) >= 0 {
				sfb_res := find_open_tool_row(s.transcript, ev.tool)
				s.transcript[sfb_res].body = ev.text
				s.transcript[sfb_res].status = ev.detail
				if sfb_res == s.open_tool {
					s.open_tool = -1
					s.open_call = ''
				}
			} else {
				s.transcript << Block{
					kind:    'tool'
					tool:    ev.tool
					head:    tools.tool_summary(ev.tool, '')
					body:    ev.text
					status:  ev.detail
					call_id: ev.call_id
				}
				if s.open_call == ev.call_id {
					s.open_tool = -1
					s.open_call = ''
				}
			}
			s.follow = true
		}
		'approval_request' {
			s.pending = Pending{ tool: ev.tool, detail: ev.detail, call_id: ev.call_id }
			s.has_pending = true
			s.perm_sel = 0
			sappr_idx := find_tool_row(s.transcript, ev.call_id)
			if sappr_idx >= 0 {
				s.transcript[sappr_idx].status = 'approval'
			} else if s.open_tool >= 0 && s.open_tool < s.transcript.len
				&& s.open_call == ev.call_id {
				s.transcript[s.open_tool].status = 'approval'
			}
			// pull the user to the tab that needs a decision
			app.save_current()
			app.active = idx
			app.load_active()
			app.toast('Approval needed in tab ${idx + 1}')
		}
		'question_request' {
			st := question_from_args(ev.text, ev.call_id, ev.sid) or {
				sqfail_idx := find_tool_row(s.transcript, ev.call_id)
				if sqfail_idx >= 0 {
					s.transcript[sqfail_idx].tool = 'question'
					s.transcript[sqfail_idx].head = tools.tool_summary('question', ev.text)
					s.transcript[sqfail_idx].body = 'failed: ${err.msg()}'
					s.transcript[sqfail_idx].status = 'failed'
					if s.open_call == ev.call_id {
						s.open_tool = -1
						s.open_call = ''
					}
				} else if s.open_tool >= 0 && s.open_tool < s.transcript.len && s.open_call == ev.call_id {
					s.transcript[s.open_tool].tool = 'question'
					s.transcript[s.open_tool].head = tools.tool_summary('question', ev.text)
					s.transcript[s.open_tool].body = 'failed: ${err.msg()}'
					s.transcript[s.open_tool].status = 'failed'
					s.open_tool = -1
					s.open_call = ''
				} else {
					s.transcript << Block{
						kind:    'tool'
						tool:    'question'
						head:    tools.tool_summary('question', ev.text)
						body:    'failed: ${err.msg()}'
						status:  'failed'
						call_id: ev.call_id
					}
				}
				app.replych <- 'cancel'
				return
			}
			if s.streaming != '' {
				s.transcript << Block{ kind: 'assistant', body: s.streaming }
				s.streaming = ''
			}
			sq_idx := find_tool_row(s.transcript, ev.call_id)
			if sq_idx >= 0 {
				s.transcript[sq_idx].tool = 'question'
				s.transcript[sq_idx].head = tools.tool_summary('question', ev.text)
				s.transcript[sq_idx].body = 'running...'
				s.transcript[sq_idx].status = 'running'
			} else if s.open_tool >= 0 && s.open_tool < s.transcript.len && s.open_call == ev.call_id {
				s.transcript[s.open_tool].tool = 'question'
				s.transcript[s.open_tool].head = tools.tool_summary('question', ev.text)
				s.transcript[s.open_tool].body = 'running...'
				s.transcript[s.open_tool].status = 'running'
			} else {
				s.transcript << Block{
					kind:    'tool'
					tool:    'question'
					head:    tools.tool_summary('question', ev.text)
					body:    'running...'
					status:  'running'
					call_id: ev.call_id
				}
				s.open_tool = s.transcript.len - 1
				s.open_call = ev.call_id
			}
			s.question = st
			s.has_question = true
			s.follow = true
			app.save_current()
			app.active = idx
			app.load_active()
			app.toast('Question in tab ${idx + 1}')
		}
		'status' {
			s.status = ev.text
		}
		'turn_done' {
			if s.streaming != '' {
				s.transcript << Block{ kind: 'assistant', body: s.streaming }
				s.streaming = ''
			}
			close_stale_tools(mut s.transcript)
			s.open_tool = -1
			s.open_call = ''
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
			close_stale_tools(mut s.transcript)
			s.open_tool = -1
			s.open_call = ''
			s.transcript << Block{ kind: 'error', body: ev.text }
			s.busy = false
			s.status = 'error'
			s.follow = true
			s.just_done = true
			persist_session(app.sessions[idx])
		}
		'compact_done' {
			app.compacting = false
			new_hist, before, after := apply_compact_done(s.history, ev.text)
			s.history = new_hist
			if after == before {
				s.status = 'compact finished — nothing to compact (${before} msgs)'
			} else {
				s.transcript << Block{ kind: 'info', body: 'compacted ${before} → ${after} messages' }
				s.status = 'compacted ${before} → ${after} msgs'
			}
			s.follow = true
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
	app.sessions[app.active].question = app.question
	app.sessions[app.active].has_question = app.has_question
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
	// an approved tool resumes as a normal running row (amber off)
	if app.open_tool >= 0 && app.open_tool < app.transcript.len
		&& app.transcript[app.open_tool].status == 'approval' {
		app.transcript[app.open_tool].status = 'running'
	}
	app.status = 'running ${app.pending.tool}...'
	app.sync_live_to_active()
}
