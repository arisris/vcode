module tui

import term.ui

// Diff view + pretty transcript.
//
// Tool results from edit/write rarely carry structure, so the transcript
// renders them as a simple inline diff: body lines starting with '+'/'-'
// become add/del rows, '@@' hunks and '---'/'+++' file headers become meta
// rows, everything else stays context. Long bodies are capped in both
// states; the existing tool-head click (toggle_tool_at) expands/collapses,
// so no new mouse plumbing was needed.

// diff_collapsed_lines caps the inline preview shown under a collapsed
// diff-tool head; diff_open_lines caps the expanded body.
pub const diff_collapsed_lines = 8
pub const diff_open_lines = 60

pub enum DiffKind {
	ctx
	add
	del
	hunk
}

pub struct DiffLine {
pub:
	text string
	kind DiffKind
}

// is_diff_tool_name reports whether a tool renders its body as a diff
// (edit/write results). Prefer this over the head-sniffing is_diff_tool:
// heads are now opencode-style summaries (`✓ edit path`), so prefix
// matching on them is legacy-only.
pub fn is_diff_tool_name(tool string) bool {
	return tool == 'edit' || tool == 'write'
}

// is_diff_tool reports whether a tool head should render its body as a
// diff (edit/write results). Matching is prefix-based on the
// legacy '<tool>(<args>)' head format; new blocks carry Block.tool and
// should use is_diff_tool_name instead.
pub fn is_diff_tool(head string) bool {
	return head.starts_with('edit(') || head.starts_with('write(')
}

// classify_diff_line marks one raw body line. '---'/'+++' are file headers
// (meta), not deletions/additions, so they must be checked first.
pub fn classify_diff_line(line string) DiffKind {
	if line.starts_with('@@') || line.starts_with('---') || line.starts_with('+++') {
		return .hunk
	}
	if line.starts_with('+') {
		return .add
	}
	if line.starts_with('-') {
		return .del
	}
	return .ctx
}

// diff_texts builds a minimal line diff between old_text and new_text:
// common leading/trailing lines stay context, the middle old lines are
// deletions and the middle new lines are additions. Pure function — no
// terminal state, safe to unit test. Output is capped at max_lines
// (<=0 falls back to diff_open_lines) with a hunk trailer noting the cut.
pub fn diff_texts(old_text string, new_text string, max_lines int) []DiffLine {
	mut cap_n := max_lines
	if cap_n <= 0 {
		cap_n = diff_open_lines
	}
	old_lines := old_text.split_into_lines()
	new_lines := new_text.split_into_lines()
	mut pre := 0
	for pre < old_lines.len && pre < new_lines.len && old_lines[pre] == new_lines[pre] {
		pre++
	}
	mut suf := 0
	for suf < old_lines.len - pre && suf < new_lines.len - pre
		&& old_lines[old_lines.len - 1 - suf] == new_lines[new_lines.len - 1 - suf] {
		suf++
	}
	mut out := []DiffLine{}
	for i in 0 .. pre {
		out << DiffLine{ text: ' ' + old_lines[i], kind: .ctx }
	}
	for i in pre .. old_lines.len - suf {
		out << DiffLine{ text: '-' + old_lines[i], kind: .del }
	}
	for i in pre .. new_lines.len - suf {
		out << DiffLine{ text: '+' + new_lines[i], kind: .add }
	}
	for i in new_lines.len - suf .. new_lines.len {
		out << DiffLine{ text: ' ' + new_lines[i], kind: .ctx }
	}
	return cap_diff(out, cap_n, true)
}

// render_tool_body formats a tool block body for the transcript. Diff tools
// (edit/write) get per-line classification; other tools come back as plain
// context lines. open selects the cap: collapsed shows a short preview,
// expanded shows up to diff_open_lines. A hunk trailer counts the hidden
// remainder so the cap is never silent.
pub fn render_tool_body(head string, body string, open bool) []DiffLine {
	limit := if open { diff_open_lines } else { diff_collapsed_lines }
	lines := body.split_into_lines()
	diff_mode := is_diff_tool(head) || is_diff_tool_name(head)
	mut out := []DiffLine{}
	for ln in lines {
		kind := if diff_mode { classify_diff_line(ln) } else { DiffKind.ctx }
		out << DiffLine{ text: ln, kind: kind }
	}
	if out.len == 0 {
		out << DiffLine{ text: '', kind: .ctx }
	}
	return cap_diff(out, limit, open)
}

// cap_diff truncates rows to limit and appends a hunk trailer when rows
// were hidden. open picks the trailer wording (expand hint vs hard cap).
fn cap_diff(rows []DiffLine, limit int, open bool) []DiffLine {
	mut n := limit
	if n < 1 {
		n = 1
	}
	if rows.len <= n {
		return rows
	}
	mut out := rows[..n].clone()
	hidden := rows.len - n
	if open {
		out << DiffLine{ text: '… ${hidden} more lines (capped at ${n})', kind: .hunk }
	} else {
		out << DiffLine{ text: '… ${hidden} more lines — click head to expand', kind: .hunk }
	}
	return out
}

// diff_color maps a diff kind to the existing transcript palette: additions
// reuse the user green, deletions the error red, hunks the tool amber.
pub fn diff_color(kind DiffKind) ui.Color {
	return match kind {
		.add { c_user }
		.del { c_err }
		.hunk { c_tool }
		else { c_dim }
	}
}
