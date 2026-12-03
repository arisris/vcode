module tui

import llm
import os

fn with_sessions_dir(f fn (string)) {
	dir := os.join_path(os.vtmp_dir(), 'vcode_sess_test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic('mkdir: ${err}') }
	os.setenv('VCODE_SESSIONS_DIR', dir, true)
	os.setenv('VCODE_NO_PERSIST', '', true)
	os.setenv('VCODE_SESSIONS_FORCE_PERSIST', '1', true)
	f(dir)
	os.setenv('VCODE_SESSIONS_FORCE_PERSIST', '', true)
	os.setenv('VCODE_SESSIONS_DIR', '', true)
	os.rmdir_all(dir) or {}
}

fn test_persist_round_trip() {
	with_sessions_dir(fn (_ string) {
		s := Session{
			id:         's7'
			title:      'work'
			model:      'gpt-4o-mini'
			agent:      'build'
			transcript: [Block{ kind: 'user', body: 'hi' }]
			history:    [llm.Message{ role: 'user', content: 'hi' }]
		}
		persist_session(s)
		assert os.is_file(session_path('s7'))
		back := load_session_file('s7')!
		assert back.title == 'work'
		assert back.model == 'gpt-4o-mini'
		assert back.transcript.len == 1 && back.transcript[0].body == 'hi'
		assert back.history.len == 1 && back.history[0].content == 'hi'
		assert back.id == 's7'
	})
}

fn test_persist_rejects_unsafe_id() {
	with_sessions_dir(fn (dir string) {
		persist_session(Session{ id: '../evil', title: 'x', model: 'm' })
		assert os.ls(dir) or { [] }.len == 0
		if _ := load_session_file('../evil') {
			assert false, 'unsafe id must error'
		}
		if _ := load_session_file('ghost') {
			assert false, 'missing file must error'
		}
	})
}

fn test_persist_no_persist_env_skips() {
	with_sessions_dir(fn (_ string) {
		os.setenv('VCODE_NO_PERSIST', '1', true)
		persist_session(Session{ id: 's9', title: 'x', model: 'm' })
		assert !os.is_file(session_path('s9'))
		os.setenv('VCODE_NO_PERSIST', '', true)
	})
}

fn test_list_saved_sessions() {
	with_sessions_dir(fn (_ string) {
		persist_session(Session{ id: 's1', title: 'a', model: 'm', agent: 'build' })
		persist_session(Session{ id: 's2', title: 'b', model: 'm', agent: 'plan' })
		// corrupt file never breaks the listing
		os.write_file(os.join_path(sessions_dir(), 'bad.json'), '{oops') or {}
		metas := list_saved_sessions()
		assert metas.len == 2
		assert metas[0].id == 's2' && metas[1].id == 's1'
		assert metas[0].title == 'b' && metas[1].agent == 'build'
	})
}

fn test_resume_lines_format() {
	ms := [SavedMeta{ id: 's3', title: 'fix bug', model: 'm', agent: 'build', msgs: 12 }]
	lines := resume_lines(ms)
	assert lines.len == 1
	assert lines[0].contains('s3') && lines[0].contains('fix bug') && lines[0].contains('12 msgs')
	assert resume_lines([]) == ['no saved sessions yet']
}
