module agent

import os

// with_tmpdir creates a temp dir, cd's into it for the test, and restores.
fn with_tmpdir(f fn (string)) {
	base := os.join_path(os.vtmp_dir(), 'vcode_custom_test')
	os.rmdir_all(base) or {}
	os.mkdir_all(base) or { panic('mkdir ${base}: ${err}') }
	old := os.getwd()
	os.chdir(base) or { panic('chdir: ${err}') }
	f(base)
	os.chdir(old) or {}
	os.rmdir_all(base) or {}
}

fn test_load_agents_md_empty() {
	with_tmpdir(fn (_ string) {
		assert load_agents_md() == ''
	})
}

fn test_load_agents_md_project_only() {
	with_tmpdir(fn (_ string) {
		os.write_file('AGENTS.md', 'Be terse.') or { panic(err.msg()) }
		assert load_agents_md() == 'Be terse.'
	})
}

fn test_load_custom_commands_from_cwd() {
	with_tmpdir(fn (_ string) {
		os.mkdir_all('agents') or { panic(err.msg()) }
		os.write_file('agents/review.md', 'Review this: {{args}}') or { panic(err.msg()) }
		cmds := load_custom_commands()
		assert cmds.len == 1
		assert cmds[0].name == 'review'
		assert cmds[0].source == 'cwd'
		assert cmds[0].content == 'Review this: {{args}}'
		found := find_custom_command('/review') or { panic('not found') }
		assert found.name == 'review'
		assert expand_command(found, 'src/main.v') == 'Review this: src/main.v'
	})
}

fn test_custom_command_ignores_bad_names() {
	with_tmpdir(fn (_ string) {
		os.mkdir_all('commands') or { panic(err.msg()) }
		os.write_file('commands/ok-name.md', 'fine {{ARGS}}') or { panic(err.msg()) }
		os.write_file('commands/with space.md', 'skip me') or { panic(err.msg()) }
		os.write_file('commands/UPPER.md', 'shout \$ARGS') or { panic(err.msg()) }
		cmds := load_custom_commands()
		mut names := cmds.map(it.name)
		names.sort()
		assert names == ['ok-name', 'upper']
		assert expand_command(cmds[0], 'x') != ''
	})
}

fn test_expand_command_appends_without_placeholder() {
	with_tmpdir(fn (_ string) {
		os.mkdir_all('commands') or { panic(err.msg()) }
		os.write_file('commands/plan.md', 'Make a plan.') or { panic(err.msg()) }
		found := find_custom_command('plan') or { panic('not found') }
		assert expand_command(found, 'add auth') == 'Make a plan.\nadd auth'
		assert expand_command(found, '') == 'Make a plan.'
	})
}

fn test_find_custom_command_missing() {
	with_tmpdir(fn (_ string) {
		if _ := find_custom_command('nope') {
			assert false, 'should be none'
		}
		if _ := find_custom_command('') {
			assert false, 'should be none'
		}
	})
}
