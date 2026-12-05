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

// wrap_words breaks plain text at word boundaries (falls back to a hard break
// for a single word longer than the window). Used by the user bubble so
// messages are not chopped mid-word like the generic fixed-width wrap.
fn wrap_words(s string, width int) []string {
	mut w := width
	if w < 4 {
		w = 4
	}
	mut out := []string{}
	for line in s.split_into_lines() {
		rs := line.runes()
		if rs.len <= w {
			out << line
			continue
		}
		mut start := 0
		for start < rs.len {
			mut end := start + w
			if end >= rs.len {
				end = rs.len
			} else {
				mut sp := -1
				mut k := end - 1
				for k > start {
					if rs[k] == ` ` {
						sp = k
						break
					}
					k--
				}
				if sp > start {
					end = sp
				}
			}
			out << rs[start..end].string()
			mut nxt := end
			if nxt < rs.len && rs[nxt] == ` ` {
				nxt++
			}
			start = nxt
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
