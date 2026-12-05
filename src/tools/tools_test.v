module tools

import json2
import os

fn tmp_dir() string {
	d := os.join_path(os.vtmp_dir(), 'vcode_tools_test')
	os.mkdir_all(d) or {}
	return d
}

fn test_arg_helpers() {
	assert arg_str('{"path":"a","n":3}', 'path') == 'a'
	assert arg_str('{"path":"a"}', 'missing') == ''
	assert arg_int('{"n":7}', 'n', 1) == 7
	assert arg_int('{}', 'n', 1) == 1
	assert arg_bool('{"b":true}', 'b') == true
	assert arg_bool('{}', 'b') == false
	assert decide('allow') == .allow
	assert decide('ask') == .ask
	assert decide('deny') == .deny
	assert decide('weird') == .ask
}

// Every shipped tool schema must be valid JSON: the request builder embeds
// parameters raw, so one extra brace breaks EVERY request with a provider
// 400 (this exact bug shipped in the todowrite schema once).
fn test_all_tool_schemas_valid_json() {
	defs := definitions_for(true, [])
	assert defs.len >= 13
	mut names := map[string]bool{}
	for d in defs {
		assert d.name !in names, 'duplicate tool: ${d.name}'
		names[d.name] = true
		_ = json2.decode[json2.Any](d.parameters) or {
			assert false, 'tool ${d.name} has invalid parameters JSON: ${err.msg()}'
			return
		}
	}
}

fn test_write_read_edit() {
	d := tmp_dir()
	p := os.join_path(d, 'hello.txt')
	r1 := execute('write', '{"path":"${p}","content":"line1\nline2\nline3\n"}')
	assert !r1.is_error
	r2 := execute('read', '{"path":"${p}"}')
	assert !r2.is_error
	assert r2.output.contains('1: line1')
	assert r2.output.contains('3: line3')
	r3 := execute('read', '{"path":"${p}","offset":2,"limit":1}')
	assert r3.output.contains('2: line2')
	assert !r3.output.contains('line3')
	r4 := execute('edit', '{"path":"${p}","old_string":"line2","new_string":"LINE2"}')
	assert !r4.is_error
	r5 := execute('read', '{"path":"${p}"}')
	assert r5.output.contains('LINE2')
	// ambiguous without replace_all
	r6 := execute('edit', '{"path":"${p}","old_string":"line","new_string":"L"}')
	assert r6.is_error
	r7 := execute('edit', '{"path":"${p}","old_string":"line","new_string":"L","replace_all":true}')
	assert !r7.is_error
	// missing old_string
	r8 := execute('edit', '{"path":"${p}","old_string":"zzz","new_string":"q"}')
	assert r8.is_error
	os.rm(p) or {}
}

fn test_glob_list_grep_bash() {
	d := tmp_dir()
	p := os.join_path(d, 'g.txt')
	execute('write', '{"path":"${p}","content":"alpha beta\ngamma\n"}')
	rl := execute('list', '{"path":"${d}"}')
	assert !rl.is_error
	assert rl.output.contains('g.txt')
	rg := execute('grep', '{"pattern":"alpha","path":"${d}"}')
	assert !rg.is_error
	assert rg.output.contains('g.txt:1:')
	rb := execute('bash', '{"command":"echo hi"}')
	assert !rb.is_error
	assert rb.output.contains('hi')
	rb2 := execute('bash', '{"command":"exit 3"}')
	assert rb2.is_error
	ru := execute('nope', '{}')
	assert ru.is_error
	os.rm(p) or {}
}

fn test_webfetch_rejects_non_http() {
	r1 := execute('webfetch', '{}')
	assert r1.is_error
	assert r1.output.contains('missing url')
	r2 := execute('webfetch', '{"url":"ftp://x/y"}')
	assert r2.is_error
	assert r2.output.contains('http')
	r3 := execute('webfetch', '{"url":"file:///etc/passwd"}')
	assert r3.is_error
}

fn test_todowrite_todoread_roundtrip() {
	todo_set([])
	r0 := execute('todoread', '{}')
	assert !r0.is_error
	assert r0.output == '(no tasks)'
	r1 := execute('todowrite', '{"todos":[{"content":"a"},{"content":"b","status":"in_progress"}]}')
	assert !r1.is_error
	assert r1.output.contains('1. [ ] a (pending)')
	assert r1.output.contains('2. [>] b (in_progress)')
	r2 := execute('todoread', '{}')
	assert r2.output.contains('b (in_progress)')
	// bad statuses normalize to pending; empty contents are skipped
	r3 := execute('todowrite', '{"todos":[{"content":"c","status":"weird"},{"content":""}]}')
	assert !r3.is_error
	assert r3.output.contains('c (pending)')
	assert !r3.output.contains('weird')
	// missing/non-array todos is an error
	assert execute('todowrite', '{}').is_error
	assert execute('todowrite', '{"todos":"nope"}').is_error
	todo_set([])
}

