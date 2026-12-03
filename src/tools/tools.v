module tools

import json2
import llm
import net.http
import os
import time

pub struct ToolResult {
pub:
	output   string
	is_error bool
}

pub enum Decision {
	allow
	ask
	deny
}

// decide maps a configured policy string to a Decision.
pub fn decide(policy string) Decision {
	return match policy.to_lower() {
		'allow', 'yes', 'always' { .allow }
		'deny', 'no', 'never' { .deny }
		else { .ask }
	}
}

// definitions returns the tool schemas sent to the model.
pub fn definitions() []llm.ToolDef {
	return definitions_for(false, [])
}

// definitions_for builds schemas for an agent run. allowed lists the file/shell
// tools the agent may use (empty = all); include_subagent adds the `subagent`
// tool for primaries to delegate to explore/general.
pub fn definitions_for(include_subagent bool, allowed []string) []llm.ToolDef {
	base := [
		llm.ToolDef{
			name:        'read'
			description: 'Read a file. Optional offset/limit paginate long files. Output is capped.'
			parameters:  '{"type":"object","properties":{"path":{"type":"string","description":"File path"},"offset":{"type":"integer","description":"First line (1-based)"},"limit":{"type":"integer","description":"Max lines"}},"required":["path"]}'
		},
		llm.ToolDef{
			name:        'write'
			description: 'Create or overwrite a file with the given content. Parent directories are created.'
			parameters:  '{"type":"object","properties":{"path":{"type":"string","description":"File path"},"content":{"type":"string","description":"Full file content"}},"required":["path","content"]}'
		},
		llm.ToolDef{
			name:        'edit'
			description: 'Replace exact text old_string with new_string in a file. old_string must match exactly once (set replace_all true to replace every occurrence).'
			parameters:  '{"type":"object","properties":{"path":{"type":"string"},"old_string":{"type":"string"},"new_string":{"type":"string"},"replace_all":{"type":"boolean"}},"required":["path","old_string","new_string"]}'
		},
		llm.ToolDef{
			name:        'bash'
			description: 'Run a shell command via sh -c in the project directory. Returns combined output and exit code.'
			parameters:  '{"type":"object","properties":{"command":{"type":"string","description":"Shell command"}},"required":["command"]}'
		},
		llm.ToolDef{
			name:        'glob'
			description: 'Find files matching a glob pattern (e.g. "src/**/*.v").'
			parameters:  '{"type":"object","properties":{"pattern":{"type":"string"}},"required":["pattern"]}'
		},
		llm.ToolDef{
			name:        'grep'
			description: 'Literal substring search across files. Searches path (file or dir, default ".") recursively for text files containing pattern.'
			parameters:  '{"type":"object","properties":{"pattern":{"type":"string"},"path":{"type":"string"}},"required":["pattern"]}'
		},
		llm.ToolDef{
			name:        'list'
			description: 'List a directory (default "."). Directories get a trailing slash.'
			parameters:  '{"type":"object","properties":{"path":{"type":"string"}},"required":[]}'
		},
		llm.ToolDef{
			name:        'webfetch'
			description: 'GET a http(s) URL and return its body as text (HTML included). Output is capped; set timeout_s (default 20, max 120).'
			parameters:  '{"type":"object","properties":{"url":{"type":"string","description":"http(s) URL to fetch"},"timeout_s":{"type":"integer","description":"Request timeout in seconds"},"max_chars":{"type":"integer","description":"Max body chars to return"}},"required":["url"]}'
		},
		llm.ToolDef{
			name:        'todowrite'
			description: 'Replace the session task list. Each item: {"content":"...","status":"pending|in_progress|completed"}. Use it to track multi-step work.'
			parameters:  '{"type":"object","properties":{"todos":{"type":"array","items":{"type":"object","properties":{"content":{"type":"string"},"status":{"type":"string"}},"required":["content"]}}}},"required":["todos"]}'
		},
		llm.ToolDef{
			name:        'todoread'
			description: 'Show the current session task list (set via todowrite).'
			parameters:  '{"type":"object","properties":{},"required":[]}'
		},
		llm.ToolDef{
			name:        'question'
			description: 'Ask the user for clarification. The questions are returned to you as the tool result — present them to the user verbatim in your next message and wait for answers.'
			parameters:  '{"type":"object","properties":{"question":{"type":"string","description":"Single question"},"questions":{"type":"array","items":{"type":"object","properties":{"question":{"type":"string"},"header":{"type":"string"}},"required":["question"]},"description":"Several questions"}},"required":[]}'
		},
		llm.ToolDef{
			name:        'diagnose'
			description: 'Cheap diagnostics: run `v vet` (default; `check` is an alias) or `v test` on target (file or dir, default "."). Returns capped output and exit code.'
			parameters:  '{"type":"object","properties":{"target":{"type":"string","description":"File or directory to check"},"kind":{"type":"string","description":"vet|check|test"}},"required":[]}'
		},
	]
	mut out := []llm.ToolDef{}
	for t in base {
		if allowed.len == 0 || t.name in allowed {
			out << t
		}
	}
	if include_subagent {
		out << llm.ToolDef{
			name:        'subagent'
			description: 'Delegate to a subagent (explore: read-only search; general: multi-step work). Runs to completion and returns its summary. Subagents cannot launch further subagents.'
			parameters:  '{"type":"object","properties":{"agent":{"type":"string","description":"Subagent id: explore or general"},"prompt":{"type":"string","description":"Task for the subagent"}},"required":["agent","prompt"]}'
		}
	}
	return out
}

