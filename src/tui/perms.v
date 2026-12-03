module tui

import config

// perm_name_w is the padding width for tool names (longest tool + 1).
fn perm_name_w() int {
	mut w := 0
	for t in config.perm_tools {
		if t.len > w {
			w = t.len
		}
	}
	return w + 1
}

// perm_rule_summary shortens a tool's rule list for the modal row:
// `[N rules: pat1, pat2]` capped at two patterns.
fn perm_rule_summary(pats []string) string {
	if pats.len == 0 {
		return ''
	}
	shown := if pats.len > 2 { pats[..2] } else { pats }
	mut s := '[${pats.len} rule(s): ${shown.join(', ')}'
	if pats.len > 2 {
		s += ', …'
	}
	return s + ']'
}

// perm_lines renders the /perms modal rows: one tool per row with its
// current policy plus a hint. Names are padded so policies align; tools
// with granular rules show a rule summary suffix.
fn perm_lines(cfg config.Config) []string {
	mut out := []string{}
	w := perm_name_w()
	for t in config.perm_tools {
		desc := config.perm_descs[t] or { '' }
		mut line := '${t + ' '.repeat(w - t.len)}${cfg.policy_for(t)}   ${desc}'
		pats := cfg.rules[t] or { []string{} }
		if pats.len > 0 {
			line += '  ' + perm_rule_summary(pats)
		}
		out << line
	}
	return out
}

// perm_tool_at maps a modal row index to its tool name (clamped).
fn perm_tool_at(idx int) string {
	mut i := idx
	if i < 0 {
		i = 0
	}
	if i >= config.perm_tools.len {
		i = config.perm_tools.len - 1
	}
	return config.perm_tools[i]
}

// perm_cycle moves the selected tool one policy step and persists to
// vcode.json. Both cfg copies are updated (workers are forked from
// app.cfg, the running turn reads ag.cfg), then the modal rows refresh.
fn (mut app App) perm_cycle(dir int) {
	if app.modal.tag != 'perms' {
		return
	}
	tool := perm_tool_at(app.modal.sel)
	cur := app.cfg.policy_for(tool)
	next := if dir < 0 { prev_policy(cur) } else { config.next_policy(cur) }
	app.cfg.set_perm(tool, next)
	app.ag.cfg.set_perm(tool, next)
	app.cfg.save()
	app.save_current()
	app.modal.lines = perm_lines(app.cfg)
	app.status = '${tool}: ${next} (saved to vcode.json)'
	app.follow = true
}

// prev_policy cycles deny -> ask -> allow -> deny (reverse of next_policy).
fn prev_policy(cur string) string {
	return match cur {
		'deny' { 'ask' }
		'ask' { 'allow' }
		else { 'deny' }
	}
}
