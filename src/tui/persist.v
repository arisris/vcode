module tui

import json2
import os

// sessions_dir is where session files live: ~/.local/share/vcode/sessions
// by default, $VCODE_SESSIONS_DIR when set (tests use this to isolate).
pub fn sessions_dir() string {
	if v := os.getenv_opt('VCODE_SESSIONS_DIR') {
		if v.trim_space() != '' {
			return v
		}
	}
	return os.join_path(os.home_dir(), '.local', 'share', 'vcode', 'sessions')
}

// safe_session_id keeps session ids filesystem-safe (alnum, `-`, `_`).
fn safe_session_id(id string) bool {
	if id == '' {
		return false
	}
	for ch in id {
		ok := (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || (ch >= `0` && ch <= `9`)
		if !ok && ch != `-` && ch != `_` {
			return false
		}
	}
	return true
}

// session_path maps a session id to its JSON file.
pub fn session_path(id string) string {
	return os.join_path(sessions_dir(), id + '.json')
}

// persist_session saves transcript + history + tab metadata best-effort.
// It never fails the caller: persistence is a convenience, not a promise.
// Set VCODE_NO_PERSIST=1 to skip. Test builds skip silently unless
// VCODE_SESSIONS_FORCE_PERSIST=1, so the repo suite never litters HOME.
pub fn persist_session(s Session) {
	$if test {
		if os.getenv('VCODE_SESSIONS_FORCE_PERSIST') == '' {
			return
		}
	}
	if os.getenv('VCODE_NO_PERSIST') == '1' {
		return
	}
	if !safe_session_id(s.id) {
		return
	}
	dir := sessions_dir()
	if !os.is_dir(dir) {
		os.mkdir_all(dir) or { return }
	}
	os.write_file(session_path(s.id), json2.encode(s)) or { return }
}

// load_session_file reads one saved session back. Errors when the id is
// unsafe, the file is missing, or the JSON does not decode.
pub fn load_session_file(id string) !Session {
	if !safe_session_id(id) {
		return error('unsafe session id `${id}`')
	}
	data := os.read_file(session_path(id)) or { return error('no saved session `${id}`') }
	return json2.decode[Session](data)
}

// SavedMeta is one row of the /resume picker.
pub struct SavedMeta {
pub:
	id    string
	title string
	model string
	agent string
	msgs  int
}

// list_saved_sessions enumerates saved sessions, newest file first.
// Corrupt files are skipped, never fatal.
pub fn list_saved_sessions() []SavedMeta {
	dir := sessions_dir()
	entries := os.ls(dir) or { return [] }
	mut metas := []SavedMeta{}
	for f in entries {
		if !f.ends_with('.json') {
			continue
		}
		id := f[..f.len - 5]
		if !safe_session_id(id) {
			continue
		}
		s := load_session_file(id) or { continue }
		metas << SavedMeta{
			id:    s.id
			title: s.title
			model: s.model
			agent: s.agent
			msgs:  s.history.len
		}
	}
	metas.sort_with_compare(fn (a &SavedMeta, b &SavedMeta) int {
		if a.id < b.id {
			return 1
		}
		if a.id > b.id {
			return -1
		}
		return 0
	})
	return metas
}

// resume_lines renders /resume picker rows (index-aligned with metas).
pub fn resume_lines(metas []SavedMeta) []string {
	if metas.len == 0 {
		return ['no saved sessions yet']
	}
	mut out := []string{}
	for i, m in metas {
		title := if m.title == '' { '(untitled)' } else { m.title }
		out << '${i + 1}. ${m.id} ${title} [${m.agent}] (${m.msgs} msgs)'
	}
	return out
}

// persist_active saves the active tab (call after sync_live_to_active).
fn (app &App) persist_active() {
	if app.active < 0 || app.active >= app.sessions.len {
		return
	}
	persist_session(app.sessions[app.active])
}