// allows reports whether a file/shell tool is visible to an allow-listed agent.
pub fn allows(allowed []string, name string) bool {
	if name == 'subagent' {
		return false
	}
	if allowed.len == 0 {
		return true
	}
	return name in allowed
}

const max_output = 12000

fn cap_output(s string) string {
	if s.len <= max_output {
		return s
	}
	return s[..max_output] + '\n... [truncated ${s.len - max_output} chars]'
}

// args_map parses the tool arguments JSON object tolerantly.
fn args_map(args_json string) map[string]json2.Any {
	obj := json2.decode[json2.Any](args_json) or { return {} }
	match obj {
		map[string]json2.Any {
			return obj
		}
		else {
			return {}
		}
	}
}

pub fn arg_str(args_json string, key string) string {
	m := args_map(args_json)
	v := m[key] or { return '' }
	return v.str()
}

pub fn arg_int(args_json string, key string, fallback int) int {
	m := args_map(args_json)
	v := m[key] or { return fallback }
	match v {
		int {
			return v
		}
		i64 {
			return int(v)
		}
		f64 {
			return int(v)
		}
		string {
			return v.int()
		}
		else {
			return fallback
		}
	}
}

pub fn arg_bool(args_json string, key string) bool {
	m := args_map(args_json)
	v := m[key] or { return false }
	return v.bool()
}

// execute runs a tool by name with JSON arguments.
pub fn execute(name string, args_json string) ToolResult {
	return match name {
		'read' { tool_read(args_json) }
		'write' { tool_write(args_json) }
		'edit' { tool_edit(args_json) }
		'bash' { tool_bash(args_json) }
		'glob' { tool_glob(args_json) }
		'grep' { tool_grep(args_json) }
		'list' { tool_list(args_json) }
		'webfetch' { tool_webfetch(args_json) }
		'todowrite' { tool_todowrite(args_json) }
		'todoread' { tool_todoread(args_json) }
		'question' { tool_question(args_json) }
		'diagnose' { tool_diagnose(args_json) }
		else {
			ToolResult{
				output:   'unknown tool: ${name}'
				is_error: true
			}
		}
	}
}

// rule_arg returns the canonical free-form argument used for permission
// rule matching (see config.policy_for_arg): commands for bash, paths for
// file tools, urls for webfetch, targets for diagnose, '' otherwise
// (policy-only tools such as todowrite/todoread/question).
pub fn rule_arg(name string, args_json string) string {
	return match name {
		'bash' { arg_str(args_json, 'command') }
		'read', 'write', 'edit', 'list' { arg_str(args_json, 'path') }
		'glob' { arg_str(args_json, 'pattern') }
		'grep' { arg_str(args_json, 'pattern') }
		'webfetch' { arg_str(args_json, 'url') }
		'diagnose' {
			t := arg_str(args_json, 'target')
			if t == '' { '.' } else { t }
		}
		else { '' }
	}
}

