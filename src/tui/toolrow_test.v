module tui

import agent

fn test_tool_row_icon_per_tool() {
	assert tool_row_icon('read', 'ok') == '→'
	assert tool_row_icon('glob', 'ok') == '✱'
	assert tool_row_icon('grep', 'failed') == '✱'
	assert tool_row_icon('webfetch', 'ok') == '%'
	assert tool_row_icon('edit', 'ok') == '←'
	assert tool_row_icon('edit', 'failed') == '←'
	assert tool_row_icon('write', 'running') == ''
	assert tool_row_icon('write', 'ok') == ''
	assert tool_row_icon('write', 'failed') == '←'
	assert tool_row_icon('question', 'running') == ''
	assert tool_row_icon('question', 'answered') == ''
	assert tool_row_icon('question', 'cancelled') == '→'
	assert tool_row_icon('todowrite', 'running') == ''
	assert tool_row_icon('todowrite', 'ok') == ''
	assert tool_row_icon('todowrite', 'failed') == '⚙'
	assert tool_row_icon('subagent', 'running') == ''
	assert tool_row_icon('subagent', 'ok') == '✓'
	assert tool_row_icon('subagent', 'failed') == '│'
	assert tool_row_icon('bash', 'ok') == ''
	assert tool_row_icon('weird', 'ok') == '✓'
	assert tool_row_icon('weird', 'failed') == '✕'
	assert tool_row_icon('weird', 'denied') == '○'
}

fn test_tool_row_color_states() {
	// completed rows are muted (opencode parity); color marks states
	assert tool_row_color('read', 'ok') == c_dim
	assert tool_row_color('bash', 'ok') == c_bright
	assert tool_row_color('read', 'running') == c_dim
	assert tool_row_color('read', 'approval') == c_tool
	assert tool_row_color('read', 'failed') == c_err
	assert tool_row_color('read', 'denied') == c_dim
	assert tool_row_color('read', 'cancelled') == c_dim
}

fn test_tool_row_text_block_headers() {
	assert tool_row_text(Block{ kind: 'tool', tool: 'read', head: 'Read src/a.v', status: 'ok' }) == 'Read src/a.v'
	assert tool_row_text(Block{ kind: 'tool', tool: 'write', head: 'Write src/a.v', status: 'ok' }) == '# Wrote src/a.v'
	assert tool_row_text(Block{ kind: 'tool', tool: 'write', head: 'Write src/a.v', status: 'running' }) == 'Write src/a.v'
	assert tool_row_text(Block{ kind: 'tool', tool: 'question', head: 'Asked 1 question', status: 'answered' }) == '# Questions'
	assert tool_row_text(Block{ kind: 'tool', tool: 'question', head: 'Asked 1 question', status: 'cancelled' }) == 'Asked 1 question'
	assert tool_row_text(Block{ kind: 'tool', tool: 'todowrite', head: 'Updating todos…', status: 'ok' }) == '# Todos'
	assert tool_row_text(Block{ kind: 'tool', tool: 'todowrite', head: 'Updating todos…', status: 'failed' }) == 'Todo update failed'
	legacy := Block{ kind: 'tool', head: 'read({"path":"x"})' }
	assert tool_row_text(legacy) == 'read({"path":"x"})'
}

fn test_group_summary_order_and_plural() {
	r := Block{ kind: 'tool', tool: 'read', status: 'ok' }
	b := Block{ kind: 'tool', tool: 'bash', status: 'ok' }
	e := Block{ kind: 'tool', tool: 'edit', status: 'ok' }
	w := Block{ kind: 'tool', tool: 'write', status: 'ok' }
	q := Block{ kind: 'tool', tool: 'question', status: 'answered' }
	assert group_summary([r]) == '1 read'
	assert group_summary([r, r]) == '2 reads'
	assert group_summary([b, b, b, e, r]) == '3 commands, 1 edit, 1 read'
	assert group_summary([b, q]) == '1 command, 1 tool'
	// write counts as edit (opencode parity)
	assert group_summary([w, e]) == '2 edits'
	// active members are skipped
	run := Block{ kind: 'tool', tool: 'read', status: 'running' }
	assert group_summary([run, r]) == '1 read'
	assert group_summary([run]) == ''
	assert group_title([run]) == run.head
	assert group_is_active([run, r]) == true
	assert group_is_active([r]) == false
}