fn test_question_formats_for_user() {
	r1 := execute('question', '{}')
	assert r1.is_error
	// legacy single-question fallback still formats
	r2 := execute('question', '{"question":"Go or stay?"}')
	assert !r2.is_error
	assert r2.output.contains('QUESTION FOR USER')
	assert r2.output.contains('Go or stay?')
	// opencode parity: questions need header+question+options
	bad := execute('question', '{"questions":[{"header":"Scope","question":"A?"}]}')
	assert bad.is_error
	r3 := execute('question', '{"questions":[{"header":"Scope","question":"A?","options":[{"label":"Yes","description":"do it"},{"label":"No","description":"skip"}]}]}')
	assert !r3.is_error
	assert r3.output.contains('1. Scope: A?')
	assert r3.output.contains('Yes (do it)')
	// header doubles as question when question is blank (opencode repair)
	r4 := execute('question', '{"questions":[{"header":"Proceed?","question":"","options":[{"label":"Yes","description":""}]}]}')
	assert !r4.is_error
	assert r4.output.contains('Proceed?')
	// multiple flag parses and formats
	qs := parse_questions('{"questions":[{"header":"H","question":"Q?","multiple":true,"options":[{"label":"A","description":"a"}]}]}')!
	assert qs.len == 1 && qs[0].multiple
	// long header/label capped at 30 runes
	long := 'x'.repeat(40)
	ql := parse_questions('{"questions":[{"header":"${long}","question":"Q?","options":[{"label":"${long}","description":"d"}]}]}')!
	assert ql[0].header.runes().len == 30
	assert ql[0].options[0].label.runes().len == 30
	// answers format matches opencode toModelContent
	out := format_question_answers(qs, [['A']])
	assert out.contains('"Q?"="A"') && out.contains('User has answered your questions:')
	out2 := format_question_answers(qs, [[]string{}])
	assert out2.contains('Unanswered')
}

fn test_diagnose_broken_and_clean_file() {
	// NOTE: fixtures live under temp_dir(), NOT vtmp_dir(): `v vet`
	// refuses paths under V's own vtmp root (usage + exit 0 there).
	d := os.join_path(os.temp_dir(), 'vcode_diag_test')
	os.mkdir_all(d) or {}
	bad := os.join_path(d, 'p2_bad.v')
	os.write_file(bad, 'module main\nfn main() {\n  ech 1 + \n}\n') or {}
	rb := execute('diagnose', '{"target":"${bad}"}')
	assert rb.is_error
	assert rb.output.contains('exit=')
	good := os.join_path(d, 'p2_good.v')
	os.write_file(good, 'module main\nfn main() {\n\tprintln("hi")\n}\n') or {}
	rg := execute('diagnose', '{"target":"${good}"}')
	assert !rg.is_error
	assert rg.output.contains('exit=0')
	// vet on the clean file also passes; missing target errors
	rv := execute('diagnose', '{"target":"${good}","kind":"vet"}')
	assert !rv.is_error
	rm := execute('diagnose', '{"target":"${os.join_path(d, 'nope.v')}"}')
	assert rm.is_error
	os.rm(bad) or {}
	os.rm(good) or {}
}

fn test_diagnose_kind_test() {
	// Same vtmp quirk as above: fixtures must live under temp_dir(), and
	// the target is a single small _test.v file so `v test` stays fast.
	d := os.join_path(os.temp_dir(), 'vcode_diag_test')
	os.mkdir_all(d) or {}
	pass := os.join_path(d, 'mini_pass_test.v')
	os.write_file(pass, 'fn test_mini_pass() {\n\tassert 1 + 1 == 2\n}\n') or {}
	rp := execute('diagnose', '{"target":"${pass}","kind":"test"}')
	assert !rp.is_error
	assert rp.output.contains('exit=0')
	fail := os.join_path(d, 'mini_fail_test.v')
	os.write_file(fail, 'fn test_mini_fail() {\n\tassert 1 + 1 == 3\n}\n') or {}
	rf := execute('diagnose', '{"target":"${fail}","kind":"test"}')
	assert rf.is_error
	assert rf.output.contains('exit=')
	// `check` is a documented vet alias: it also passes on valid code.
	rc := execute('diagnose', '{"target":"${pass}","kind":"check"}')
	assert !rc.is_error
	os.rm(pass) or {}
	os.rm(fail) or {}
}