fn tool_read(args_json string) ToolResult {
	path := arg_str(args_json, 'path')
	if path == '' {
		return ToolResult{ output: 'read: missing path', is_error: true }
	}
	data := os.read_file(path) or {
		return ToolResult{ output: 'read: ${err.msg()}', is_error: true }
	}
	offset := arg_int(args_json, 'offset', 1)
	limit := arg_int(args_json, 'limit', 2000)
	lines := data.split_into_lines()
	mut out := []string{}
	start := if offset < 1 { 1 } else { offset }
	end := if limit <= 0 { lines.len } else { start + limit - 1 }
	for i := start - 1; i < lines.len && i < end; i++ {
		out << '${i + 1}: ${lines[i]}'
	}
	if start > lines.len {
		return ToolResult{ output: 'file has ${lines.len} lines; offset ${start} out of range' }
	}
	mut s := out.join('\n')
	if end < lines.len {
		s += '\n... [${lines.len - end} more lines]'
	}
	return ToolResult{ output: cap_output(s) }
}

fn tool_write(args_json string) ToolResult {
	path := arg_str(args_json, 'path')
	content := arg_str(args_json, 'content')
	// arg_str returns '' for missing AND empty content; disambiguate via map presence
	m := args_map(args_json)
	if path == '' {
		return ToolResult{ output: 'write: missing path', is_error: true }
	}
	if 'content' !in m {
		return ToolResult{ output: 'write: missing content', is_error: true }
	}
	dir := os.dir(path)
	if dir != '' && dir != '.' && !os.is_dir(dir) {
		os.mkdir_all(dir) or {
			return ToolResult{ output: 'write: ${err.msg()}', is_error: true }
		}
	}
	os.write_file(path, content) or {
		return ToolResult{ output: 'write: ${err.msg()}', is_error: true }
	}
	return ToolResult{ output: 'wrote ${content.len} bytes to ${path}' }
}

fn tool_edit(args_json string) ToolResult {
	path := arg_str(args_json, 'path')
	old_s := arg_str(args_json, 'old_string')
	new_s := arg_str(args_json, 'new_string')
	replace_all := arg_bool(args_json, 'replace_all')
	m := args_map(args_json)
	if path == '' || 'old_string' !in m || 'new_string' !in m {
		return ToolResult{ output: 'edit: need path, old_string, new_string', is_error: true }
	}
	data := os.read_file(path) or {
		return ToolResult{ output: 'edit: ${err.msg()}', is_error: true }
	}
	if old_s == '' {
		return ToolResult{ output: 'edit: old_string is empty', is_error: true }
	}
	count := data.count(old_s)
	if count == 0 {
		return ToolResult{ output: 'edit: old_string not found in ${path}', is_error: true }
	}
	if count > 1 && !replace_all {
		return ToolResult{ output: 'edit: old_string matches ${count} times; set replace_all or narrow it', is_error: true }
	}
	updated := if replace_all {
		data.replace(old_s, new_s)
	} else {
		data.replace_once(old_s, new_s)
	}
	os.write_file(path, updated) or {
		return ToolResult{ output: 'edit: ${err.msg()}', is_error: true }
	}
	return ToolResult{ output: 'edited ${path} (${count} replacement(s))' }
}

fn tool_bash(args_json string) ToolResult {
	cmd := arg_str(args_json, 'command')
	if cmd == '' {
		return ToolResult{ output: 'bash: missing command', is_error: true }
	}
	r := os.exec(['/bin/sh', '-c', cmd])
	mut out := r.output
	if out == '' {
		out = '(no output)'
	}
	out = 'exit=${r.exit_code}\n' + out
	if r.exit_code != 0 {
		return ToolResult{ output: cap_output(out), is_error: true }
	}
	return ToolResult{ output: cap_output(out) }
}

fn tool_glob(args_json string) ToolResult {
	pattern := arg_str(args_json, 'pattern')
	if pattern == '' {
		return ToolResult{ output: 'glob: missing pattern', is_error: true }
	}
	files := os.glob(pattern) or {
		return ToolResult{ output: 'glob: ${err.msg()}', is_error: true }
	}
	if files.len == 0 {
		return ToolResult{ output: '(no matches)' }
	}
	return ToolResult{ output: cap_output(files.join('\n')) }
}

fn tool_grep(args_json string) ToolResult {
	pattern := arg_str(args_json, 'pattern')
	base := arg_str(args_json, 'path')
	if pattern == '' {
		return ToolResult{ output: 'grep: missing pattern', is_error: true }
	}
	root := if base == '' { '.' } else { base }
	mut hits := []string{}
	if os.is_file(root) {
		hits = grep_file(root, pattern)
	} else if os.is_dir(root) {
		entries := walk_files(root) or {
			return ToolResult{ output: 'grep: ${err.msg()}', is_error: true }
		}
		for f in entries {
			for h in grep_file(f, pattern) {
				hits << h
				if hits.len >= 100 {
					hits << '... [match limit reached]'
					return ToolResult{ output: cap_output(hits.join('\n')) }
				}
			}
		}
	} else {
		return ToolResult{ output: 'grep: no such file or dir: ${root}', is_error: true }
	}
	if hits.len == 0 {
		return ToolResult{ output: '(no matches)' }
	}
	return ToolResult{ output: cap_output(hits.join('\n')) }
}