fn test_is_group_member_legacy() {
	assert is_group_member(Block{ kind: 'tool', tool: 'read' }) == true
	assert is_group_member(Block{ kind: 'tool', head: 'x' }) == false
	assert is_group_member(Block{ kind: 'assistant', body: 'x' }) == false
}

fn test_tool_event_flow_opencode_row() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	app.apply(agent.UiEvent{
		kind:    'tool_announce'
		tool:    'read'
		text:    '{"path":"src/a.v"}'
		call_id: 'c1'
	})
	assert app.transcript.len == 1
	assert app.transcript[0].tool == 'read'
	assert app.transcript[0].head == 'Read src/a.v'
	assert app.transcript[0].status == 'running'
	assert app.open_tool == 0
	app.apply(agent.UiEvent{
		kind:    'tool_args'
		tool:    'read'
		text:    '{"path":"src/a.v","offset":1}'
		call_id: 'c1'
	})
	assert app.transcript[0].head == 'Read src/a.v:1-'
	app.apply(agent.UiEvent{
		kind:    'tool_result'
		tool:    'read'
		text:    'line1'
		detail:  'ok'
		call_id: 'c1'
	})
	// body holds output only (no `detail:` prefix); status drives icon/color
	assert app.transcript[0].body == 'line1'
	assert app.transcript[0].status == 'ok'
	assert app.open_tool == -1
	assert tool_row_text(app.transcript[0]) == 'Read src/a.v:1-'
	assert tool_row_icon('read', 'ok') == '→'
}

fn test_tool_event_flow_failed_no_suffix() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	app.apply(agent.UiEvent{
		kind:    'tool_announce'
		tool:    'bash'
		text:    '{"command":"exit 1"}'
		call_id: 'c2'
	})
	assert app.transcript[0].head == '$ exit 1'
	app.apply(agent.UiEvent{
		kind:    'tool_result'
		tool:    'bash'
		text:    'boom'
		detail:  'failed'
		call_id: 'c2'
	})
	assert app.transcript[0].status == 'failed'
	// failure reads via red color + expandable body, no text suffix
	assert tool_row_text(app.transcript[0]) == '$ exit 1'
	assert tool_row_color('bash', 'failed') == c_err
}

fn test_approval_marks_row_amber() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	app.apply(agent.UiEvent{
		kind:    'tool_announce'
		tool:    'bash'
		text:    '{"command":"rm -rf /tmp/x"}'
		call_id: 'c3'
	})
	app.apply(agent.UiEvent{
		kind:    'approval_request'
		tool:    'bash'
		detail:  'd'
		call_id: 'c3'
	})
	assert app.transcript[0].status == 'approval'
	assert tool_row_color('bash', 'approval') == c_tool
}

fn test_question_announce_plus_request_single_row() {
	qargs := '{"questions":[{"header":"Drink","question":"Tea or coffee?","options":[{"label":"Tea","description":"hot"}]}]}'
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	// real agent flow: announce (truncated preview) -> args -> request (full)
	app.apply(agent.UiEvent{
		kind:    'tool_announce'
		tool:    'question'
		text:    qargs
		call_id: 'q9'
	})
	assert app.transcript.len == 1
	app.apply(agent.UiEvent{
		kind:    'tool_args'
		tool:    'question'
		text:    qargs
		call_id: 'q9'
	})
	assert app.transcript.len == 1
	app.apply(agent.UiEvent{
		kind:    'question_request'
		tool:    'question'
		text:    qargs
		call_id: 'q9'
	})
	// must reuse the announce row, not orphan a forever-running ghost
	assert app.transcript.len == 1
	assert app.transcript[0].tool == 'question'
	assert app.transcript[0].head == 'Asked 1 question'
	assert app.transcript[0].status == 'running'
	assert app.has_question == true
}

