module tui

// helper: plain text of rendered rows, newline-joined
fn md_plain(text string, w int) string {
	mut out := []string{}
	for l in render_markdown(text, w) {
		out << l.plain()
	}
	return out.join('\n')
}

fn md_all_bold(lines []MdLine) bool {
	for l in lines {
		for sp in l.spans {
			if sp.text.trim_space() != '' && !sp.bold {
				return false
			}
		}
	}
	return true
}

fn test_markdown_plain_paragraph_roundtrip() {
	assert md_plain('hello world', 40) == 'hello world'
	assert md_plain('', 40) == ''
}

fn test_markdown_inline_styles() {
	lines := render_markdown('a **bold** and `code` end', 40)
	assert lines.len == 1
	mut saw_bold := false
	mut saw_code := false
	for sp in lines[0].spans {
		if sp.text == 'bold' {
			assert sp.bold
			saw_bold = true
		}
		if sp.text == 'code' {
			assert sp.fg == c_md_code
			assert !sp.bold
			saw_code = true
		}
	}
	assert saw_bold
	assert saw_code
	assert lines[0].plain() == 'a bold and code end'
}

fn test_markdown_heading_and_list() {
	lines := render_markdown('# Title\n\n- one\n- two', 40)
	assert lines[0].plain() == 'Title'
	assert md_all_bold([lines[0]])
	assert lines[1].plain() == ''
	assert lines[2].plain() == '• one'
	assert lines[3].plain() == '• two'
}

fn test_markdown_ordered_list_keeps_number() {
	lines := render_markdown('1. first\n2. second', 40)
	assert lines[0].plain() == '1. first'
	assert lines[1].plain() == '2. second'
}

fn test_markdown_code_fence() {
	text := '```v\nfn main() {}\n```'
	plain := md_plain(text, 40)
	assert plain.contains('╭─ v')
	assert plain.contains('│ fn main() {}')
	assert plain.contains('╰─')
	assert !plain.contains('```')
}

fn test_markdown_unterminated_fence_streams_as_code() {
	// mid-stream: closing fence has not arrived yet
	plain := md_plain('```sh\necho hi', 40)
	assert plain.contains('│ echo hi')
}

fn test_markdown_unterminated_bold_streams_bold() {
	lines := render_markdown('hello **wor', 40)
	assert lines.len == 1
	assert lines[0].plain() == 'hello wor'
	mut tail_bold := false
	for sp in lines[0].spans {
		if sp.text == 'wor' {
			assert sp.bold
			tail_bold = true
		}
	}
	assert tail_bold
}

fn test_markdown_wraps_at_word_boundary() {
	text := 'the quick brown fox jumps over the lazy dog'
	lines := render_markdown(text, 20)
	assert lines.len > 1
	for l in lines {
		assert l.plain().runes().len <= 20
	}
	for l in lines {
		assert !l.plain().starts_with(' ')
		assert !l.plain().ends_with(' ')
	}
}

fn test_markdown_table_rows_align() {
	text := '| name | qty |\n| --- | --- |\n| apple | 3 |'
	lines := render_markdown(text, 40)
	assert lines.len == 3
	assert lines[0].plain().contains('name')
	assert lines[0].plain().contains('│')
	assert lines[1].plain().contains('─┼─')
	assert lines[2].plain().contains('apple')
	// every rendered row has the same visual width (aligned columns)
	width := lines[0].plain().runes().len
	assert lines[1].plain().runes().len == width
	assert lines[2].plain().runes().len == width
}

fn test_markdown_link_shows_label_and_url() {
	assert md_plain('see [docs](https://x.dev)', 40) == 'see docs (https://x.dev)'
}

fn test_markdown_snake_case_not_italic() {
	assert md_plain('call some_var_name here', 40) == 'call some_var_name here'
}

fn test_markdown_quote_and_hr() {
	lines := render_markdown('> noted\n\n---', 40)
	assert lines[0].plain() == '│ noted'
	assert lines[2].plain() == '─'.repeat(24)
}