fn test_rule_arg_mapping() {
	assert rule_arg('bash', '{"command":"git status"}') == 'git status'
	assert rule_arg('edit', '{"path":"src/a.v","old_string":"x","new_string":"y"}') == 'src/a.v'
	assert rule_arg('webfetch', '{"url":"https://x"}') == 'https://x'
	assert rule_arg('diagnose', '{}') == '.'
	assert rule_arg('diagnose', '{"target":"src/"}') == 'src/'
	assert rule_arg('todowrite', '{"todos":[]}') == ''
	assert rule_arg('question', '{}') == ''
	assert rule_arg('nope', '{}') == ''
}

fn test_definitions_for_filters_and_subagent() {
	base := definitions()
	assert base.len == 12
	ro := definitions_for(false, ['read', 'glob', 'grep', 'list'])
	assert ro.len == 4
	for t in ro {
		assert t.name != 'subagent'
	}
	with_sub := definitions_for(true, [])
	assert with_sub.len == 13
	assert with_sub.last().name == 'subagent'
	ro_sub := definitions_for(true, ['read', 'glob', 'grep', 'list'])
	assert ro_sub.len == 5
	assert ro_sub.last().name == 'subagent'
	// new tools are registered and filterable like the old ones
	names := base.map(it.name)
	for t in ['webfetch', 'todowrite', 'todoread', 'question', 'diagnose'] {
		assert t in names
	}
	new_only := definitions_for(false, ['webfetch', 'diagnose'])
	assert new_only.len == 2
	assert allows(['read'], 'read') == true
	assert allows(['read'], 'write') == false
	assert allows([], 'bash') == true
	assert allows([], 'subagent') == false
}

fn test_tool_summary_concise() {
	// file tools show verb + path, never raw JSON
	assert tool_summary('read', '{"path":"src/main.v"}') == 'Read src/main.v'
	assert tool_summary('read', '{"path":"src/main.v","offset":10,"limit":20}') == 'Read src/main.v:10-29'
	assert tool_summary('read', '{"path":"src/main.v","offset":5}') == 'Read src/main.v:5-'
	assert tool_summary('edit', '{"path":"src/a.v","old_string":"x","new_string":"y"}') == 'Edit src/a.v'
	assert tool_summary('write', '{"path":"src/a.v","content":"hi"}') == 'Write src/a.v'
	assert tool_summary('read', '{}') == 'Reading file…'
	assert tool_summary('write', '{}') == 'Preparing write…'
	assert tool_summary('edit', '{}') == 'Preparing edit…'
	// bash shows `$ command` first line
	assert tool_summary('bash', '{"command":"git status"}') == '$ git status'
	assert tool_summary('bash', '{"command":"  \\n  ls -la\\nfoo"}') == '$ ls -la'
	assert tool_summary('bash', '{}') == 'Writing command…'
	// search tools quote the pattern
	assert tool_summary('grep', '{"pattern":"foo","path":"src/"}') == 'Grep "foo" in src/'
	assert tool_summary('grep', '{"pattern":"foo"}') == 'Grep "foo"'
	assert tool_summary('grep', '{}') == 'Searching content…'
	assert tool_summary('glob', '{"pattern":"src/**/*.v"}') == 'Glob "src/**/*.v"'
	assert tool_summary('glob', '{"pattern":"*.v","path":"src"}') == 'Glob "*.v" in src'
	assert tool_summary('glob', '{}') == 'Finding files…'
	assert tool_summary('webfetch', '{"url":"https://x"}') == 'WebFetch https://x'
	assert tool_summary('webfetch', '{}') == 'Fetching from the web…'
	assert tool_summary('diagnose', '{}') == 'vet .'
	assert tool_summary('diagnose', '{"target":"src/","kind":"test"}') == 'test src/'
	// task + question + subagent summaries
	assert tool_summary('todoread', '{}') == 'Todos'
	assert tool_summary('todowrite', '{"todos":[]}') == 'Updating todos…'
	assert tool_summary('question', '{"questions":[{"header":"Scope","question":"A or B?","options":[{"label":"A","description":"a"}]}]}') == 'Asked 1 question'
	assert tool_summary('subagent', '{"agent":"explore","prompt":"find auth\\ncode"}') == 'Explore Subagent — find auth'
	assert tool_summary('subagent', '{}') == 'Delegating…'
	// unknown (incl. MCP) tools render `tool [k=v, …]`
	assert tool_summary('mcp__gh__search', '{"q":"vlang"}') == 'mcp__gh__search [q=vlang]'
	assert tool_summary('list', '{"path":"src"}') == 'list [path=src]'
	assert tool_summary('weird', '{}') == 'weird'
	// long values are capped at 80 runes
	long := 'x'.repeat(200)
	assert tool_summary('read', '{"path":"${long}"}').runes().len == 80
	// truncated previews (as carried by UI events) still summarize
	assert tool_summary('read', '{"path":"src/a.v","off') == 'Read src/a.v'
	assert tool_summary('bash', '{"command":"git status && sleep 10","ti') == '$ git status && sleep 10'
	assert tool_summary('glob', '{"pattern":"src/**","pa') == 'Glob "src/**"'
}

