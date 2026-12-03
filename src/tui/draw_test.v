module tui

fn test_parse_git_head() {
	assert parse_git_head('ref: refs/heads/master\n') == 'master'
	assert parse_git_head('ref: refs/heads/feat/x\n') == 'x'
	assert parse_git_head('abc1234def5678\n') == 'abc1234'
	assert parse_git_head('') == ''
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
