module tui

import agent
import config
import llm
import os

// insert_text inserts s at the cursor (normalizes \r\n and \r to \n).
fn (mut app App) insert_text(s string) {
	if s == '' {
		return
	}
	mut t := s.replace('\r\n', '\n').replace('\r', '\n')
	if t == '' {
		return
	}
	if app.cursor < 0 {
		app.cursor = 0
	}
	if app.cursor > app.input.len {
		app.cursor = app.input.len
	}
	app.input = app.input[..app.cursor] + t + app.input[app.cursor..]
	app.cursor += t.len
	app.comp_sel = 0
}

// insert_newline inserts a single '\n' at the cursor.
fn (mut app App) insert_newline() {
	app.insert_text('\n')
}

// move_cursor_vert moves the cursor one visual row up (up=true) or down.
fn (mut app App) move_cursor_vert(up bool, vis_w int) bool {
	vis := input_visuals(app.input, vis_w)
	if vis.len <= 1 {
		return false
	}
	row, col := cursor_to_visual(app.input, app.cursor, vis_w)
	if up && row == 0 {
		return false
	}
	if !up && row == vis.len - 1 {
		return false
	}
	nr := if up { row - 1 } else { row + 1 }
	app.cursor = byte_at_rune_idx(app.input, visual_to_rune(app.input, nr, col, vis_w))
	return true
}

// line_bounds returns byte offsets for the logical line holding the cursor.
fn (app &App) line_bounds() (int, int) {
	mut s := app.cursor
	if s > app.input.len {
		s = app.input.len
	}
	mut a := s
	for a > 0 && app.input[a - 1] != `\n` {
		a = prev_rune_start(app.input, a)
	}
	mut b := s
	for b < app.input.len && app.input[b] != `\n` {
		b = next_rune_start(app.input, b)
	}
	return a, b
}

// press_enter runs the plain-Enter logic: accept a visible completion, then
// submit. Extracted so batched newlines (feed_keys) behave exactly like
// paced Enter presses.
fn (mut app App) press_enter() {
	if !app.busy && !app.has_pending {
		ms := app.cmd_matches()
		if ms.len > 0 {
			app.accept_completion(ms)
		} else {
			mm, _, _ := app.mention_matches()
			if mm.len > 0 {
				app.accept_mention(mm)
				return
			}
		}
	}
	app.submit()
}

// feed_keys processes raw batch text in the main input context. term.ui
// merges one read() into a single event, so a burst (fast typing, queued keys
// flushed after a freeze) arrives with its Enters embedded as \n —
// insert_text alone would keep them as literal newlines and never submit.
// A batch whose only newline is the trailing one is a typed line plus Enter:
// insert it and submit, however long (prompts are routinely >72 chars, and
// tmux/scripted input arrives in one read). Batches with interior newlines
// are pastes: keep them as a multiline draft.
fn (mut app App) feed_keys(s string) {
	mut t := s.replace('\r\n', '\n').replace('\r', '\n')
	if t.count('\n') == 1 && t.ends_with('\n') {
		line := t[..t.len - 1]
		if line != '' {
			app.insert_text(line)
		}
		app.press_enter()
		return
	}
	app.insert_text(t)
}

fn (mut app App) submit() {
	text := app.input.trim_space()
	if text == '' {
		return
	}
	app.clear_selection()
	// slash-commands always run (even mid-turn); normal messages wait.
	if text.starts_with('/') {
		app.input = ''
		app.cursor = 0
		app.comp_sel = 0
		app.input_scroll = 0
		app.run_command(text)
		return
	}
	if app.any_pending() {
		app.status = 'resolve the pending approval/question first (arrows+enter, esc cancel)'
		return
	}
	if app.busy {
		app.status = 'busy — this tab is already running'
		return
	}
	app.input = ''
	app.cursor = 0
	app.comp_sel = 0
	app.input_scroll = 0
	if app.active >= 0 && app.active < app.sessions.len && app.sessions[app.active].untitled {
		first := text.split('\n')[0].trim_space()
		r := first.runes()
		t := if r.len > 24 { r[..24].string() + '…' } else { first }
		app.sessions[app.active].title = if t == '' { 'New Session' } else { t }
		app.sessions[app.active].untitled = false
	}
	app.transcript << Block{ kind: 'user', body: text }
	app.busy = true
	app.status = 'thinking...'
	app.follow = true
	app.sync_live_to_active()
	// each turn owns its Agent copy seeded from this session (parallel-safe:
	// workers never share mutable agent state, only the event/reply channels)
	mut wag := agent.new_agent_for(app.cfg, app.evch, app.replych, app.ag.agent_id,
		app.sessions[app.active].id, 0)
	wag.history = app.ag.history.clone()
	wag.allow_always = app.ag.allow_always.clone()
	if app.has_mcp {
		wag.bind_mcp(app.mcp)
	}
	spawn worker(wag, text)
}