fn test_shrink_history_args() {
	// small args pass through untouched
	small := '{"path":"a.v","content":"hi"}'
	assert shrink_history_args('write', small) == small
	assert shrink_history_args('edit', '{"path":"a.v","old_string":"x","new_string":"y"}') == '{"path":"a.v","old_string":"x","new_string":"y"}'
	// non-content tools pass through even when big
	big_bash := '{"command":"' + 'x'.repeat(5000) + '"}'
	assert shrink_history_args('bash', big_bash) == big_bash
	// big write shrinks but keeps path and stays a valid JSON object
	big := '{"path":"big.v","content":"' + 'y'.repeat(10000) + '"}'
	shrunk := shrink_history_args('write', big)
	assert shrunk.len < big.len
	assert shrunk.contains('"big.v"')
	assert shrunk.contains('truncated')
	assert shrunk.contains('10000 bytes')
	dec := json2.decode[json2.Any](shrunk) or { panic('shrunk write args must stay valid JSON') }
	match dec {
		map[string]json2.Any { assert true }
		else { assert false, 'shrunk write args must be a JSON object' }
	}
	// big edit shrinks both sides, keeps replace_all
	big_edit := '{"path":"e.v","old_string":"' + 'a'.repeat(3000) + '","new_string":"' +
		'b'.repeat(3000) + '","replace_all":true}'
	se := shrink_history_args('edit', big_edit)
	assert se.len < big_edit.len
	assert se.contains('"e.v"')
	assert se.contains('"replace_all":true')
	// undecodable payloads pass through (never destroy evidence)
	weird := 'not json at all {{{ ' + 'z'.repeat(5000)
	assert shrink_history_args('write', weird) == weird
}

fn test_approval_detail() {
	assert approval_detail('write', '{"path":"a.v","content":"hello"}') == 'a.v (5 B new content)'
	assert approval_detail('edit', '{"path":"a.v","old_string":"xx","new_string":"yyyy"}') == 'a.v (2 B → 4 B)'
	big := approval_detail('write', '{"path":"b.v","content":"' + 'c'.repeat(3000) + '"}')
	assert big == 'b.v (2.9 KB new content)'
	assert approval_detail('bash', '{"command":"ls"}') == '{"command":"ls"}'
}

fn test_preview_diff() {
	assert preview_diff('a\nb\nc', 'a\nB\nc') == ' a\n-b\n+B\n c'
	assert preview_diff('same', 'same') == ' same'
	assert preview_diff('', 'new') == '+new'
	// big replacements cap with a trailer, never flood the transcript
	mut olds := []string{}
	mut news := []string{}
	for i in 0 .. 100 {
		olds << 'old ${i}'
		news << 'new ${i}'
	}
	d := preview_diff(olds.join('\n'), news.join('\n'))
	assert d.split_into_lines().len == 61
	assert d.contains('more lines')
	assert d.starts_with('-old 0')
}

fn test_write_preview_body() {
	d := tmp_dir()
	p := d + '/w.txt'
	os.write_file(p, 'hello') or { panic(err) }
	assert write_preview_body('{"path":"${p}"}', 'fb') == 'hello'
	assert write_preview_body('{"path":"${d}/missing.txt"}', 'fb') == 'fb'
	assert write_preview_body('{}', 'fb') == 'fb'
	bin := d + '/b.bin'
	os.write_file(bin, 'a\x00b') or { panic(err) }
	assert write_preview_body('{"path":"${bin}"}', 'fb') == 'fb'
	empty := d + '/e.txt'
	os.write_file(empty, '') or { panic(err) }
	assert write_preview_body('{"path":"${empty}"}', 'fb') == '(empty file)'
}

fn test_tool_category() {
	assert tool_category('bash') == 'command'
	assert tool_category('edit') == 'edit'
	assert tool_category('write') == 'edit'
	assert tool_category('read') == 'read'
	assert tool_category('glob') == 'tool'
	assert tool_category('question') == 'tool'
	assert tool_category('mcp__x') == 'tool'
}

fn test_generic_tool_summary() {
	assert generic_tool_summary('weird', '{}') == 'weird'
	assert generic_tool_summary('list', '{"path":"src"}') == 'list [path=src]'
	assert generic_tool_summary('mcp__gh__search', '{"q":"vlang"}') == 'mcp__gh__search [q=vlang]'
	assert generic_tool_summary('big', '{"a":"' + 'x'.repeat(200) + '"}').runes().len == 80
}
