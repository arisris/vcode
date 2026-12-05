module tools

import common
import json2
import llm
import net.http
import os
import schema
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

// Typed tool arguments: one decode per call. String fields stay strict
// (model sends correct types per schema); on shape mismatch callers fall
// back to the legacy tolerant helpers so quirky payloads keep working.
struct ReadArgs {
	path   string
	offset ?int
	limit  ?int
}

struct WriteArgs {
	path    string
	content ?string
}

struct EditArgs {
	path        string
	old_string  ?string
	new_string  ?string
	replace_all bool
}

struct BashArgs {
	command string
}

struct GlobArgs {
	pattern string
	path    ?string
}

struct GrepArgs {
	pattern string
	path    ?string
}

struct ListArgs {
	path ?string
}

struct WebfetchArgs {
	url       string
	timeout_s ?int
	max_chars ?int
}

struct DiagnoseArgs {
	target ?string
	kind   ?string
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
//
// Schemas are built with the declarative `schema` builder (no raw JSON strings).
pub fn definitions_for(include_subagent bool, allowed []string) []llm.ToolDef {
	// question pieces (nested 4 levels) are built once for readability.
	option_obj := schema.s_obj({
		'label':       schema.s_str('Display text (1-5 words, concise)')
		'description': schema.s_str('Explanation of choice')
	}, ['label', 'description'])
	options_arr := schema.s_arr_desc(option_obj, 'Available choices')
	question_obj := schema.s_obj({
		'question': schema.s_str('Complete question')
		'header':   schema.s_str('Very short label (max 30 chars)')
		'options':  options_arr
		'multi':    schema.s_bool('Alias for multiple')
		'multiple': schema.s_bool('Allow selecting multiple choices')
	}, ['question', 'header', 'options'])
	questions_arr := schema.s_arr_full(question_obj, 'Questions to ask', 1)
	todo_item := schema.s_obj({
		'content': schema.s_str('')
		'status':  schema.s_str('')
	}, ['content'])
	base := [
		llm.ToolDef{
			name:        'read'
			description: 'Read a file. Optional offset/limit paginate long files. Output is capped.'
			parameters:  schema.s_obj({
				'path':   schema.s_str('File path')
				'offset': schema.s_int('First line (1-based)')
				'limit':  schema.s_int('Max lines')
			}, ['path']).to_json()
		},
		llm.ToolDef{
			name:        'write'
			description: 'Create or overwrite a file with the given content. Parent directories are created.'
			parameters:  schema.s_obj({
				'path':    schema.s_str('File path')
				'content': schema.s_str('Full file content')
			}, ['path', 'content']).to_json()
		},
		llm.ToolDef{
			name:        'edit'
			description: 'Replace exact text old_string with new_string in a file. old_string must match exactly once (set replace_all true to replace every occurrence).'
			parameters:  schema.s_obj({
				'path':        schema.s_str('')
				'old_string':  schema.s_str('')
				'new_string':  schema.s_str('')
				'replace_all': schema.s_bool('')
			}, ['path', 'old_string', 'new_string']).to_json()
		},
		llm.ToolDef{
			name:        'bash'
			description: 'Run a shell command via sh -c in the project directory. Returns combined output and exit code.'
			parameters:  schema.s_obj({
				'command': schema.s_str('Shell command')
			}, ['command']).to_json()
		},
		llm.ToolDef{
			name:        'glob'
			description: 'Find files matching a glob pattern (e.g. "src/**/*.v").'
			parameters:  schema.s_obj({
				'pattern': schema.s_str('')
				'path':    schema.s_str('')
			}, ['pattern']).to_json()
		},
		llm.ToolDef{
			name:        'grep'
			description: 'Literal substring search across files. Searches path (file or dir, default ".") recursively for text files containing pattern.'
			parameters:  schema.s_obj({
				'pattern': schema.s_str('')
				'path':    schema.s_str('')
			}, ['pattern']).to_json()
		},
		llm.ToolDef{
			name:        'list'
			description: 'List a directory (default "."). Directories get a trailing slash.'
			parameters:  schema.s_obj({
				'path': schema.s_str('')
			}, []).to_json()
		},
		llm.ToolDef{
			name:        'webfetch'
			description: 'GET a http(s) URL and return its body as text (HTML included). Output is capped; set timeout_s (default 20, max 120).'
			parameters:  schema.s_obj({
				'url':       schema.s_str('http(s) URL to fetch')
				'timeout_s': schema.s_int('Request timeout in seconds')
				'max_chars': schema.s_int('Max body chars to return')
			}, ['url']).to_json()
		},
		llm.ToolDef{
			name:        'todowrite'
			description: 'Replace the session task list. Each item: {"content":"...","status":"pending|in_progress|completed"}. Use it to track multi-step work.'
			parameters:  schema.s_obj({
				'todos': schema.s_arr(todo_item)
			}, ['todos']).to_json()
		},
		llm.ToolDef{
			name:        'todoread'
			description: 'Show the current session task list (set via todowrite).'
			parameters:  schema.s_obj({}, []).to_json()
		},
		llm.ToolDef{
			name:        'question'
			description: 'Use this tool when you need to ask the user questions during execution. This allows you to:\n1. Gather user preferences or requirements\n2. Clarify ambiguous instructions\n3. Get decisions on implementation choices as you work\n4. Offer choices to the user about what direction to take.\n\nUsage notes:\n- A "Type your own answer" option is added automatically; don\'t include a separate option for free form answers\n- Set `multiple: true` to allow selecting more than one option\n- If you recommend a specific option, make that the first option in the list and add "(Recommended)" at the end of the label'
			parameters:  schema.s_obj({
				'questions': questions_arr
			}, ['questions']).to_json()
		},
		llm.ToolDef{
			name:        'diagnose'
			description: 'Cheap diagnostics: run `v vet` (default; `check` is an alias) or `v test` on target (file or dir, default "."). Returns capped output and exit code.'
			parameters:  schema.s_obj({
				'target': schema.s_str('File or directory to check')
				'kind':   schema.s_str('vet|check|test')
			}, []).to_json()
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
			parameters:  schema.s_obj({
				'agent':  schema.s_str('Subagent id: explore or general')
				'prompt': schema.s_str('Task for the subagent')
			}, ['agent', 'prompt']).to_json()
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

// history_arg_bytes caps recorded tool arguments in history: file contents
// above this size are replaced with a note (see shrink_history_args).
const history_arg_bytes = 4000

// shrink_note keeps the head of bulky content for context and marks the cut.
// Rune-based so the note stays valid UTF-8 (byte cuts could split a rune and
// produce arguments that fail validation downstream).
fn shrink_note(content string, what string) string {
	r := content.runes()
	head := if r.len > 200 { r[..200].string() } else { content }
	return head + '\n... [${what} truncated: ${content.len} bytes total, already applied]'
}

// WriteShrunk / EditShrunk are the history-safe shapes for content-heavy
// args: full contents replaced by a short note, encoded via json2.
struct WriteShrunk {
	path    string
	content string
}

struct EditShrunk {
	path        string
	old_string  string @[json: 'old_string']
	new_string  string @[json: 'new_string']
	replace_all bool   @[json: 'replace_all'; omitempty]
}

// shrink_history_args bounds history growth for content-heavy tools. The
// model emits full file contents for write/edit; storing them verbatim means
// every later request re-sends (and the provider re-processes) megabytes,
// so turns get slower and slower after big writes. Execution always uses the
// original full arguments — only the recorded copy is reduced. Small args
// and undecodable payloads pass through untouched.
pub fn shrink_history_args(name string, args_json string) string {
	if args_json.len <= history_arg_bytes {
		return args_json
	}
	match name {
		'write' {
			mut path := ''
			mut content := ''
			mut has_content := false
			if a := json2.decode[WriteArgs](args_json) {
				path = a.path
				if c := a.content {
					content = c
					has_content = true
				}
			} else {
				path = arg_str(args_json, 'path')
				content = arg_str(args_json, 'content')
				has_content = 'content' in args_map(args_json)
			}
			if path == '' && !has_content {
				return args_json
			}
			if content.len <= 2000 {
				return args_json
			}
			return json2.encode(WriteShrunk{
				path:    path
				content: shrink_note(content, 'file content')
			})
		}
		'edit' {
			mut path := ''
			mut old_s := ''
			mut new_s := ''
			mut replace_all := false
			if a := json2.decode[EditArgs](args_json) {
				path = a.path
				old_s = a.old_string or { '' }
				new_s = a.new_string or { '' }
				replace_all = a.replace_all
				if a.old_string == none || a.new_string == none {
					return args_json
				}
			} else {
				path = arg_str(args_json, 'path')
				old_s = arg_str(args_json, 'old_string')
				new_s = arg_str(args_json, 'new_string')
				replace_all = arg_bool(args_json, 'replace_all')
				m := args_map(args_json)
				if path == '' && 'old_string' !in m && 'new_string' !in m {
					return args_json
				}
			}
			if path == '' && old_s == '' && new_s == '' {
				return args_json
			}
			if old_s.len + new_s.len <= 2000 {
				return args_json
			}
			old_v := if old_s.len > 1000 { shrink_note(old_s, 'old_string') } else { old_s }
			new_v := if new_s.len > 1000 { shrink_note(new_s, 'new_string') } else { new_s }
			return json2.encode(EditShrunk{
				path:        path
				old_string:  old_v
				new_string:  new_v
				replace_all: replace_all
			})
		}
		else {
			return args_json
		}
	}
}

// args_map parses the tool arguments JSON object tolerantly (see common.decode_map).
fn args_map(args_json string) map[string]json2.Any {
	return common.decode_map(args_json)
}

pub fn arg_str(args_json string, key string) string {
	return common.get_str(args_map(args_json), key)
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

// first_line_of returns the first non-empty line, single-spaced.
fn first_line_of(s string) string {
	t := s.trim_space()
	if t == '' {
		return ''
	}
	for ln in t.split_into_lines() {
		w := ln.trim_space()
		if w != '' {
			return w
		}
	}
	return ''
}

// loose_str extracts a "key":"value" string anywhere in raw JSON without
// parsing it. Event payloads carry truncated previews (not full JSON), so
// the strict decoder often fails; the tool name/path/command usually sits
// early enough to recover with a tolerant scan.
fn loose_str(raw string, key string) string {
	needle := '"' + key + '"'
	i := raw.index(needle) or { return '' }
	mut j := i + needle.len
	for j < raw.len && (raw[j] == ` ` || raw[j] == `\t` || raw[j] == `\n` || raw[j] == `\r`) {
		j++
	}
	if j >= raw.len || raw[j] != `:` {
		return ''
	}
	j++
	for j < raw.len && (raw[j] == ` ` || raw[j] == `\t` || raw[j] == `\n` || raw[j] == `\r`) {
		j++
	}
	if j >= raw.len || raw[j] != `"` {
		return ''
	}
	j++
	mut out := []u8{cap: 64}
	for j < raw.len {
		c := raw[j]
		if c == `\\` && j + 1 < raw.len {
			out << raw[j + 1]
			j += 2
			continue
		}
		if c == `"` {
			break
		}
		out << c
		j++
	}
	return out.bytestr()
}

// field_of reads one string field, tolerating truncated-JSON previews.
fn field_of(args_json string, key string) string {
	s := arg_str(args_json, key)
	if s != '' {
		return s
	}
	return loose_str(args_json, key)
}

// question_summary_fallback recovers a readable summary from a truncated
// question preview via tolerant scans.
fn question_summary_fallback(raw string) string {
	h := loose_str(raw, 'header')
	q := loose_str(raw, 'question')
	if h != '' && q != '' && h != q {
		return trunc_runes(h + ': ' + first_line_of(q), 80)
	}
	if q != '' {
		return trunc_runes(first_line_of(q), 80)
	}
	if h != '' {
		return trunc_runes(h, 80)
	}
	return trunc_runes(first_line_of(raw), 80)
}

// trunc_runes shortens to n runes with an ellipsis marker.
fn trunc_runes(s string, n int) string {
	r := s.runes()
	if r.len <= n {
		return s
	}
	if n <= 1 {
		return '…'
	}
	return r[..n - 1].string() + '…'
}

// tool_summary builds the opencode-style one-line row text for a tool call
// (verb + arguments, never raw JSON). It runs at announce time on a 160-char
// preview and again at tool_args time on fuller arguments; key fields are
// extracted tolerantly (field_of/loose_str) so truncated previews still
// render. When the key fields are missing entirely the opencode pending verb
// (`Reading file…`, …) shows until real arguments arrive.
// Terminal states (write done, question answered, todos) are adjusted at
// render time (toolrow tool_row_text), not here.
// Raw JSON is never shown: each builtin gets a human one-liner, unknown
// (incl. MCP) tools fall back to `tool [k=v, …]`.
pub fn tool_summary(name string, args_json string) string {
	match name {
		'read' {
			p := field_of(args_json, 'path').trim_space()
			if p == '' {
				return 'Reading file…'
			}
			m := args_map(args_json)
			if 'offset' in m || 'limit' in m {
				mut off := arg_int(args_json, 'offset', 1)
				if off < 1 {
					off = 1
				}
				lim := arg_int(args_json, 'limit', 0)
				if lim > 0 {
					return trunc_runes('Read ${p}:${off}-${off + lim - 1}', 80)
				}
				return trunc_runes('Read ${p}:${off}-', 80)
			}
			return trunc_runes('Read ' + p, 80)
		}
		'write' {
			p := field_of(args_json, 'path').trim_space()
			if p == '' {
				return 'Preparing write…'
			}
			return trunc_runes('Write ' + p, 80)
		}
		'edit' {
			p := field_of(args_json, 'path').trim_space()
			if p == '' {
				return 'Preparing edit…'
			}
			return trunc_runes('Edit ' + p, 80)
		}
		'bash' {
			c := first_line_of(field_of(args_json, 'command'))
			if c == '' {
				return 'Writing command…'
			}
			return trunc_runes('$ ' + c, 80)
		}
		'glob' {
			p := field_of(args_json, 'pattern').trim_space()
			if p == '' {
				return 'Finding files…'
			}
			base := 'Glob "' + trunc_runes(p, 60) + '"'
			path := field_of(args_json, 'path').trim_space()
			if path == '' {
				return trunc_runes(base, 80)
			}
			return trunc_runes(base + ' in ' + path, 80)
		}
		'grep' {
			pat := first_line_of(field_of(args_json, 'pattern'))
			if pat == '' {
				return 'Searching content…'
			}
			base := 'Grep "' + trunc_runes(pat, 60) + '"'
			path := field_of(args_json, 'path').trim_space()
			if path == '' || path == '.' {
				return trunc_runes(base, 80)
			}
			return trunc_runes(base + ' in ' + path, 80)
		}
		'webfetch' {
			u := field_of(args_json, 'url').trim_space()
			if u == '' {
				return 'Fetching from the web…'
			}
			return trunc_runes('WebFetch ' + u, 80)
		}
		'diagnose' {
			mut t := field_of(args_json, 'target').trim_space()
			if t == '' {
				t = '.'
			}
			mut k := field_of(args_json, 'kind').trim_space()
			if k == '' {
				k = 'vet'
			}
			return trunc_runes(k + ' ' + t, 80)
		}
		'todowrite' {
			return 'Updating todos…'
		}
		'todoread' {
			return 'Todos'
		}
		'question' {
			qs := parse_questions(args_json) or { return question_summary_fallback(args_json) }
			if qs.len == 0 {
				return 'Asking questions…'
			}
			unit := if qs.len == 1 { 'question' } else { 'questions' }
			return 'Asked ${qs.len} ${unit}'
		}
		'subagent' {
			a := field_of(args_json, 'agent').trim_space()
			p := first_line_of(field_of(args_json, 'prompt'))
			base := if a == '' { 'Subagent' } else { titlecase1(a) + ' Subagent' }
			if p == '' {
				return 'Delegating…'
			}
			return trunc_runes(base + ' — ' + p, 80)
		}
		else {
			return generic_tool_summary(name, args_json)
		}
	}
}

// titlecase1 uppercases the first letter (agent ids like `explore` render
// as `Explore Subagent`, matching opencode's Locale.titlecase).
fn titlecase1(s string) string {
	if s == '' {
		return ''
	}
	return s[..1].to_upper() + s[1..]
}

// generic_tool_summary renders unknown (incl. MCP) tools opencode-style:
// `tool [k=v, …]` over scalar fields only, `tool` when arg-less,
// `tool…` while arguments are still streaming in.
fn generic_tool_summary(tool string, args_json string) string {
	m := args_map(args_json)
	if m.len == 0 {
		flat := first_line_of(args_json)
		if flat == '' || flat == '{}' {
			return tool
		}
		return tool + '…'
	}
	mut ks := m.keys()
	ks.sort()
	mut parts := []string{}
	for k in ks {
		v := m[k] or { continue }
		sv := match v {
			string { v }
			bool { v.str() }
			int, i64, f64 { v.str() }
			else { '' }
		}
		if sv == '' {
			continue
		}
		flat := sv.split_into_lines().join(' ').trim_space()
		if flat == '' {
			continue
		}
		parts << '${k}=${flat}'
	}
	if parts.len == 0 {
		return tool + '…'
	}
	return trunc_runes(tool + ' [' + parts.join(', ') + ']', 80)
}

// tool_category buckets a tool for activity-group summaries (opencode
// activitySummary parity): shell calls count as commands, edit/write as
// edits, read as reads, everything else (question, subagent, glob, grep,
// MCP, …) as generic tools.
pub fn tool_category(name string) string {
	return match name {
		'bash' { 'command' }
		'edit', 'write' { 'edit' }
		'read' { 'read' }
		else { 'tool' }
	}
}

// size_str formats byte counts for approval rows.
fn size_str(n int) string {
	if n < 1024 {
		return '${n} B'
	}
	if n < 1024 * 1024 {
		return '${f64(n) / 1024:.1f} KB'
	}
	return '${f64(n) / (1024 * 1024):.1f} MB'
}

// approval_detail is the human line shown on the approval card. Write/edit
// carry full file contents in their arguments; dumping raw JSON (the old
// preview) buries the only two things the user needs: which file and how
// much changes. Other tools keep the capped args preview.
pub fn approval_detail(name string, args_json string) string {
	match name {
		'write' {
			path := arg_str(args_json, 'path')
			content := arg_str(args_json, 'content')
			if path == '' && content == '' {
				return trunc_runes(args_json.trim_space(), 300)
			}
			return path + ' (' + size_str(content.len) + ' new content)'
		}
		'edit' {
			path := arg_str(args_json, 'path')
			old_s := arg_str(args_json, 'old_string')
			new_s := arg_str(args_json, 'new_string')
			if path == '' && old_s == '' && new_s == '' {
				return trunc_runes(args_json.trim_space(), 300)
			}
			return path + ' (' + size_str(old_s.len) + ' → ' + size_str(new_s.len) + ')'
		}
		else {
			return trunc_runes(args_json.trim_space(), 300)
		}
	}
}

// preview_diff renders an old→new line diff for the transcript (opencode
// edit BlockTool parity): common leading/trailing lines stay context, the
// changed middle shows as -/+ lines. Capped at 60 lines with a trailer so
// big replacements never flood the transcript. Pure function, unit tested.
pub fn preview_diff(old_s string, new_s string) string {
	old_lines := old_s.split_into_lines()
	new_lines := new_s.split_into_lines()
	mut pre := 0
	for pre < old_lines.len && pre < new_lines.len && old_lines[pre] == new_lines[pre] {
		pre++
	}
	mut suf := 0
	for suf < old_lines.len - pre && suf < new_lines.len - pre
		&& old_lines[old_lines.len - 1 - suf] == new_lines[new_lines.len - 1 - suf] {
		suf++
	}
	mut out := []string{}
	for i in 0 .. pre {
		out << ' ' + old_lines[i]
	}
	for i in pre .. old_lines.len - suf {
		out << '-' + old_lines[i]
	}
	for i in pre .. new_lines.len - suf {
		out << '+' + new_lines[i]
	}
	for i in new_lines.len - suf .. new_lines.len {
		out << ' ' + new_lines[i]
	}
	if out.len <= 60 {
		return out.join('\n')
	}
	mut capped := out[..60].clone()
	capped << '… ${out.len - 60} more lines'
	return capped.join('\n')
}

// write_preview_body is the transcript text for a completed write (opencode
// write BlockTool parity): the written file content, capped. Transcript-only
// — history keeps the lean confirmation line. Binary/unreadable files fall
// back to the confirmation.
pub fn write_preview_body(args_json string, fallback string) string {
	path := arg_str(args_json, 'path')
	if path == '' {
		return fallback
	}
	data := os.read_file(path) or { return fallback }
	if data.len == 0 {
		return '(empty file)'
	}
	if data.contains('\x00') {
		return fallback
	}
	if data.len <= max_output {
		return data
	}
	return data[..max_output] + '\n... [truncated ${data.len - max_output} chars]'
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
	mut path := ''
	mut offset := 1
	mut limit := 2000
	if a := json2.decode[ReadArgs](args_json) {
		path = a.path
		offset = a.offset or { 1 }
		limit = a.limit or { 2000 }
	} else {
		path = arg_str(args_json, 'path')
		offset = arg_int(args_json, 'offset', 1)
		limit = arg_int(args_json, 'limit', 2000)
	}
	if path == '' {
		return ToolResult{ output: 'read: missing path', is_error: true }
	}
	data := os.read_file(path) or {
		return ToolResult{ output: 'read: ${err.msg()}', is_error: true }
	}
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
	mut path := ''
	mut content := ''
	mut has_content := false
	if a := json2.decode[WriteArgs](args_json) {
		path = a.path
		if c := a.content {
			content = c
			has_content = true
		}
	} else {
		path = arg_str(args_json, 'path')
		content = arg_str(args_json, 'content')
		// arg_str returns '' for missing AND empty content; disambiguate via map presence
		m := args_map(args_json)
		has_content = 'content' in m
	}
	if path == '' {
		return ToolResult{ output: 'write: missing path', is_error: true }
	}
	if !has_content {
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
	mut path := ''
	mut old_s := ''
	mut new_s := ''
	mut has_old := false
	mut has_new := false
	mut replace_all := false
	if a := json2.decode[EditArgs](args_json) {
		path = a.path
		if o := a.old_string {
			old_s = o
			has_old = true
		}
		if n := a.new_string {
			new_s = n
			has_new = true
		}
		replace_all = a.replace_all
	} else {
		path = arg_str(args_json, 'path')
		old_s = arg_str(args_json, 'old_string')
		new_s = arg_str(args_json, 'new_string')
		replace_all = arg_bool(args_json, 'replace_all')
		m := args_map(args_json)
		has_old = 'old_string' in m
		has_new = 'new_string' in m
	}
	if path == '' || !has_old || !has_new {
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
	mut cmd := ''
	if a := json2.decode[BashArgs](args_json) {
		cmd = a.command
	} else {
		cmd = arg_str(args_json, 'command')
	}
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
	mut pattern := ''
	if a := json2.decode[GlobArgs](args_json) {
		pattern = a.pattern
	} else {
		pattern = arg_str(args_json, 'pattern')
	}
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
	mut pattern := ''
	mut base := ''
	if a := json2.decode[GrepArgs](args_json) {
		pattern = a.pattern
		base = a.path or { '' }
	} else {
		pattern = arg_str(args_json, 'pattern')
		base = arg_str(args_json, 'path')
	}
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
	mut base := ''
	if a := json2.decode[ListArgs](args_json) {
		base = a.path or { '' }
	} else {
		base = arg_str(args_json, 'path')
	}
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
	mut url := ''
	mut timeout_s := webfetch_timeout_default
	mut max_chars := webfetch_max_default
	if a := json2.decode[WebfetchArgs](args_json) {
		url = a.url.trim_space()
		timeout_s = a.timeout_s or { webfetch_timeout_default }
		max_chars = a.max_chars or { webfetch_max_default }
	} else {
		url = arg_str(args_json, 'url').trim_space()
		timeout_s = arg_int(args_json, 'timeout_s', webfetch_timeout_default)
		max_chars = arg_int(args_json, 'max_chars', webfetch_max_default)
	}
	if url == '' {
		return ToolResult{ output: 'webfetch: missing url', is_error: true }
	}
	if !url.starts_with('http://') && !url.starts_with('https://') {
		return ToolResult{ output: 'webfetch: only http(s) urls allowed: ${url}', is_error: true }
	}
	if timeout_s <= 0 {
		timeout_s = webfetch_timeout_default
	}
	if timeout_s > webfetch_timeout_max {
		timeout_s = webfetch_timeout_max
	}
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

// QuestionOption is one selectable choice (opencode parity).
pub struct QuestionOption {
pub:
	label       string
	description string
}

// QuestionPrompt is one question (opencode Question.Prompt parity).
pub struct QuestionPrompt {
pub:
	header   string
	question string
	options  []QuestionOption
	multiple bool
}

// parse_questions validates the `questions` array (opencode parity):
// non-empty, each with question/header/options; `multiple` (or `multi`
// alias) allows multi-select. Headers are capped at 30 chars like opencode.
// Legacy single `{"question":"..."}` falls back to one header-less prompt.
pub fn parse_questions(args_json string) ![]QuestionPrompt {
	m := args_map(args_json)
	if raw := m['questions'] {
		arr := match raw {
			[]json2.Any { raw }
			else { return error('question: questions must be an array') }
		}
		if arr.len == 0 {
			return error('question: need at least one question')
		}
		mut out := []QuestionPrompt{cap: arr.len}
		for i, entry in arr {
			em := match entry {
				map[string]json2.Any { entry }
				else { return error('question: questions[${i}] must be an object') }
			}
			qv := em['question'] or { json2.Any('') }
			mut q := match qv {
				string { qv.trim_space() }
				else { '' }
			}
			hv := em['header'] or { json2.Any('') }
			h := match hv {
				string { hv.trim_space() }
				else { '' }
			}
			if q == '' {
				// opencode repair: header doubles as question when question is blank
				if h == '' {
					return error('question: questions[${i}] needs question (header fallback empty)')
				}
				q = h
			}
			mut header := h
			if header == '' {
				header = 'Q${i + 1}'
			}
			if header.runes().len > 30 {
				header = header.runes()[..30].string()
			}
			oraw := em['options'] or { return error('question: questions[${i}] needs options') }
			oarr := match oraw {
				[]json2.Any { oraw }
				else { return error('question: questions[${i}].options must be an array') }
			}
			mut opts := []QuestionOption{cap: oarr.len}
			for j, o in oarr {
				om := match o {
					map[string]json2.Any { o }
					else {
						return error('question: questions[${i}].options[${j}] must be an object')
					}
				}
				lbv := om['label'] or { json2.Any('') }
				lb := match lbv {
					string { lbv.trim_space() }
					else { '' }
				}
				if lb == '' {
					return error('question: questions[${i}].options[${j}] needs label')
				}
				mut label := lb
				if label.runes().len > 30 {
					label = label.runes()[..30].string()
				}
				dsv := om['description'] or { json2.Any('') }
				desc := match dsv {
					string { dsv.trim_space() }
					else { '' }
				}
				opts << QuestionOption{ label: label, description: desc }
			}
			muv := em['multiple'] or { json2.Any(false) }
			mult := match muv {
				bool { muv }
				else { false }
			}
			muv2 := em['multi'] or { json2.Any(false) }
			mult2 := match muv2 {
				bool { muv2 }
				else { false }
			}
			out << QuestionPrompt{ header: header, question: q, options: opts, multiple: mult || mult2 }
		}
		return out
	}
	single := arg_str(args_json, 'question').trim_space()
	if single != '' {
		return [QuestionPrompt{ header: 'Q1', question: single, options: []QuestionOption{} }]
	}
	return error('question: need questions array')
}

// format_question_answers builds the model-facing result
// (opencode toModelContent parity).
pub fn format_question_answers(qs []QuestionPrompt, answers [][]string) string {
	mut parts := []string{cap: qs.len}
	for i, q in qs {
		mut a := []string{}
		if i < answers.len {
			a = answers[i]
		}
		aval := if a.len > 0 { a.join(', ') } else { 'Unanswered' }
		parts << '"${q.question}"="${aval}"'
	}
	return 'User has answered your questions: ' + parts.join(', ') + ". You can now continue with the user's answers in mind."
}

fn tool_question(args_json string) ToolResult {
	// Non-interactive fallback (headless/tests): the interactive TUI path
	// never reaches here (agent.run_tool intercepts `question` first).
	qs := parse_questions(args_json) or {
		return ToolResult{ output: err.msg(), is_error: true }
	}
	mut out := ['QUESTION FOR USER (present these verbatim in your next message and wait for answers):']
	for i, q in qs {
		if q.options.len == 0 {
			out << '${i + 1}. ${q.header}: ${q.question}'
			continue
		}
		mut opts := []string{cap: q.options.len}
		for o in q.options {
			opts << if o.description == '' { o.label } else { '${o.label} (${o.description})' }
		}
		multi := if q.multiple { ' [multiple]' } else { '' }
		out << '${i + 1}. ${q.header}: ${q.question}${multi} [${opts.join(' | ')}]'
	}
	return ToolResult{ output: cap_output(out.join('\n')) }
}

// diagnose limits: one compiler run, capped wall time and output.
const diagnose_timeout_s = 120

fn sh_quote(s string) string {
	return "'" + s.replace("'", "'\\''") + "'"
}

fn tool_diagnose(args_json string) ToolResult {
	mut base := ''
	mut kind := ''
	if a := json2.decode[DiagnoseArgs](args_json) {
		base = (a.target or { '' }).trim_space()
		kind = (a.kind or { '' }).trim_space().to_lower()
	} else {
		base = arg_str(args_json, 'target').trim_space()
		kind = arg_str(args_json, 'kind').trim_space().to_lower()
	}
	target := if base == '' { '.' } else { base }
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