fn (mut app App) run_command(cmd string) {
	parts := cmd.split(' ')
	match parts[0] {
		'/quit', '/q', '/exit' {
			app.quit()
		}
		'/clear' {
			if app.busy || app.has_pending || app.has_question {
				app.status = 'tab is busy — wait for the turn to finish'
			} else {
				app.transcript = []Block{}
				app.streaming = ''
				app.ag.history = []llm.Message{}
				app.status = 'cleared'
				app.sessions[app.active].just_done = false
				app.sync_live_to_active()
			}
		}
		'/help' {
			mut help_lines := [
				'/agent      select agent (plan/build)',
				'/clear      clear transcript + history',
				'/compact    shrink context (summarize old turns)',
				'/exit       quit (also /q, /quit)',
				'/help       show this help',
				'/mcp        list MCP servers (enter toggle · r reconnect)',
				'/model      select model',
				'/new        new session tab (parallel agents)',
				'/perms      view/change tool permissions',
				'/reload     reload config files',
				'/resume     load saved session (id optional)',
				'/sessions   list sessions (enter switch · ctrl+d delete)',
				'@/path       mention file (autocomplete · tab completes)',
				'',
				'custom: /<name> from agents/*.md + commands/*.md',
				'  (cwd and ~/.config/vcode/; {{args}} gets your text)',
				'',
				'keys',
				'  enter send · shift+enter newline (alt+enter/ctrl+o too)',
				'  up/down input line, else select or scroll',
				'  shift+enter needs kitty keyboard:',
				'    tmux: set -s extended-keys on (+ restart server)',
				'  esc clear input / close popup · ctrl+c quit · ctrl+d exit',
				'  ctrl+w close tab (header x is clickable)',
				'  drag select text (transcript + input) · right-click copies',
				'  click tool head (▸/▾) expands/collapses its result',
				'  y allow · a always · n deny (permission card: arrows+enter, click)',
			]
			app.open_modal('help — commands', help_lines)
		}
		'/sessions' {
			app.save_current()
			app.open_modal('sessions', app.session_lines())
			app.modal.selectable = true
			app.modal.tag = 'sessions'
			app.modal.sel = app.active
		}
		'/new' {
			if app.has_pending || app.has_question {
				app.status = 'answer the pending approval first (y/a/n, arrows+enter)'
			} else {
				app.save_current()
				app.active = app.new_session()
				app.load_active()
			}
		}
		'/perms' {
			if parts.len == 1 {
				app.open_modal('permissions (up/down move, left/right cycle, esc close)',
					perm_lines(app.cfg))
				app.modal.selectable = true
				app.modal.tag = 'perms'
				app.modal.sel = 0
			} else {
				app.run_perms_args(parts[1..])
			}
		}
		'/reload' {
			app.reload_config()
		}
		'/resume' {
			if parts.len == 1 {
				metas := list_saved_sessions()
				app.resume_items = metas.map(it.id)
				app.open_modal('resume — saved sessions (enter load · esc close)', resume_lines(metas))
				app.modal.selectable = true
				app.modal.tag = 'resume'
				app.modal.sel = 0
			} else {
				app.open_saved(parts[1..].join(' ').trim_space())
			}
		}
		'/compact' {
			app.do_compact()
		}
		'/agent' {
			items := agent.primary_agents()
			app.agent_items = items.map(it.id)
			mut lines := []string{}
			for a in items {
				if a.id == app.ag.agent_id {
					lines << '● ${a.id} (current) — ${a.description}'
				} else {
					lines << '○ ${a.id} — ${a.description}'
				}
			}
			app.open_modal('agent — select', lines)
			app.modal.selectable = true
			app.modal.tag = 'agent'
			app.modal.sel = 0
		}
		'/mcp' {
			if !app.has_mcp {
				app.transcript << Block{ kind: 'error', body: 'mcp not initialized' }
			} else {
				app.mcp_names = app.mcp.server_names()
				app.open_modal('mcp — servers (enter toggle · r reconnect)', app.mcp.status_lines())
				app.modal.selectable = true
				app.modal.tag = 'mcp'
				app.modal.sel = 0
			}
		}
		'/model' {
			items := model_candidates(app.cfg)
			app.model_items = items
			current := app.cfg.provider_display()
			mut lines := []string{}
			for m in items {
				if m == current {
					lines << '● ${m} (current)'
				} else {
					lines << '○ ${m}'
				}
			}
			app.open_modal('model — select', lines)
			app.modal.selectable = true
			app.modal.tag = 'model'
			app.modal.sel = 0
		}
		else {
			// dynamic slash-commands from agents/*.md + commands/*.md
			// (cwd and ~/.config/vcode/); typed in full they always run.
			name := parts[0][1..]
			if cmddef := agent.find_custom_command(name) {
				args := if cmd.len > parts[0].len { cmd[parts[0].len..].trim_space() } else { '' }
				app.run_custom_command(cmddef, args)
			} else {
				app.transcript << Block{ kind: 'error', body: 'unknown command ${parts[0]} (try /help)' }
			}
		}
	}
	app.follow = true
}

