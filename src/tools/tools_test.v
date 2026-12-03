module tools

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
	r2 := execute('question', '{"question":"Go or stay?"}')
	assert !r2.is_error
	assert r2.output.contains('QUESTION FOR USER')
	assert r2.output.contains('Go or stay?')
	r3 := execute('question', '{"questions":[{"header":"Scope","question":"A?"},{"question":"B?"}]}')
	assert !r3.is_error
	assert r3.output.contains('1. Scope: A?')
	assert r3.output.contains('2. B?')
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