fn test_question_pending_row() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	app.apply(agent.UiEvent{
		kind:    'question_request'
		tool:    'question'
		text:    '{"questions":[{"header":"Drink","question":"Tea or coffee?","options":[{"label":"Tea","description":"hot"}]}]}'
		call_id: 'q1'
	})
	assert app.has_question == true
	// pending transcript row joins the activity group like opencode
	assert app.transcript.len == 1
	assert app.transcript[0].tool == 'question'
	assert app.transcript[0].head == 'Asked 1 question'
	assert app.transcript[0].status == 'running'
	// answering fills the row; render shows the BlockTool header
	app.apply(agent.UiEvent{
		kind:    'tool_result'
		tool:    'question'
		text:    'Tea'
		detail:  'answered'
		call_id: 'q1'
	})
	assert app.transcript[0].status == 'answered'
	assert tool_row_text(app.transcript[0]) == '# Questions'
}

fn test_nested_subagent_rows_both_close() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 16}
		replych: chan string{cap: 16}
	}
	// parent announces subagent, then the child announces its own read;
	// rows interleave on the same channel (shared evch in run_subagent_tool).
	app.apply(agent.UiEvent{
		kind:    'tool_announce'
		tool:    'subagent'
		text:    '{"agent":"explore","prompt":"review"}'
		call_id: 'p1'
	})
	app.apply(agent.UiEvent{
		kind:    'tool_announce'
		tool:    'read'
		text:    '{"path":"src/a.v"}'
		call_id: 'c1'
	})
	assert app.transcript.len == 2
	// child result must close the CHILD row, not the parent's open slot
	app.apply(agent.UiEvent{
		kind:    'tool_result'
		tool:    'read'
		text:    'line1'
		detail:  'ok'
		call_id: 'c1'
	})
	assert app.transcript[0].status == 'running'
	assert app.transcript[1].status == 'ok'
	// parent result closes the parent row via its own call id
	app.apply(agent.UiEvent{
		kind:    'tool_result'
		tool:    'subagent'
		text:    'done'
		detail:  'ok'
		call_id: 'p1'
	})
	assert app.transcript[0].status == 'ok'
	assert app.transcript[1].status == 'ok'
	assert app.open_tool == -1
	assert app.open_call == ''
	assert group_is_active(app.transcript) == false
}

fn test_turn_done_closes_orphaned_rows() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	app.sessions = [Session{}]
	app.active = 0
	app.apply(agent.UiEvent{
		kind:    'tool_announce'
		tool:    'bash'
		text:    '{"command":"sleep 99"}'
		call_id: 'lost'
	})
	// missed tool_result (worker died): turn_done must not leave a spinner
	app.apply(agent.UiEvent{ kind: 'turn_done', text: 'done' })
	assert app.open_tool == -1
	assert group_is_active(app.transcript) == false
	assert app.busy == false
	assert app.status == 'ready'
}

fn test_late_id_adopt_no_orphan() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	// announce fired before the wire id arrived: empty call_id + empty args
	// gives the pending-verb head (`Reading file…`).
	app.apply(agent.UiEvent{
		kind:    'tool_announce'
		tool:    'read'
		text:    ''
		call_id: ''
	})
	assert app.transcript.len == 1
	assert app.transcript[0].head == 'Reading file…'
	assert app.transcript[0].status == 'running'
	// tool_args with the real id must claim that orphan, not strand it.
	app.apply(agent.UiEvent{
		kind:    'tool_args'
		tool:    'read'
		text:    '{"path":"src/a.v"}'
		call_id: 'real-1'
	})
	assert app.transcript.len == 1
	assert app.transcript[0].call_id == 'real-1'
	assert app.transcript[0].head == 'Read src/a.v'
	// result closes the adopted row: no spinner survives.
	app.apply(agent.UiEvent{
		kind:    'tool_result'
		tool:    'read'
		text:    'ok'
		detail:  'ok'
		call_id: 'real-1'
	})
	assert app.transcript[0].status == 'ok'
	assert group_is_active(app.transcript) == false
	assert app.open_tool == -1
}