// run_perms_args handles `/perms` with arguments (the bare form opens the
// modal above). Usage:
//   /perms <tool>                        show policy + rules
//   /perms <tool> <allow|ask|deny>        set base policy
//   /perms <tool> allow <pattern...>     append an allow rule (glob, `*`/`?`)
//   /perms <tool> deny <pattern...>      append a deny rule
//   /perms <tool> clear                  drop all rules for the tool
// Patterns match the tool's free-form argument (bash command, file path,
// url, ...); `!`-prefixed patterns deny. The last matching rule wins,
// otherwise the base policy applies. Changes persist to vcode.json.
fn (mut app App) run_perms_args(args []string) {
	perms_usage := 'usage: /perms [tool] [allow|ask|deny | allow <pat...> | deny <pat...> | clear]'
	if args.len == 0 {
		app.status = perms_usage
		return
	}
	tool := args[0].to_lower()
	if tool !in config.perm_tools {
		app.status = 'unknown tool ${tool} (try /perms)'
		return
	}
	if args.len == 1 {
		pats := app.cfg.rules[tool] or { []string{} }
		mut s := '${tool}: ${app.cfg.policy_for(tool)}'
		if pats.len > 0 {
			s += '  rules: ' + pats.join(' | ')
		}
		app.status = s
		app.follow = true
		return
	}
	sub := args[1].to_lower()
	if sub == 'clear' {
		if app.cfg.clear_rules(tool) {
			app.ag.cfg.clear_rules(tool)
			app.cfg.save()
			app.save_current()
			app.status = '${tool}: rules cleared (saved to vcode.json)'
		} else {
			app.status = '${tool}: no rules to clear'
		}
		app.follow = true
		return
	}
	if args.len == 2 && (sub == 'allow' || sub == 'ask' || sub == 'deny') {
		app.cfg.set_perm(tool, sub)
		app.ag.cfg.set_perm(tool, sub)
		app.cfg.save()
		app.save_current()
		app.status = '${tool}: ${sub} (saved to vcode.json)'
		app.follow = true
		return
	}
	if (sub == 'allow' || sub == 'deny') && args.len >= 3 {
		pat := args[2..].join(' ')
		if app.cfg.add_rule(tool, pat, sub == 'deny') {
			// mirror into the running agent copy (workers are forked from it)
			app.ag.cfg.add_rule(tool, pat, sub == 'deny')
			app.cfg.save()
			app.save_current()
			app.status = '${tool}: +${sub} `${pat}` (saved to vcode.json)'
		} else {
			app.status = '${tool}: rule not added (empty or duplicate?)'
		}
		app.follow = true
		return
	}
	app.status = perms_usage
}

