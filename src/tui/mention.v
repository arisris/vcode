module tui

import os

// @mention support: reference project files from the input box as
// `@relative/path`. The text is sent as-is; the agent reads the file
// itself via its tools. No file contents are expanded at submit time.

// MentionItem is one completion candidate. path is cwd-relative with
// '/' separators (what gets inserted after '@').
struct MentionItem {
pub:
	path   string
	is_dir bool
}

// mention_cap bounds one popup page; walk_cap bounds a full cwd scan.
const mention_cap = 50
const walk_cap = 5000

// mention_span finds an active @mention token containing cursor.
// cursor is a byte offset into input. Returns the byte index of '@',
// the byte index of the token end, and the query text between '@'
// and cursor. A mention only opens at the start of the input or after
// whitespace, so `a@b` (emails) never triggers.
fn mention_span(input string, cursor int) (int, int, string, bool) {
	if cursor < 0 || cursor > input.len {
		return 0, 0, '', false
	}
	mut at := -1
	for i := cursor - 1; i >= 0; i-- {
		c := input[i]
		if c == `@` {
			if i == 0 || input[i - 1] in [` `, `\t`, `\n`, `\r`] {
				at = i
			}
			break
		}
		if c in [` `, `\t`, `\n`, `\r`] {
			break
		}
	}
	if at < 0 {
		return 0, 0, '', false
	}
	mut end := cursor
	for end < input.len && input[end] !in [` `, `\t`, `\n`, `\r`] {
		end++
	}
	return at, end, input[at + 1..cursor], true
}

// MentionSpan is one @mention token in whole-input rune coordinates.
struct MentionSpan {
	start int // rune index of '@'
	end   int // rune index one past the token
}

// mention_spans_all returns every @mention token in input (rune indices).
// Same opener rule as mention_span: '@' at start or after whitespace,
// so emails never highlight. Tokens never contain whitespace, hence
// never cross a visual row.
fn mention_spans_all(input string) []MentionSpan {
	rs := input.runes()
	mut out := []MentionSpan{}
	mut i := 0
	for i < rs.len {
		if rs[i] == `@` && (i == 0 || rs[i - 1] in [` `, `\t`, `\n`, `\r`]) {
			mut j := i + 1
			for j < rs.len && rs[j] !in [` `, `\t`, `\n`, `\r`] {
				j++
			}
			out << MentionSpan{i, j}
			i = j
		} else {
			i++
		}
	}
	return out
}

// IgnoreRules is a small subset of .gitignore semantics: blank lines,
// '#' comments and '!' negations are skipped; `dir/` matches a directory
// (at any depth when unrooted) and everything under it; `*.ext` matches
// by extension; a bare name matches the basename; otherwise the pattern
// matches a root-relative path (`/*` suffix matches everything under a
// directory). Mid-pattern '*'/'?' globs are treated literally.
struct IgnoreRules {
	patterns []string
}

fn load_ignore(root string) IgnoreRules {
	content := os.read_file(os.join_path(root, '.gitignore')) or { return IgnoreRules{} }
	mut pats := []string{}
	for line in content.split_into_lines() {
		t := line.trim_space()
		if t == '' || t.starts_with('#') || t.starts_with('!') {
			continue
		}
		pats << t
	}
	return IgnoreRules{pats}
}

fn (r IgnoreRules) ignored(rel string, is_dir bool) bool {
	_ = is_dir
	base := if rel.contains('/') { rel.all_after_last('/') } else { rel }
	for pat in r.patterns {
		mut p := pat
		if p.starts_with('/') {
			p = p[1..]
		}
		if p.ends_with('/') {
			d := p.trim_right('/')
			if !d.contains('/') {
				// unrooted dir name: matches any segment of the path
				for seg in rel.split('/') {
					if seg == d {
						return true
					}
				}
			} else if rel == d || rel.starts_with(d + '/') {
				return true
			}
			continue
		}
		if p.starts_with('*.') && !p[2..].contains('/') && !p[2..].contains('*') {
			if base.ends_with(p[1..]) {
				return true
			}
			continue
		}
		if !p.contains('/') {
			if base == p {
				return true
			}
			continue
		}
		if p.ends_with('/*') {
			if rel.starts_with(p.trim_string_right('/*') + '/') {
				return true
			}
			continue
		}
		if rel == p {
			return true
		}
	}
	return false
}

// collect_files walks root (iteratively, no symlink following) and
// returns cwd-relative candidates. Dotfiles and .git are always
// skipped; .gitignore rules apply on top. Result is sorted by path.
fn collect_files(root string, rules IgnoreRules, cap int) []MentionItem {
	mut out := []MentionItem{}
	mut stack := ['.']
	for stack.len > 0 {
		dir := stack.pop()
		entries := os.ls(os.join_path(root, dir)) or { continue }
		for e in entries {
			if e.starts_with('.') {
				continue
			}
			rel := if dir == '.' { e } else { dir + '/' + e }
			full := os.join_path(root, rel)
			if os.is_link(full) {
				continue
			}
			isd := os.is_dir(full)
			if rel == '.git' || rules.ignored(rel, isd) {
				continue
			}
			out << MentionItem{rel, isd}
			if out.len >= cap {
				out.sort(a.path < b.path)
				return out
			}
			if isd {
				stack << rel
			}
		}
	}
	out.sort(a.path < b.path)
	return out
}

// rank_mentions filters files by query and returns indices into files:
// basename-or-path prefix matches first, then substring matches.
// Empty query lists directories first (root navigation), then files.
fn rank_mentions(files []MentionItem, query string, cap int) []int {
	q := query.to_lower()
	mut pref := []int{}
	mut sub := []int{}
	mut dirs := []int{}
	for i, f in files {
		name := f.path.to_lower()
		base := if name.contains('/') { name.all_after_last('/') } else { name }
		if q == '' {
			if f.is_dir {
				dirs << i
			} else {
				sub << i
			}
		} else if base.starts_with(q) || name.starts_with(q) {
			pref << i
		} else if name.contains(q) {
			sub << i
		}
		if dirs.len + pref.len + sub.len >= cap {
			break
		}
	}
	if q == '' {
		return [...dirs, ...sub][..(if dirs.len + sub.len > cap { cap } else { dirs.len + sub.len })]
	}
	mut out := [...pref, ...sub]
	if out.len > cap {
		out = out[..cap]
	}
	return out
}
