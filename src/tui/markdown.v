module tui

import term.ui

// Markdown rendering for assistant replies. The drawer builds plain lines for
// selection/clipboard plus an optional styled line (spans) per drawn row.
// Spans concatenate back to the exact plain text, so mouse mapping and copy
// keep working; only the paint path differs.
//
// Streaming safety: the parser never trusts structure to be complete. An
// unterminated fence renders the rest as code, an unterminated `**`/`` ` ``
// styles to end of line, and odd input at a buffer boundary degrades to
// literal text instead of panicking.

struct MdSpan {
mut:
	text string
	fg   ui.Color
	bold bool
}

struct MdLine {
mut:
	spans []MdSpan
}

// plain is the unstyled row text (selection, copy, tool-head row mapping).
fn (l &MdLine) plain() string {
	mut s := ''
	for sp in l.spans {
		s += sp.text
	}
	return s
}

fn md_span(text string, fg ui.Color, bold bool) MdSpan {
	return MdSpan{
		text: text
		fg:   fg
		bold: bold
	}
}

fn spans_plain_len(spans []MdSpan) int {
	mut n := 0
	for sp in spans {
		n += sp.text.runes().len
	}
	return n
}

fn force_bold(spans []MdSpan) []MdSpan {
	mut out := []MdSpan{cap: spans.len}
	for sp in spans {
		out << MdSpan{
			text: sp.text
			fg:   sp.fg
			bold: true
		}
	}
	return out
}

fn truncate_spans(spans []MdSpan, max int) []MdSpan {
	mut out := []MdSpan{}
	mut used := 0
	for sp in spans {
		if used >= max {
			break
		}
		mut buf := []rune{}
		for ch in sp.text.runes() {
			if used >= max {
				break
			}
			buf << ch
			used++
		}
		if buf.len > 0 {
			out << MdSpan{
				text: buf.string()
				fg:   sp.fg
				bold: sp.bold
			}
		}
	}
	return out
}

// ---- inline styling ----

struct InlineBuilder {
mut:
	out []MdSpan
	buf []rune
	fg  ui.Color
}

fn (mut b InlineBuilder) flush() {
	if b.buf.len > 0 {
		b.out << md_span(b.buf.string(), b.fg, false)
		b.buf = []rune{}
	}
}

fn (mut b InlineBuilder) emit(text string, fg ui.Color, bold bool) {
	b.flush()
	if text != '' {
		b.out << md_span(text, fg, bold)
	}
}

fn md_find(rs []rune, start int, ch rune) int {
	mut i := start
	for i < rs.len {
		if rs[i] == ch {
			return i
		}
		i++
	}
	return -1
}