// completion_candidates merges the builtin slash-commands with user custom
// commands (agents/*.md + commands/*.md) into one popup list. Custom entries
// render as `/name` with a `custom (<source>)` hint. Builtins win on name
// clash (run_command matches them first), so colliding customs are skipped,
// as are customs colliding with an alias key (also shadowed). Pure: pass
// agent.load_custom_commands() from the app; tests inject fakes.
pub fn completion_candidates(custom []agent.CustomCommand) []CmdInfo {
	mut out := cmd_list.clone()
	mut have := map[string]bool{}
	for c in cmd_list {
		have[c.name] = true
	}
	for alias in cmd_aliases.keys() {
		have[alias] = true
	}
	mut extra := []CmdInfo{}
	for cc in custom {
		name := '/' + cc.name.trim_space().to_lower()
		if name == '/' || name in have {
			continue
		}
		have[name] = true
		extra << CmdInfo{name, 'custom (${cc.source})'}
	}
	extra.sort(a.name < b.name)
	// builtin cmd_list is already ascending: merge the sorted extras in.
	for e in extra {
		mut at := out.len
		for i, c in out {
			if e.name < c.name {
				at = i
				break
			}
		}
		out.insert(at, e)
	}
	return out
}

// filter_completions returns indices into cands matching a partial '/cmd'
// token (no space, not an exact hit). Single-line only: multiline input
// never shows the popup. Aliases never list themselves: typing one matches
// its target. Pure in (cands, prefix); cmd_matches wires app state to it.
pub fn filter_completions(cands []CmdInfo, prefix string) []int {
	if !prefix.starts_with('/') || prefix.contains(' ') || prefix.contains('\n') {
		return []
	}
	mut out := []int{}
	for i, c in cands {
		if c.name.starts_with(prefix) && c.name != prefix {
			out << i
		}
	}
	for alias, target in cmd_aliases {
		if alias.starts_with(prefix) && target != prefix {
			for i, c in cands {
				if c.name == target && i !in out {
					out << i
				}
			}
		}
	}
	return out
}

// completion_list is the live popup source: builtins plus whatever custom
// commands exist on disk right now. Loading is cheap (a few small markdown
// files, only while a '/' token is being typed) and keeps the popup fresh
// without cache invalidation.
fn (app &App) completion_list() []CmdInfo {
	return completion_candidates(agent.load_custom_commands())
}

// Only active for a partial '/cmd' token (see filter_completions).
fn (app &App) cmd_matches() []int {
	return filter_completions(app.completion_list(), app.input)
}

// open_modal shows a centered dialog; close with esc/enter/q.
fn (mut app App) open_modal(title string, lines []string) {
	app.modal = Modal{ title: title, lines: lines }
	app.has_modal = true
}

fn (mut app App) close_modal() {
	app.has_modal = false
}

