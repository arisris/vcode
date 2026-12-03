module tui

import config

fn test_perm_lines_render_all_tools() {
	lines := perm_lines(config.Config{})
	assert lines.len == config.perm_tools.len
	assert lines[0].starts_with('read   ')
	assert lines[0].contains('allow')
	// mutating tools show ask
	for ln in lines {
		if ln.starts_with('bash') || ln.starts_with('write') || ln.starts_with('edit') {
			assert ln.contains('ask')
		}
	}
}

fn test_perm_lines_reflect_change() {
	mut c := config.Config{}
	assert c.set_perm('read', 'deny')
	lines := perm_lines(c)
	assert lines[0].contains('deny')
}

fn test_perm_tool_at_clamped() {
	assert perm_tool_at(0) == 'read'
	assert perm_tool_at(6) == 'list'
	assert perm_tool_at(-3) == 'read'
	assert perm_tool_at(99) == 'list'
}

fn test_prev_policy_cycles_back() {
	assert prev_policy('deny') == 'ask'
	assert prev_policy('ask') == 'allow'
	assert prev_policy('allow') == 'deny'
}