fn md_is_word(ch rune) bool {
	return (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || (ch >= `0` && ch <= `9`)
		|| ch == `_`
}

// parse_inline styles one logical line: `code`, **bold**, *italic*, [links](url).
fn parse_inline(s string, fg ui.Color) []MdSpan {
	mut b := InlineBuilder{ fg: fg }
	rs := s.runes()
	mut i := 0
	for i < rs.len {
		ch := rs[i]
		if ch == `\\` && i + 1 < rs.len {
			b.buf << rs[i + 1]
			i += 2
			continue
		}
		if ch == `\`` {
			j := md_find(rs, i + 1, `\``)
			if j >= 0 {
				b.emit(rs[i + 1..j].string(), c_md_code, false)
				i = j + 1
				continue
			}
			// streaming: closing backtick has not arrived yet
			b.emit(rs[i + 1..].string(), c_md_code, false)
			i = rs.len
			continue
		}
		if (ch == `*` || ch == `_`) && i + 1 < rs.len && rs[i + 1] == ch {
			j := md_find(rs, i + 2, ch)
			if j >= 0 {
				b.emit(rs[i + 2..j].string(), c_bright, true)
				i = j + 2
				continue
			}
			b.emit(rs[i + 2..].string(), c_bright, true)
			i = rs.len
			continue
		}
		if ch == `*` || ch == `_` {
			// single emphasis; `_` must sit on word boundaries so
			// snake_case is never eaten
			prev_ok := i == 0 || !md_is_word(rs[i - 1])
			if prev_ok {
				j := md_find(rs, i + 1, ch)
				if j >= 0 && (j + 1 >= rs.len || !md_is_word(rs[j + 1])) {
					b.emit(rs[i + 1..j].string(), c_md_ital, false)
					i = j + 1
					continue
				}
			}
			b.buf << ch
			i++
			continue
		}
		if ch == `[` {
			jp := md_find(rs, i + 1, `]`)
			if jp >= 0 && jp + 1 < rs.len && rs[jp + 1] == `(` {
				ke := md_find(rs, jp + 2, `)`)
				if ke >= 0 {
					label := rs[i + 1..jp].string()
					url := rs[jp + 2..ke].string()
					b.emit(label, c_mention, false)
					if url != '' && url != label {
						b.emit(' (${url})', c_dim, false)
					}
					i = ke + 1
					continue
				}
			}
			b.buf << ch
			i++
			continue
		}
		b.buf << ch
		i++
	}
	b.flush()
	return b.out
}

// ---- wrapping ----

struct MdRun {
	ch   rune
	fg   ui.Color
	bold bool
}

fn md_flatten(spans []MdSpan) []MdRun {
	mut runs := []MdRun{}
	for sp in spans {
		for ch in sp.text.runes() {
			runs << MdRun{
				ch:   ch
				fg:   sp.fg
				bold: sp.bold
			}
		}
	}
	return runs
}

fn runs_equal_style(a MdRun, b MdRun) bool {
	return a.fg.r == b.fg.r && a.fg.g == b.fg.g && a.fg.b == b.fg.b && a.bold == b.bold
}

fn md_runs_to_spans(runs []MdRun) []MdSpan {
	mut out := []MdSpan{}
	if runs.len == 0 {
		return out
	}
	mut buf := []rune{cap: runs.len}
	mut fg := runs[0].fg
	mut bold := runs[0].bold
	for r in runs {
		if !runs_equal_style(MdRun{ ch: ` `, fg: fg, bold: bold }, r) {
			out << md_span(buf.string(), fg, bold)
			buf = []rune{cap: runs.len}
			fg = r.fg
			bold = r.bold
		}
		buf << r.ch
	}
	if buf.len > 0 {
		out << md_span(buf.string(), fg, bold)
	}
	return out
}

// wrap_runs breaks styled runs at word boundaries to width w. hanging indents
// continuation lines (list items, blockquotes) so text stays aligned.
fn wrap_runs(runs []MdRun, width int, hanging int) []MdLine {
	mut w := width
	if w < 4 {
		w = 4
	}
	mut out := []MdLine{}
	if runs.len == 0 {
		out << MdLine{}
		return out
	}
	mut start := 0
	mut first := true
	for start < runs.len {
		indent := if first { 0 } else { hanging }
		mut avail := w - indent
		if avail < 4 {
			avail = 4
		}
		mut end := start + avail
		if end >= runs.len {
			end = runs.len
		} else {
			// prefer the last space inside this window
			mut sp := -1
			mut k := end - 1
			for k > start {
				if runs[k].ch == ` ` {
					sp = k
					break
				}
				k--
			}
			if sp > start {
				end = sp
			}
		}
		mut spans := []MdSpan{}
		if indent > 0 {
			spans << md_span(' '.repeat(indent), c_bright, false)
		}
		spans << md_runs_to_spans(runs[start..end])
		out << MdLine{ spans: spans }
		first = false
		mut nxt := end
		if nxt < runs.len && runs[nxt].ch == ` ` {
			nxt++
		}
		start = nxt
	}
	return out
}

// ---- block styling ----

struct ListItem {
	depth  int
	marker string
	body   string
}

fn parse_list_item(line string) ?ListItem {
	rs := line.runes()
	mut d := 0
	for d < rs.len && (rs[d] == ` ` || rs[d] == `\t`) {
		d++
	}
	if d >= rs.len {
		return none
	}
	rest := rs[d..].string()
	if rest.len >= 2 && (rest[0] == `-` || rest[0] == `*` || rest[0] == `+`) && rest[1] == ` ` {
		return ListItem{
			depth:  d
			marker: '•'
			body:   rest[2..]
		}
	}
	mut n := 0
	for n < rest.len && rest[n] >= `0` && rest[n] <= `9` {
		n++
	}
	if n > 0 && n + 1 < rest.len && (rest[n] == `.` || rest[n] == `)`) && rest[n + 1] == ` ` {
		return ListItem{
			depth:  d
			marker: rest[..n + 1]
			body:   rest[n + 2..]
		}
	}
	return none
}

fn fence_open(t string) (u8, string) {
	if t.len >= 3 && (t.starts_with('```') || t.starts_with('~~~')) {
		ch := t[0]
		mut n := 0
		for n < t.len && t[n] == ch {
			n++
		}
		if n >= 3 {
			return ch, t[n..].trim_space()
		}
	}
	return u8(0), ''
}

fn is_fence_close(t string, ch u8) bool {
	if t.len < 3 || t[0] != ch {
		return false
	}
	mut n := 0
	for n < t.len && t[n] == ch {
		n++
	}
	return n >= 3 && t[n..].trim_space() == ''
}

fn heading_level(t string) int {
	mut n := 0
	for n < t.len && t[n] == `#` {
		n++
	}
	if n == 0 || n > 6 {
		return 0
	}
	if n < t.len && t[n] != ` ` {
		return 0
	}
	return n
}

fn is_hr(t string) bool {
	mut count := 0
	for ch in t.runes() {
		if ch == `-` || ch == `*` || ch == `_` {
			count++
		} else if ch != ` ` && ch != `\t` {
			return false
		}
	}
	return count >= 3
}

fn expand_tabs(s string) string {
	return s.replace('\t', '    ')
}

fn md_code_block(code []string, lang string, w int) []MdLine {
	mut out := []MdLine{}
	label := if lang != '' { lang } else { 'code' }
	mut top := []MdSpan{}
	top << md_span('  ╭─ ', c_dim, false)
	top << md_span(label, c_tool, false)
	out << MdLine{ spans: top }
	for line in code {
		t := expand_tabs(line)
		if t == '' {
			out << MdLine{ spans: [md_span('  │', c_dim, false)] }
			continue
		}
		for part in wrap(t, w - 4) {
			out << MdLine{ spans: [md_span('  │ ', c_dim, false), md_span(part, c_md_code, false)] }
		}
	}
	out << MdLine{ spans: [md_span('  ╰─', c_dim, false)] }
	return out
}

fn is_table_sep(t string) bool {
	if t == '' || !t.contains('-') {
		return false
	}
	for ch in t.runes() {
		if ch != `|` && ch != `-` && ch != `:` && ch != ` ` && ch != `\t` {
			return false
		}
	}
	return true
}

fn split_table_row(line string) []string {
	mut t := line.trim_space()
	if t.starts_with('|') {
		t = t[1..]
	}
	if t.ends_with('|') {
		t = t[..t.len - 1]
	}
	parts := t.split('|')
	mut out := []string{cap: parts.len}
	for p in parts {
		out << p.trim_space()
	}
	return out
}

fn table_cell_spans(cell string, width int, fg ui.Color, bold bool) []MdSpan {
	mut spans := parse_inline(cell, fg)
	if bold {
		spans = force_bold(spans)
	}
	mut l := spans_plain_len(spans)
	if l > width {
		spans = truncate_spans(spans, width - 1)
		spans << md_span('…', fg, bold)
		l = width
	}
	if l < width {
		spans << md_span(' '.repeat(width - l), fg, false)
	}
	return spans
}

fn table_row(cells []string, widths []int, fg ui.Color, bold bool) MdLine {
	mut spans := []MdSpan{}
	for c in 0 .. widths.len {
		if c > 0 {
			spans << md_span(' │ ', c_dim, false)
		}
		cell := if c < cells.len { cells[c] } else { '' }
		spans << table_cell_spans(cell, widths[c], fg, bold)
	}
	return MdLine{ spans: spans }
}

fn render_table(rows [][]string, w int) []MdLine {
	if rows.len == 0 {
		return []MdLine{}
	}
	mut ncols := 0
	for r in rows {
		if r.len > ncols {
			ncols = r.len
		}
	}
	if ncols == 0 {
		return []MdLine{}
	}
	mut widths := []int{len: ncols, init: 3}
	for r in rows {
		for c, cell in r {
			l := spans_plain_len(parse_inline(cell, c_bright))
			if l > widths[c] {
				widths[c] = l
			}
		}
	}
	mut total := 3 * (ncols - 1)
	for x in widths {
		total += x
	}
	for total > w {
		mut mi := 0
		for c in 1 .. ncols {
			if widths[c] > widths[mi] {
				mi = c
			}
		}
		if widths[mi] <= 4 {
			break
		}
		widths[mi]--
		total--
	}
	mut out := []MdLine{}
	out << table_row(rows[0], widths, c_head, true)
	mut rule := []MdSpan{}
	for c in 0 .. ncols {
		if c > 0 {
			rule << md_span('─┼─', c_dim, false)
		}
		rule << md_span('─'.repeat(widths[c]), c_dim, false)
	}
	out << MdLine{ spans: rule }
	for r in rows[1..] {
		out << table_row(r, widths, c_bright, false)
	}
	return out
}

// render_markdown turns markdown into styled rows already wrapped to w.
fn render_markdown(text string, width int) []MdLine {
	mut w := width
	if w < 8 {
		w = 8
	}
	mut out := []MdLine{}
	raw := text.split_into_lines()
	mut i := 0
	for i < raw.len {
		line := raw[i]
		trimmed := line.trim_space()
		if trimmed == '' {
			out << MdLine{}
			i++
			continue
		}
		fch, lang := fence_open(trimmed)
		if fch != 0 {
			mut j := i + 1
			mut code := []string{}
			for j < raw.len {
				if is_fence_close(raw[j].trim_space(), fch) {
					j++
					break
				}
				code << raw[j]
				j++
			}
			for ml in md_code_block(code, lang, w) {
				out << ml
			}
			i = j
			continue
		}
		lvl := heading_level(trimmed)
		if lvl > 0 {
			txt := trimmed[lvl..].trim_space()
			for ml in wrap_runs(md_flatten(force_bold(parse_inline(txt, c_head))), w, 0) {
				out << ml
			}
			i++
			continue
		}
		if is_hr(trimmed) {
			mut n := w
			if n > 24 {
				n = 24
			}
			out << MdLine{ spans: [md_span('─'.repeat(n), c_dim, false)] }
			i++
			continue
		}
		if trimmed.starts_with('>') {
			mut body := trimmed
			for body.starts_with('>') {
				body = body[1..].trim_left(' ')
			}
			mut spans := []MdSpan{}
			spans << md_span('│ ', c_dim, false)
			for sp in parse_inline(body, c_dim) {
				spans << sp
			}
			for ml in wrap_runs(md_flatten(spans), w, 2) {
				out << ml
			}
			i++
			continue
		}
		if trimmed.contains('|') && i + 1 < raw.len && is_table_sep(raw[i + 1].trim_space()) {
			mut rows := [][]string{}
			rows << split_table_row(line)
			mut j := i + 2
			for j < raw.len && raw[j].contains('|') && raw[j].trim_space() != '' {
				rows << split_table_row(raw[j])
				j++
			}
			for ml in render_table(rows, w) {
				out << ml
			}
			i = j
			continue
		}
		if li := parse_list_item(line) {
			mut spans := []MdSpan{}
			if li.depth > 0 {
				spans << md_span(' '.repeat(li.depth), c_bright, false)
			}
			spans << md_span(li.marker, c_tool, false)
			spans << md_span(' ', c_bright, false)
			for sp in parse_inline(li.body, c_bright) {
				spans << sp
			}
			hanging := li.depth + li.marker.runes().len + 1
			for ml in wrap_runs(md_flatten(spans), w, hanging) {
				out << ml
			}
			i++
			continue
		}
		// paragraph
		for ml in wrap_runs(md_flatten(parse_inline(line, c_bright)), w, 0) {
			out << ml
		}
		i++
	}
	// trailing blank rows would double up with the separator the drawer adds
	for out.len > 1 && out.last().spans.len == 0 {
		out.pop()
	}
	return out
}