// apply_modal confirms a selectable modal (model/agent/sessions pickers).
fn (mut app App) apply_modal() {
	if !app.modal.selectable {
		app.has_modal = false
		return
	}
	if app.modal.tag == 'model' && app.model_items.len > 0 {
		mut idx := app.modal.sel
		if idx < 0 {
			idx = 0
		}
		if idx >= app.model_items.len {
			idx = app.model_items.len - 1
		}
		m := app.model_items[idx]
		// `provider:model` picks the provider and overrides its model; a
		// bare model keeps the current endpoint (see apply_model_ref).
		mut new_cfg := app.cfg
		new_cfg.apply_model_ref(m)
		if new_cfg.model != app.cfg.model || new_cfg.provider != app.cfg.provider {
			app.cfg = new_cfg
			app.ag.cfg = new_cfg
			app.ag.client.base_url = new_cfg.effective_base_url()
			app.ag.client.api_key = new_cfg.effective_api_key()
			app.ag.client.model = new_cfg.model
			app.ag.client.api = new_cfg.effective_api()
			app.save_current()
		}
		app.status = 'model: ${new_cfg.provider_display()}'
		app.follow = true
		app.has_modal = false
		return
	}
	if app.modal.tag == 'agent' && app.agent_items.len > 0 {
		mut idx := app.modal.sel
		if idx < 0 {
			idx = 0
		}
		if idx >= app.agent_items.len {
			idx = app.agent_items.len - 1
		}
		a := app.agent_items[idx]
		if a != app.ag.agent_id {
			if app.busy || app.has_pending || app.has_question {
				app.status = 'tab is busy — wait for the turn to finish'
				return
			}
			app.ag.agent_id = a
			app.cfg.agent = a
			app.save_current()
		}
		app.status = 'agent: ${a}'
		app.follow = true
		app.has_modal = false
		return
	}
	if app.modal.tag == 'sessions' {
		if app.switch_tab(app.modal.sel) {
			app.has_modal = false
		} else {
			app.modal.lines = app.session_lines()
		}
		return
	}
	if app.modal.tag == 'resume' {
		if app.resume_items.len == 0 {
			app.has_modal = false
			return
		}
		mut idx := app.modal.sel
		if idx < 0 {
			idx = 0
		}
		if idx >= app.resume_items.len {
			idx = app.resume_items.len - 1
		}
		app.has_modal = false
		app.open_saved(app.resume_items[idx])
		return
	}
	if app.modal.tag == 'perms' {
		// enter just closes: every left/right cycle already applied live
		// to both cfg copies and saved to vcode.json (like /mcp toggles)
		app.status = 'permissions saved to vcode.json'
		app.follow = true
		app.has_modal = false
		return
	}
	if app.modal.tag == 'mcp' {
		// enter toggles the selected server and refreshes in place (stays open
		// so several servers can be flipped without reopening /mcp)
		if !app.has_mcp || app.mcp_names.len == 0 {
			app.has_modal = false
			return
		}
		mut idx := app.modal.sel
		if idx < 0 {
			idx = 0
		}
		if idx >= app.mcp_names.len {
			idx = app.mcp_names.len - 1
		}
		name := app.mcp_names[idx]
		app.status = app.mcp.set_enabled(name, !app.mcp.is_enabled(name), mut app.cfg)
		app.mcp_names = app.mcp.server_names()
		app.modal.lines = app.mcp.status_lines()
		app.modal.sel = idx
		if app.modal.sel >= app.modal.lines.len {
			app.modal.sel = app.modal.lines.len - 1
		}
		if app.modal.sel < 0 {
			app.modal.sel = 0
		}
		app.save_current()
		return
	}
	app.has_modal = false
}

// mcp_reconnect restarts the selected server and refreshes the modal rows.
fn (mut app App) mcp_reconnect() {
	if !app.has_mcp || app.mcp_names.len == 0 {
		return
	}
	mut idx := app.modal.sel
	if idx < 0 {
		idx = 0
	}
	if idx >= app.mcp_names.len {
		idx = app.mcp_names.len - 1
	}
	name := app.mcp_names[idx]
	app.status = app.mcp.reconnect(name)
	app.mcp_names = app.mcp.server_names()
	app.modal.lines = app.mcp.status_lines()
	app.modal.sel = idx
}

// delete_marked_session removes the sessions-modal selection (ctrl+d).
fn (mut app App) delete_marked_session() {
	if app.modal.sel < 0 || app.modal.sel >= app.sessions.len {
		return
	}
	app.close_tab_at(app.modal.sel)
	app.modal.lines = app.session_lines()
	if app.modal.sel >= app.sessions.len {
		app.modal.sel = app.sessions.len - 1
	}
	if app.modal.sel < 0 {
		app.modal.sel = 0
	}
}

// accept_completion replaces the input with the selected match, whether
// builtin or custom (indices refer to completion_list(), same as cmd_matches).
fn (mut app App) accept_completion(ms []int) {
	if ms.len == 0 {
		return
	}
	cands := app.completion_list()
	idx := if app.comp_sel < ms.len { app.comp_sel } else { 0 }
	at := ms[idx]
	if at < 0 || at >= cands.len {
		return
	}
	app.input = cands[at].name
	app.cursor = app.input.len
	app.comp_sel = 0
}

