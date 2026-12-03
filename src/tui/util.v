module tui

import os

// --- rendering ---

fn wrap(s string, w int) []string {
	if w <= 0 {
		return [s]
	}
	mut out := []string{}
	for line in s.split_into_lines() {
		rs := line.runes()
		if rs.len <= w {
			out << line
			continue
		}
		mut i := 0
		for i < rs.len {
			end := if i + w < rs.len { i + w } else { rs.len }
			out << rs[i..end].string()
			i = end
		}
	}
	if out.len == 0 {
		out << ''
	}
	return out
}

fn short_cwd() string {
	cwd := os.getwd()
	home := $env('HOME')
	if home != '' && cwd.starts_with(home) {
		return '~' + cwd[home.len..]
	}
	return cwd
}

// parse_git_head extracts a branch name from .git/HEAD content.
fn parse_git_head(data string) string {
	line := data.trim_space()
	if line.starts_with('ref: ') {
		r := line[5..]
		idx := r.last_index('/') or { return r }
		return r[idx + 1..]
	}
	if line.len >= 7 {
		return line[..7]
	}
	return line
}

fn git_branch() string {
	data := os.read_file('.git/HEAD') or { return '' }
	return parse_git_head(data)
}
