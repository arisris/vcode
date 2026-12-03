module tui

import config

fn test_perm_lines_render_all_tools() {
	lines := perm_lines(config.Config{})
	assert lines.len == config.perm_tools.len
	assert lines.len == 12
	assert lines[0].starts_with('read ')
	assert lines[0].contains('allow')
	// mutating tools show ask
	for ln in lines {
		if ln.starts_with('bash ') || ln.starts_with('write ') || ln.starts_with('edit ')
			|| ln.starts_with('webfetch ') || ln.starts_with('todowrite ')
			|| ln.starts_with('diagnose ') {
			assert ln.contains('ask')
		}
	}
	// policies stay column-aligned across all rows
	for ln in lines {
		pol := ln.split(' ').filter(it != '')
		assert pol[1] == 'allow' || pol[1] == 'ask' || pol[1] == 'deny'
	}
}

fn test_perm_lines_reflect_change() {
	mut c := config.Config{}
	assert c.set_perm('read', 'deny')
	lines := perm_lines(c)
	assert lines[0].contains('deny')
}

fn test_perm_lines_show_rules() {
	mut c := config.Config{}
	lines := perm_lines(c)
	for ln in lines {
		assert !ln.contains('rule(s)')
	}
	assert c.add_rule('bash', 'git *', false)
	assert c.add_rule('bash', 'rm -rf *', true)
	lines2 := perm_lines(c)
	mut found := false
	for ln in lines2 {
		if ln.starts_with('bash ') {
			assert ln.contains('[2 rule(s): git *, !rm -rf *]')
			found = true
		}
	}
	assert found
}

fn test_perm_rule_summary_caps() {
	assert perm_rule_summary([]) == ''
	assert perm_rule_summary(['a']) == '[1 rule(s): a]'
	assert perm_rule_summary(['a', 'b', 'c']) == '[3 rule(s): a, b, …]'
}

fn test_perm_tool_at_clamped() {
	assert perm_tool_at(0) == 'read'
	assert perm_tool_at(6) == 'list'
	assert perm_tool_at(11) == 'diagnose'
	assert perm_tool_at(-3) == 'read'
	assert perm_tool_at(99) == 'diagnose'
}

fn test_prev_policy_cycles_back() {
	assert prev_policy('deny') == 'ask'
	assert prev_policy('ask') == 'allow'
	assert prev_policy('allow') == 'deny'
}