// model_candidates lists /model picker rows: the current selection
// (`provider:model` display, first/active) followed by one `provider:model`
// row per configured provider, then the builtin fallback models. Pure in
// cfg (known_models are the legacy fallback); apply via apply_model_ref.
pub fn model_candidates(cfg config.Config) []string {
	mut out := []string{}
	mut seen := map[string]bool{}
	first := cfg.provider_display()
	if first != '' {
		out << first
		seen[first] = true
	}
	for p in cfg.providers {
		pname := p.name.trim_space()
		if pname == '' {
			continue
		}
		pm := if p.name == cfg.provider {
			cfg.model
		} else if p.model.trim_space() != '' {
			p.model.trim_space()
		} else {
			cfg.model
		}
		if pm == '' {
			continue
		}
		cand := '${pname}:${pm}'
		if cand !in seen {
			out << cand
			seen[cand] = true
		}
	}
	for m in known_models {
		if m !in seen {
			out << m
			seen[m] = true
		}
	}
	return out
}

// mention_matches returns ranked candidate indices for the active
// @mention token, or empty when there is none. The slash popup takes
// precedence (both can't be active: slash requires no space in input).
// The cwd walk is cached per '@' position; typing only re-filters.
fn (mut app App) mention_matches() ([]int, int, int) {
	if app.input.starts_with('/') && !app.input.contains(' ') && !app.input.contains('\n') {
		return []int{}, -1, -1
	}
	at, end, q, ok := mention_span(app.input, app.cursor)
	if !ok {
		app.mention_at = -1
		return []int{}, -1, -1
	}
	if app.mention_at != at || app.mention_files.len == 0 {
		root := os.getwd()
		app.mention_files = collect_files(root, load_ignore(root), walk_cap)
		app.mention_at = at
	}
	return rank_mentions(app.mention_files, q, mention_cap), at, end
}

// accept_mention replaces the active @token span with the selected path.
// Directories insert `@dir/` and keep the popup open for drill-in;
// files insert `@path ` and close it. Returns true when the popup
// should stay open.
fn (mut app App) accept_mention(mm []int) bool {
	if mm.len == 0 {
		return false
	}
	at, end, _, ok := mention_span(app.input, app.cursor)
	if !ok {
		return false
	}
	idx := if app.comp_sel < mm.len { app.comp_sel } else { 0 }
	item := app.mention_files[mm[idx]]
	insert := '@' + item.path + if item.is_dir { '/' } else { ' ' }
	app.input = app.input[..at] + insert + app.input[end..]
	app.cursor = at + insert.len
	app.comp_sel = 0
	if item.is_dir {
		app.mention_at = at
		return true
	}
	app.mention_at = -1
	return false
}

// --- multiline input ---

// max_input_vis caps visible input rows; the box grows up to this, then scrolls.
const max_input_vis = 8

// input_wrap_w returns the rune width available for one input visual row.
fn input_wrap_w(w int) int {
	v := w - 7
	if v < 8 {
		return 8
	}
	return v
}

// empty_box_w caps the new-session input width (narrow, centered).
fn empty_box_w(w int) int {
	mut bw := w - 2
	if bw > 72 {
		bw = 72
	}
	if bw < 10 {
		bw = 10
	}
	return bw
}

// empty_box_x centers a bw-wide box on a w-wide screen.
fn empty_box_x(w int, bw int) int {
	mut bx := (w - bw) / 2
	if bx < 1 {
		bx = 1
	}
	return bx
}

// input_vw returns the wrap width matching the drawn box: the narrow box
// on empty sessions, the full-width box otherwise (headless → default).
fn (app &App) input_vw() int {
	if app.input_bw > 0 {
		mut v := app.input_bw - 5
		if v < 8 {
			v = 8
		}
		return v
	}
	return input_wrap_w(app.term_w())
}

// empty_sub sits under the logo on fresh sessions. Pure ASCII on
// purpose: it is screen-centered, so rune count must equal cell width
// (the old '·' middle dot renders 2 cells wide on some terminals and
// shifted the subtitle 1 col left of the logo).
const empty_sub = 'New Session - type to begin'

// logo_lines is the empty-state title: figlet 'standard' rendering of
// "VCode". Pure ASCII only: every rune is unambiguously single-cell on
// all terminals (block characters like █ can render double-width on
// CJK-configured terminals and shear the art apart).
// Lines are left-aligned as a block and right-padded to equal width
// at draw time, then the block is centered.
const logo_lines = [
	r'__     ______          _',
	r'\ \   / / ___|___   __| | ___',
	r' \ \ / / |   / _ \ / _` |/ _ \',
	r'  \ V /| |__| (_) | (_| |  __/',
	r'   \_/  \____\___/ \__,_|\___|',
]