fn test_child_args_without_announce_creates_row() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	// subagent children emit no announce (stream callbacks are no-ops):
	// the first event the TUI sees is tool_args.
	app.apply(agent.UiEvent{
		kind:    'tool_args'
		tool:    'read'
		text:    '{"path":"src/b.v"}'
		call_id: 'child-1'
	})
	assert app.transcript.len == 1
	assert app.transcript[0].head == 'Read src/b.v'
	assert app.transcript[0].status == 'running'
	app.apply(agent.UiEvent{
		kind:    'tool_result'
		tool:    'read'
		text:    'body'
		detail:  'ok'
		call_id: 'child-1'
	})
	assert app.transcript[0].status == 'ok'
	assert group_is_active(app.transcript) == false
}

fn test_id_mismatch_fallback_heals_pending_rows() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	// announce id differs from args/result ids (provider re-issued ids
	// mid-stream): rows would orphan on id match alone.
	app.apply(agent.UiEvent{
		kind:    'tool_announce'
		tool:    'read'
		text:    ''
		call_id: 'ann-1'
	})
	app.apply(agent.UiEvent{
		kind:    'tool_announce'
		tool:    'grep'
		text:    ''
		call_id: 'ann-2'
	})
	assert app.transcript.len == 2
	// args with different ids claim the pending-verb orphans by tool
	app.apply(agent.UiEvent{
		kind:    'tool_args'
		tool:    'read'
		text:    '{"path":"src/a.v"}'
		call_id: 'args-1'
	})
	app.apply(agent.UiEvent{
		kind:    'tool_args'
		tool:    'grep'
		text:    '{"pattern":"foo"}'
		call_id: 'args-2'
	})
	assert app.transcript.len == 2
	assert app.transcript[0].head == 'Read src/a.v'
	assert app.transcript[1].head.contains('foo')
	// results with yet other ids still close by tool fallback
	app.apply(agent.UiEvent{
		kind:    'tool_result'
		tool:    'read'
		text:    'r'
		detail:  'ok'
		call_id: 'res-1'
	})
	app.apply(agent.UiEvent{
		kind:    'tool_result'
		tool:    'grep'
		text:    'g'
		detail:  'ok'
		call_id: 'res-2'
	})
	assert app.transcript[0].status == 'ok'
	assert app.transcript[1].status == 'ok'
	assert group_is_active(app.transcript) == false
}

fn test_four_parallel_greps_all_close() {
	// exact shape of the stuck turn from the bug report: one assistant
	// step announces 4 parallel greps (pending heads), then the worker
	// runs them sequentially args/result per call, same ids throughout.
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 32}
		replych: chan string{cap: 32}
	}
	ids := ['g1', 'g2', 'g3', 'g4']
	pats := ['chat_url', 'effective_api_key', 'policy_for_arg', 'load_dotenv']
	for i in 0 .. 4 {
		app.apply(agent.UiEvent{
			kind:    'tool_announce'
			tool:    'grep'
			text:    ''
			call_id: ids[i]
		})
	}
	assert app.transcript.len == 4
	for b in app.transcript {
		assert b.head == 'Searching content…'
		assert b.status == 'running'
	}
	// worker: args then result per call, in order
	for i in 0 .. 4 {
		app.apply(agent.UiEvent{
			kind:    'tool_args'
			tool:    'grep'
			text:    '{"path":"src","pattern":"${pats[i]}"}'
			call_id: ids[i]
		})
		assert app.transcript[i].head.contains(pats[i])
		app.apply(agent.UiEvent{
			kind:    'tool_result'
			tool:    'grep'
			text:    'hit-${i}'
			detail:  'ok'
			call_id: ids[i]
		})
		assert app.transcript[i].status == 'ok'
	}
	assert group_is_active(app.transcript) == false
	assert group_title(app.transcript) == '4 tools'
}