fn grep_file(path string, pattern string) []string {
	data := os.read_file(path) or { return [] }
	// skip likely-binary files
	if data.contains('\x00') {
		return []
	}
	mut hits := []string{}
	for i, line in data.split_into_lines() {
		if line.contains(pattern) {
			hits << '${path}:${i + 1}: ${line.trim_space()}'
			if hits.len >= 20 {
				break
			}
		}
	}
	return hits
}

fn walk_files(root string) ![]string {
	mut out := []string{}
	entries := os.ls(root)!
	for e in entries {
		full := os.join_path(root, e)
		if os.is_dir(full) {
			name := e
			if name == '.git' || name == 'node_modules' || name == '.hg' {
				continue
			}
			for f in walk_files(full)! {
				out << f
			}
		} else {
			out << full
		}
	}
	return out
}

fn tool_list(args_json string) ToolResult {
	base := arg_str(args_json, 'path')
	root := if base == '' { '.' } else { base }
	if os.is_file(root) {
		return ToolResult{ output: root }
	}
	if !os.is_dir(root) {
		return ToolResult{ output: 'list: no such dir: ${root}', is_error: true }
	}
	entries := os.ls(root) or {
		return ToolResult{ output: 'list: ${err.msg()}', is_error: true }
	}
	mut out := []string{cap: entries.len}
	for e in entries {
		full := os.join_path(root, e)
		if os.is_dir(full) {
			out << e + '/'
		} else {
			out << e
		}
	}
	return ToolResult{ output: cap_output(out.join('\n')) }
}

// webfetch_max_default caps a single fetch body (overridable per call).
const webfetch_max_default = 12000

const webfetch_timeout_default = 20

const webfetch_timeout_max = 120

fn tool_webfetch(args_json string) ToolResult {
	url := arg_str(args_json, 'url').trim_space()
	if url == '' {
		return ToolResult{ output: 'webfetch: missing url', is_error: true }
	}
	if !url.starts_with('http://') && !url.starts_with('https://') {
		return ToolResult{ output: 'webfetch: only http(s) urls allowed: ${url}', is_error: true }
	}
	mut timeout_s := arg_int(args_json, 'timeout_s', webfetch_timeout_default)
	if timeout_s <= 0 {
		timeout_s = webfetch_timeout_default
	}
	if timeout_s > webfetch_timeout_max {
		timeout_s = webfetch_timeout_max
	}
	mut max_chars := arg_int(args_json, 'max_chars', webfetch_max_default)
	if max_chars <= 0 {
		max_chars = webfetch_max_default
	}
	resp := http.fetch(
		url:          url
		method:       .get
		read_timeout: i64(timeout_s) * time.second
	) or {
		return ToolResult{ output: 'webfetch: ${err.msg()}', is_error: true }
	}
	mut body := resp.body
	if body.len > max_chars {
		body = body[..max_chars] + '\n... [truncated ${resp.body.len - max_chars} chars]'
	}
	out := 'HTTP ${resp.status_code} ${url}\n' + body
	if resp.status_code < 200 || resp.status_code >= 300 {
		return ToolResult{ output: cap_output(out), is_error: true }
	}
	return ToolResult{ output: cap_output(out) }
}

// TodoItem is one session task. Status: pending | in_progress | completed.
pub struct TodoItem {
pub mut:
	content string
	status  string = 'pending'
}

// todo_path is the task-list backing file. execute() carries no session
// handle, so the list lives in vtmp (repo stays clean) and survives
// across turns until replaced or cleared.
fn todo_path() string {
	return os.join_path(os.vtmp_dir(), 'vcode_todos.json')
}

// todo_list returns the current session task list ([] when unset).
pub fn todo_list() []TodoItem {
	data := os.read_file(todo_path()) or { return [] }
	return json2.decode[[]TodoItem](data) or { [] }
}

