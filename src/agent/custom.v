module agent

import os

// CustomCommand is a user-defined slash-command loaded from a markdown
// file. The file stem is the command name (`review.md` -> `/review`);
// the body is a prompt template where `{{args}}` (or `$ARGS`) is replaced
// with whatever the user typed after the command.
pub struct CustomCommand {
pub:
	name    string // without leading '/'
	source  string // 'cwd' | 'global'
	path    string
	content string
}

// agents_md_cap bounds how much AGENTS.md text is injected into the
// system prompt (a runaway file must not eat the context window).
const agents_md_cap = 8000

// custom_command_dirs lists the markdown search roots in priority order:
// project-local first (cwd wins over the user-global config dir).
fn custom_command_dirs() []string {
	global := os.join_path(os.home_dir(), '.config', 'vcode')
	return [
		os.join_path(os.getwd(), 'agents'),
		os.join_path(os.getwd(), 'commands'),
		os.join_path(global, 'agents'),
		os.join_path(global, 'commands'),
	]
}

// cmd_name_ok accepts safe command stems: letters, digits, `_`, `-`.
// Anything else (spaces, dots, unicode) is skipped so `/` dispatch and
// the popup stay predictable.
fn cmd_name_ok(name string) bool {
	if name == '' {
		return false
	}
	for ch in name {
		ok := (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || (ch >= `0` && ch <= `9`)
		if !ok && ch != `_` && ch != `-` {
			return false
		}
	}
	return true
}

// load_custom_commands scans agents/ + commands/ in cwd and
// ~/.config/vcode/. First file wins on name clash (project over global).
pub fn load_custom_commands() []CustomCommand {
	mut out := []CustomCommand{}
	mut seen := map[string]bool{}
	dirs := custom_command_dirs()
	for i, dir in dirs {
		source := if i < 2 { 'cwd' } else { 'global' }
		entries := os.ls(dir) or { continue }
		mut files := entries.clone()
		files.sort()
		for f in files {
			if !f.ends_with('.md') {
				continue
			}
			name := f[..f.len - 3].to_lower()
			if !cmd_name_ok(name) || name in seen {
				continue
			}
			seen[name] = true
			path := os.join_path(dir, f)
			body := os.read_file(path) or { continue }
			if body.trim_space() == '' {
				continue
			}
			out << CustomCommand{
				name:    name
				source:  source
				path:    path
				content: body.trim_space()
			}
		}
	}
	return out
}

// find_custom_command looks up one dynamic command by name (leading '/'
// optional, case-insensitive). Project files shadow global ones.
pub fn find_custom_command(name string) ?CustomCommand {
	mut n := name.trim_space().to_lower()
	if n.starts_with('/') {
		n = n[1..]
	}
	if n == '' || !cmd_name_ok(n) {
		return none
	}
	for c in load_custom_commands() {
		if c.name == n {
			return c
		}
	}
	return none
}

// expand_command substitutes the user's trailing text into the template.
// `{{args}}`, `{{ARGS}}`, `$ARGS` and `$ARGUMENTS` are all replaced; when
// the template has no placeholder the args are appended on a new line.
pub fn expand_command(cmd CustomCommand, args string) string {
	a := args.trim_space()
	mut out := cmd.content
	if out.contains('{{args}}') {
		out = out.replace('{{args}}', a)
	}
	if out.contains('{{ARGS}}') {
		out = out.replace('{{ARGS}}', a)
	}
	if out.contains('\$ARGS') {
		out = out.replace('\$ARGS', a)
	}
	if out.contains('\$ARGUMENTS') {
		out = out.replace('\$ARGUMENTS', a)
	}
	if a != '' && out == cmd.content {
		out += '\n' + a
	}
	return out
}

// load_agents_md returns global instruction text from AGENTS.md: the
// project file (./AGENTS.md) plus the user file (~/.config/vcode/AGENTS.md),
// concatenated in that order. Empty when neither exists.
pub fn load_agents_md() string {
	mut parts := []string{}
	for path in [os.join_path(os.getwd(), 'AGENTS.md'),
		os.join_path(os.home_dir(), '.config', 'vcode', 'AGENTS.md')] {
		if os.is_file(path) {
			body := os.read_file(path) or { '' }
			if body.trim_space() != '' {
				parts << body.trim_space()
			}
		}
	}
	if parts.len == 0 {
		return ''
	}
	out := parts.join('\n')
	if out.len > agents_md_cap {
		return out[..agents_md_cap] + '\n... [AGENTS.md truncated]'
	}
	return out
}
