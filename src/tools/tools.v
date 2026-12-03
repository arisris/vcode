module tools

import json2
import llm
import os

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
		else {
			ToolResult{
				output:   'unknown tool: ${name}'
				is_error: true
			}
		}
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