// todo_set replaces the session task list (normalizes statuses, persists).
pub fn todo_set(items []TodoItem) {
	mut norm := []TodoItem{cap: items.len}
	for it in items {
		st := it.status.trim_space().to_lower()
		s := if st == 'in_progress' || st == 'completed' || st == 'cancelled' {
			st
		} else {
			'pending'
		}
		norm << TodoItem{ content: it.content, status: s }
	}
	os.write_file(todo_path(), json2.encode(norm)) or {}
}

fn tool_todowrite(args_json string) ToolResult {
	m := args_map(args_json)
	raw := m['todos'] or {
		return ToolResult{ output: 'todowrite: missing todos array', is_error: true }
	}
	items_any := match raw {
		[]json2.Any { raw }
		else {
			return ToolResult{ output: 'todowrite: todos must be an array', is_error: true }
		}
	}
	mut items := []TodoItem{cap: items_any.len}
	for entry in items_any {
		match entry {
			map[string]json2.Any {
				c := (entry['content'] or { json2.Any('') }).str().trim_space()
				if c == '' {
					continue
				}
				st := (entry['status'] or { json2.Any('pending') }).str()
				items << TodoItem{ content: c, status: st }
			}
			else {
				continue
			}
		}
	}
	todo_set(items)
	return tool_todoread(args_json)
}

fn tool_todoread(_args_json string) ToolResult {
	cur := todo_list()
	if cur.len == 0 {
		return ToolResult{ output: '(no tasks)' }
	}
	mut out := []string{cap: cur.len}
	for i, t in cur {
		mark := match t.status {
			'completed' { '[x]' }
			'in_progress' { '[>]' }
			'cancelled' { '[-]' }
			else { '[ ]' }
		}
		out << '${i + 1}. ${mark} ${t.content} (${t.status})'
	}
	return ToolResult{ output: cap_output(out.join('\n')) }
}

fn tool_question(args_json string) ToolResult {
	mut qs := []string{}
	m := args_map(args_json)
	if raw := m['questions'] {
		match raw {
			[]json2.Any {
				for entry in raw {
					match entry {
						string {
							if entry.trim_space() != '' {
								qs << entry.trim_space()
							}
						}
						map[string]json2.Any {
							q := (entry['question'] or { json2.Any('') }).str().trim_space()
							if q == '' {
								continue
							}
							h := (entry['header'] or { json2.Any('') }).str().trim_space()
							qs << if h == '' { q } else { '${h}: ${q}' }
						}
						else {}
					}
				}
			}
			else {}
		}
	}
	if qs.len == 0 {
		single := arg_str(args_json, 'question').trim_space()
		if single != '' {
			qs << single
		}
	}
	if qs.len == 0 {
		return ToolResult{ output: 'question: need question or questions', is_error: true }
	}
	mut out := ['QUESTION FOR USER (present these verbatim in your next message and wait for answers):']
	for i, q in qs {
		out << '${i + 1}. ${q}'
	}
	return ToolResult{ output: cap_output(out.join('\n')) }
}

// diagnose limits: one compiler run, capped wall time and output.
const diagnose_timeout_s = 120

fn sh_quote(s string) string {
	return "'" + s.replace("'", "'\\''") + "'"
}

fn tool_diagnose(args_json string) ToolResult {
	base := arg_str(args_json, 'target').trim_space()
	target := if base == '' { '.' } else { base }
	kind := arg_str(args_json, 'kind').trim_space().to_lower()
	// NOTE: this toolchain (V 0.5.2) has no `v check` subcommand, so both
	// `vet` and `check` run `v vet` (the cheap checker); `test` runs `v test`.
	cmd := match kind {
		'test' {
			'v test ${sh_quote(target)}'
		}
		else {
			'v vet ${sh_quote(target)}'
		}
	}
	if !os.exists(target) {
		return ToolResult{ output: 'diagnose: no such file or dir: ${target}', is_error: true }
	}
	full_cmd := 'timeout ${diagnose_timeout_s} ${cmd} 2>&1'
	r := os.exec(['/bin/sh', '-c', full_cmd])
	mut out := r.output.trim_space()
	if out == '' {
		out = '(no output)'
	}
	out = 'exit=${r.exit_code}\n' + out
	// `v vet` prints its usage with exit 0 for paths it refuses (e.g.
	// under V's own vtmp root): that is a failed diagnosis, not a pass.
	if r.exit_code != 0 || out.contains('Usage:') {
		return ToolResult{ output: cap_output(out), is_error: true }
	}
	return ToolResult{ output: cap_output(out) }
}
