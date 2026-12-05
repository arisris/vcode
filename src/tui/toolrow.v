module tui

import term.ui
import tools

// Tool transcript rows (opencode v2 approach). Consecutive tool calls in one
// turn collapse into a single activity-group row (`+ 2 reads`,
// `+ 3 commands, 1 edit`) that expands on click to per-tool rows. The row
// text comes from tools.tool_summary (never raw JSON); the glyph/color comes
// from tool+status below. Completed rows are muted like opencode — color is
// reserved for states: amber while approval is pending, red on failure.

// tool_row_icon is the per-tool glyph. Running/approval rows show no icon
// (the caller prepends the spinner); bash carries its `$` in the text;
// completed write/question/todos render as `# …` BlockTool headers with no
// icon. Generic (incl. MCP) tools use ✓/✕ like opencode's GenericTool.
pub fn tool_row_icon(tool string, status string) string {
	if status == 'running' || status == 'approval' {
		return ''
	}
	return match tool {
		'read' { '→' }
		'glob', 'grep' { '✱' }
		'webfetch' { '%' }
		'edit' { '←' }
		'write' {
			if status == 'ok' { '' } else { '←' }
		}
		'question' {
			if status == 'answered' { '' } else { '→' }
		}
		'todowrite' {
			if status == 'ok' { '' } else { '⚙' }
		}
		'subagent' {
			if status == 'ok' { '✓' } else { '│' }
		}
		'bash' { '' }
		else {
			if status == 'ok' || status == 'answered' {
				'✓'
			} else if status == 'failed' {
				'✕'
			} else {
				'○'
			}
		}
	}
}

// tool_row_color reserves color for states (opencode parity): amber while
// the approval card is up, red on failure, muted otherwise. Denied rows stay
// dim — term.ui has no strikethrough attribute, so ○ + dim is the faithful
// approximation. Shell commands render bright like opencode's `$ cmd`.
pub fn tool_row_color(tool string, status string) ui.Color {
	return match status {
		'failed' { c_err }
		'approval' { c_tool }
		'denied', 'cancelled' { c_dim }
		'running' { c_dim }
		else {
			if tool == 'bash' { c_bright } else { c_dim }
		}
	}
}

// tool_row_text adjusts the stored summary for terminal states (opencode
// BlockTool headers): completed writes/todos and answered questions show
// `# …` headers instead of the pending verb. Legacy blocks (no tool name)
// fall back to their stored raw head.
pub fn tool_row_text(b Block) string {
	if b.tool == '' {
		return b.head
	}
	if b.tool == 'write' && b.status == 'ok' {
		if b.head.starts_with('Write ') {
			return '# Wrote ' + b.head[6..]
		}
		return '# Wrote'
	}
	if b.tool == 'question' && b.status == 'answered' {
		return '# Questions'
	}
	if b.tool == 'todowrite' && b.status == 'ok' {
		return '# Todos'
	}
	if b.tool == 'todowrite' && b.status == 'failed' {
		return 'Todo update failed'
	}
	return b.head
}

// is_block_tool reports rows whose body stays visible while the group is
// open (opencode BlockTool parity): completed todos and answered questions.
// Edit/write diffs are covered separately by is_diff_tool_name.
pub fn is_block_tool(b Block) bool {
	return (b.tool == 'todowrite' && b.status == 'ok') ||
		(b.tool == 'question' && b.status == 'answered')
}

// is_group_member reports whether a block belongs to activity grouping
// (legacy blocks without a tool name render solo, as before).
pub fn is_group_member(b Block) bool {
	return b.kind == 'tool' && b.tool != ''
}

// group_is_active reports whether any member is still working (running or
// awaiting approval); the group header spins while this is true and finished
// members only enter the summary counts.
pub fn group_is_active(blocks []Block) bool {
	for b in blocks {
		if b.status == 'running' || b.status == 'approval' {
			return true
		}
	}
	return false
}

// group_summary counts finished members by opencode category
// (`N command(s), N edit(s), N read(s), N tool(s)`), skipping active ones.
// Callers fall back to the first active member's pending text when empty.
pub fn group_summary(blocks []Block) string {
	mut n_cmd := 0
	mut n_edit := 0
	mut n_read := 0
	mut n_tool := 0
	for b in blocks {
		if b.status == 'running' || b.status == 'approval' {
			continue
		}
		match tools.tool_category(b.tool) {
			'command' { n_cmd++ }
			'edit' { n_edit++ }
			'read' { n_read++ }
			else { n_tool++ }
		}
	}
	mut parts := []string{}
	if n_cmd > 0 {
		parts << count_word(n_cmd, 'command')
	}
	if n_edit > 0 {
		parts << count_word(n_edit, 'edit')
	}
	if n_read > 0 {
		parts << count_word(n_read, 'read')
	}
	if n_tool > 0 {
		parts << count_word(n_tool, 'tool')
	}
	return parts.join(', ')
}

// count_word formats one `N name(s)` summary segment.
fn count_word(n int, name string) string {
	s := if n == 1 { '' } else { 's' }
	return '${n} ${name}${s}'
}

// group_title is the header text: the finished-member summary, or the first
// active member's pending row text while everything still runs.
pub fn group_title(blocks []Block) string {
	raw := group_summary(blocks)
	if raw != '' {
		return raw
	}
	for b in blocks {
		if b.status == 'running' || b.status == 'approval' {
			return b.head
		}
	}
	return '…'
}
