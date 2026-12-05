module tui

import agent
import llm
import os

fn with_iso_dir(f fn (string)) {
	dir := os.join_path(os.vtmp_dir(), 'vcode_cmd_test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic('mkdir: ${err}') }
	old := os.getwd()
	os.chdir(dir) or { panic('chdir: ${err}') }
	os.setenv('VCODE_SESSIONS_DIR', os.join_path(dir, 'sessions'), true)
	os.setenv('VCODE_NO_PERSIST', '', true)
	os.setenv('VCODE_SESSIONS_FORCE_PERSIST', '1', true)
	f(dir)
	os.setenv('VCODE_SESSIONS_FORCE_PERSIST', '', true)
	os.setenv('VCODE_SESSIONS_DIR', '', true)
	os.chdir(old) or {}
	os.rmdir_all(dir) or {}
}

fn mk_app() &App {
	mut app := &App{}
	app.sessions = [Session{ id: 's1', title: 'New Session', model: 'm', agent: 'build' }]
	app.active = 0
	app.next_sid = 2
	return app
}

fn test_resume_loads_into_new_tab() {
	with_iso_dir(fn (_ string) {
		persist_session(Session{
			id:         's9'
			title:      'saved work'
			model:      'gpt-4o-mini'
			agent:      'plan'
			transcript: [Block{ kind: 'user', body: 'hello' }]
			history:    [llm.Message{ role: 'user', content: 'hello' }]
		})
		mut app := mk_app()
		app.run_command('/resume s9')
		assert app.sessions.len == 2
		assert app.active == 1
		assert app.sessions[1].title == 'saved work'
		assert app.ag.history.len == 1
		assert app.ag.agent_id == 'plan'
		assert app.status == 'resumed s9'
		// second resume of the same id just switches to the open tab
		app.run_command('/resume s9')
		assert app.sessions.len == 2
		assert app.status == 'resumed s9 (already open)'
	})
}

fn test_resume_unknown_id_status() {
	with_iso_dir(fn (_ string) {
		mut app := mk_app()
		app.run_command('/resume ghost')
		assert app.sessions.len == 1
		assert app.status.contains('ghost')
	})
}

fn test_resume_picker_lists_saved() {
	with_iso_dir(fn (_ string) {
		persist_session(Session{ id: 's3', title: 'fix', model: 'm', agent: 'build' })
		mut app := mk_app()
		app.run_command('/resume')
		assert app.has_modal == true
		assert app.modal.tag == 'resume'
		assert app.modal.lines.len == 1
		assert app.modal.lines[0].contains('s3')
		// enter loads the selected entry
		app.apply_modal()
		assert app.has_modal == false
		assert app.sessions.len == 2
		assert app.status == 'resumed s3'
	})
}

fn test_bump_sid_past_numeric() {
	mut app := mk_app()
	app.bump_sid_past('s9')
	assert app.next_sid == 10
	app.bump_sid_past('s2')
	assert app.next_sid == 10
	app.bump_sid_past('chat-1')
	assert app.next_sid == 10
}

fn test_do_compact_small_noop() {
	mut app := mk_app()
	app.ag.history = [llm.Message{ role: 'user', content: 'hi' }]
	app.do_compact()
	assert app.ag.history.len == 1
	assert app.status.contains('nothing to compact')
}

fn test_do_compact_offline_truncates() {
	with_iso_dir(fn (_ string) {
		mut app := mk_app()
		app.evch = chan agent.UiEvent{cap: 8}
		mut h := [llm.Message{ role: 'system', content: 'sys' }]
		for i in 0 .. 8 {
			h << llm.Message{ role: 'user', content: 'q${i}' }
			h << llm.Message{ role: 'assistant', content: 'a${i}' }
		}
		app.ag.history = h
		// no API key configured: offline truncation path (no network)
		assert app.cfg.effective_api_key() == ''
		app.do_compact()
		// async: summary arrives via event, input stays responsive
		assert app.compacting == true
		assert app.status == 'compacting...'
		ev := <-app.evch
		assert ev.kind == 'compact_done'
		app.apply(ev)
		assert app.compacting == false
		assert app.ag.history.len == agent.compact_keep_last + 2
		assert app.ag.history[0].content == 'sys'
		assert app.ag.history[1].content.contains('older messages dropped')
		assert app.transcript.last().body.contains('compacted 17 → 12')
	})
}

fn test_custom_command_dispatch() {
	with_iso_dir(fn (_ string) {
		os.mkdir_all('commands') or { panic(err.msg()) }
		os.write_file('commands/greet.md', 'Say hi to {{args}}') or { panic(err.msg()) }
		mut app := mk_app()
		app.evch = chan agent.UiEvent{cap: 512}
		app.replych = chan string{cap: 8}
		app.run_command('/greet bob')
		assert app.busy == true
		assert app.transcript.len == 1
		assert app.transcript[0].body == 'Say hi to bob'
	})
}

fn test_unknown_command_still_errors() {
	mut app := mk_app()
	app.run_command('/definitelynotacommand')
	assert app.transcript.len == 1
	assert app.transcript[0].kind == 'error'
}
