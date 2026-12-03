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

fn test_definitions_for_filters_and_subagent() {
	base := definitions()
	assert base.len == 7
	ro := definitions_for(false, ['read', 'glob', 'grep', 'list'])
	assert ro.len == 4
	for t in ro {
		assert t.name != 'subagent'
	}
	with_sub := definitions_for(true, [])
	assert with_sub.len == 8
	assert with_sub.last().name == 'subagent'
	ro_sub := definitions_for(true, ['read', 'glob', 'grep', 'list'])
	assert ro_sub.len == 5
	assert ro_sub.last().name == 'subagent'
	assert allows(['read'], 'read') == true
	assert allows(['read'], 'write') == false
	assert allows([], 'bash') == true
	assert allows([], 'subagent') == false
}
