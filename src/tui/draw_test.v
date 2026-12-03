module tui

fn test_parse_git_head() {
	assert parse_git_head('ref: refs/heads/master\n') == 'master'
	assert parse_git_head('ref: refs/heads/feat/x\n') == 'x'
	assert parse_git_head('abc1234def5678\n') == 'abc1234'
	assert parse_git_head('') == ''
}
