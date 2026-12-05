module tui

fn test_parse_git_head() {
	assert parse_git_head('ref: refs/heads/master\n') == 'master'
	assert parse_git_head('ref: refs/heads/feat/x\n') == 'x'
	assert parse_git_head('abc1234def5678\n') == 'abc1234'
	assert parse_git_head('') == ''
}

fn test_wrap_words_breaks_on_spaces() {
	lines := wrap_words('the quick brown fox jumps', 12)
	assert lines.len > 1
	for l in lines {
		assert l.runes().len <= 12
	}
	assert lines.join(' ').replace('  ', ' ') == 'the quick brown fox jumps'
	// a single overlong word still breaks hard instead of overflowing
	long := wrap_words('supercalifragilistic', 8)
	assert long.len == 3
	assert long.join('') == 'supercalifragilistic'
	// explicit newlines are preserved as separate lines
	assert wrap_words('a\nb', 40) == ['a', 'b']
}

fn test_empty_center_y() {
	// h=24, input_h=4 → avail 1..22 (22 rows), y = 1 + (22-4)/2 = 10
	assert empty_center_y(24, 4) == 10
	// larger box stays centered
	assert empty_center_y(24, 6) == 9
	// too short → bottom fallback, never above row 1
	assert empty_center_y(12, 10) == 1
	assert empty_center_y(10, 20) == 10 - 1 - 20
}