// IVis is one wrapped visual row with its rune range in the whole input.
struct IVis {
	text  string
	start int // rune idx inclusive
	end   int // rune idx exclusive
}

// input_visuals wraps input into visual rows (prompt/indent excluded).
// Newlines split logical lines; each line wraps at vis_w runes.
fn input_visuals(input string, vis_w int) []IVis {
	mut ww := vis_w
	if ww < 1 {
		ww = 1
	}
	lines := input.split('\n')
	mut out := []IVis{}
	mut off := 0
	for li, ln in lines {
		lrs := ln.runes()
		if lrs.len == 0 {
			out << IVis{'', off, off}
		} else {
			mut i := 0
			for i < lrs.len {
				e := if i + ww < lrs.len { i + ww } else { lrs.len }
				out << IVis{lrs[i..e].string(), off + i, off + e}
				i = e
			}
		}
		if li < lines.len - 1 {
			off += lrs.len + 1 // +1 for the '\n' rune
		}
	}
	if out.len == 0 {
		out << IVis{'', 0, 0}
	}
	return out
}

// rune_idx_at_byte returns the rune count in s[..at] (at clamped to s.len).
fn rune_idx_at_byte(s string, at int) int {
	mut a := at
	if a < 0 {
		a = 0
	}
	if a > s.len {
		a = s.len
	}
	// back up to a rune boundary (don't split a multi-byte rune)
	for a > 0 && a < s.len && (s[a] & 0xC0) == 0x80 {
		a--
	}
	return s[..a].runes().len
}

// byte_at_rune_idx returns the byte offset for rune idx r in s.
fn byte_at_rune_idx(s string, r int) int {
	if r <= 0 {
		return 0
	}
	rs := s.runes()
	if r >= rs.len {
		return s.len
	}
	return rs[..r].string().len
}

// cursor_to_visual maps a byte cursor to (global visual row, col in row).
fn cursor_to_visual(input string, cursor int, vis_w int) (int, int) {
	vis := input_visuals(input, vis_w)
	r := rune_idx_at_byte(input, cursor)
	// find logical line first (inclusive end so end-of-line sticks to its row)
	lines := input.split('\n')
	mut off := 0
	mut row_base := 0
	for _, ln in lines {
		l := ln.runes().len
		if r >= off && r <= off + l {
			col := r - off
			nch := if l == 0 { 1 } else { (l + vis_w - 1) / vis_w }
			mut ci := if vis_w > 0 { col / vis_w } else { 0 }
			if ci >= nch {
				ci = nch - 1
			}
			c0 := ci * vis_w
			return row_base + ci, col - c0
		}
		row_base += if l == 0 { 1 } else { (l + vis_w - 1) / vis_w }
		off += l + 1
	}
	// end of input fallback: end of last visual row
	if vis.len == 0 {
		return 0, 0
	}
	last := vis[vis.len - 1]
	return vis.len - 1, last.end - last.start
}

// visual_to_rune maps (global visual row, col) back to a rune idx.
fn visual_to_rune(input string, vis_row int, vis_col int, vis_w int) int {
	vis := input_visuals(input, vis_w)
	if vis.len == 0 {
		return 0
	}
	mut vr := vis_row
	if vr < 0 {
		vr = 0
	}
	if vr >= vis.len {
		vr = vis.len - 1
	}
	v := vis[vr]
	mut c := vis_col
	if c < 0 {
		c = 0
	}
	maxc := v.end - v.start
	if c > maxc {
		c = maxc
	}
	return v.start + c
}

// ensure_input_scroll clamps scroll so the cursor row stays visible.
fn ensure_input_scroll(scroll int, cursor_vis int, total int) int {
	mut s := scroll
	if s < 0 {
		s = 0
	}
	mut max_s := total - max_input_vis
	if max_s < 0 {
		max_s = 0
	}
	if s > max_s {
		s = max_s
	}
	if cursor_vis < s {
		s = cursor_vis
	}
	if cursor_vis >= s + max_input_vis {
		s = cursor_vis - max_input_vis + 1
	}
	if s < 0 {
		s = 0
	}
	if s > max_s {
		s = max_s
	}
	return s
}
