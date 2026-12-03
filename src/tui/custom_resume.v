module tui

import agent
import llm

// open_saved loads a persisted session into a fresh tab, keeping its saved
// id. A live tab with the same id is selected instead of duplicated.
fn (mut app App) open_saved(id string) {
	target := id.trim_space()
	if target == '' {
		app.status = 'usage: /resume <id> (or /resume to pick)'
		app.follow = true
		return
	}
	if app.has_pending {
		app.status = 'answer the pending approval first (y/a/n, arrows+enter)'
		return
	}
	idx := app.sess_idx(target)
	if idx >= 0 {
		app.switch_tab(idx)
		app.status = 'resumed ${target} (already open)'
		return
	}
	mut s := load_session_file(target) or {
		app.status = 'resume: ${err.msg()}'
		app.follow = true
		return
	}
	app.save_current()
	app.bump_sid_past(s.id)
	s.untitled = s.title == 'New Session' && session_empty(s)
	s.busy = false
	s.streaming = ''
	s.status = 'ready'
	s.has_pending = false
	s.just_done = false
	s.open_tool = -1
	s.open_call = ''
	app.sessions << s
	app.active = app.sessions.len - 1
	app.load_active()
	app.persist_active()
	app.status = 'resumed ${target}'
}

// bump_sid_past advances next_sid beyond numeric s<N> ids so resumed tabs
// never collide with future /new ids.
fn (mut app App) bump_sid_past(id string) {
	if !id.starts_with('s') {
		return
	}
	tail := id[1..]
	if tail == '' {
		return
	}
	for ch in tail {
		if ch < `0` || ch > `9` {
			return
		}
	}
	n := tail.int()
	if n >= app.next_sid {
		app.next_sid = n + 1
	}
}

// run_custom_command expands a markdown slash-command template and sends
// it as the user prompt (same worker path as typed messages). The
// expansion is never re-dispatched as a command, so a template starting
// with '/' cannot loop back into itself.
fn (mut app App) run_custom_command(cmd agent.CustomCommand, args string) {
	if app.any_pending() {
		app.status = 'resolve the pending approval first (y/a/n, arrows+enter)'
		return
	}
	if app.busy {
		app.status = 'busy — this tab is already running'
		return
	}
	prompt := agent.expand_command(cmd, args)
	if prompt.trim_space() == '' {
		return
	}
	app.clear_selection()
	if app.active >= 0 && app.active < app.sessions.len && app.sessions[app.active].untitled {
		first := prompt.split('\n')[0].trim_space()
		r := first.runes()
		t := if r.len > 24 { r[..24].string() + '…' } else { first }
		app.sessions[app.active].title = if t == '' { 'New Session' } else { t }
		app.sessions[app.active].untitled = false
	}
	app.transcript << Block{ kind: 'user', body: prompt }
	app.busy = true
	app.status = 'thinking...'
	app.follow = true
	app.sync_live_to_active()
	mut wag := agent.new_agent_for(app.cfg, app.evch, app.replych, app.ag.agent_id,
		app.sessions[app.active].id, 0)
	wag.history = app.ag.history.clone()
	wag.allow_always = app.ag.allow_always.clone()
	if app.has_mcp {
		wag.bind_mcp(app.mcp)
	}
	spawn worker(wag, prompt)
}

// do_compact shrinks the active history: a best-effort one-shot LLM
// summary when a key is configured, honest truncation otherwise.
fn (mut app App) do_compact() {
	if app.busy || app.has_pending {
		app.status = 'tab is busy — wait for the turn to finish'
		return
	}
	hist := app.ag.history.clone()
	if hist.len < agent.compact_threshold {
		app.status = 'nothing to compact (${hist.len} msgs)'
		app.follow = true
		return
	}
	dropped := agent.dropped_for_compact(hist, agent.compact_keep_last)
	mut summary := agent.compaction_stub(dropped.len)
	if app.cfg.effective_api_key() != '' {
		msgs := [llm.Message{ role: 'user', content: agent.build_compact_prompt(dropped) }]
		got := app.ag.client.complete_once(msgs, 20) or { '' }
		if got.trim_space() != '' {
			mut s := got.trim_space()
			if s.len > 2000 {
				s = s[..2000] + '...'
			}
			summary = s
		}
	}
	before := hist.len
	app.flush_stream()
	app.ag.history = agent.compact_messages(hist, summary, agent.compact_keep_last)
	after := app.ag.history.len
	app.transcript << Block{ kind: 'info', body: 'compacted ${before} → ${after} messages' }
	app.sync_live_to_active()
	app.persist_active()
	app.status = 'compacted ${before} → ${after} msgs'
	app.follow = true
}
