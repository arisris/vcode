module tui

import agent
import config
import encoding.base64
import llm
import os
import term.ui

const c_user = ui.Color{ r: 120, g: 220, b: 140 }
const c_bright = ui.Color{ r: 230, g: 230, b: 230 }
// selection highlight (inverted-ish paper)
const c_sel_bg = ui.Color{ r: 200, g: 200, b: 200 }
const c_sel_fg = ui.Color{ r: 20, g: 20, b: 20 }
// usage/cost placeholder (bottom-right of the input box; real tracking later)
const usage_ph = '--.-K (--%) · $-.--'
const c_tool = ui.Color{ r: 230, g: 200, b: 100 }
const c_err = ui.Color{ r: 240, g: 110, b: 110 }
const c_dim = ui.Color{ r: 130, g: 130, b: 140 }
const c_head = ui.Color{ r: 140, g: 200, b: 255 }
// @mention path highlight inside the input box
const c_mention = ui.Color{ r: 110, g: 220, b: 235 }

struct Block {
mut:
	kind string // 'user' | 'assistant' | 'tool' | 'error' | 'info'
	head string
	body string
	open bool // tool blocks: expanded result (default collapsed)
}

// ToolHead maps a tool block to its head rows in drawn-line coords.
struct ToolHead {
	blk   int // index into transcript
	first int // first drawn line of the head
	last  int // one past the last drawn line of the head
}

struct Pending {
mut:
	tool    string
	detail  string
	call_id string
}

struct CmdInfo {
	name string
	desc string
}

const cmd_list = [
	CmdInfo{'/agent', 'select agent (plan/build)'},
	CmdInfo{'/clear', 'clear transcript'},
	CmdInfo{'/exit', 'quit'},
	CmdInfo{'/help', 'show help'},
	CmdInfo{'/model', 'select model'},
	CmdInfo{'/new', 'new session'},
	CmdInfo{'/sessions', 'list sessions'},
]

// aliases resolve to a main command; they never appear in the popup
// but typing them still matches (and submits) their target.
const cmd_aliases = {
	'/q':    '/exit'
	'/quit': '/exit'
}

// fallback candidates for the /model picker; the active model is
// always pinned first at runtime.
const known_models = [
	'gpt-5',
	'gpt-5-mini',
	'gpt-4.1',
	'gpt-4.1-mini',
	'gpt-4o',
	'gpt-4o-mini',
	'o4-mini',
	'o3-mini',
]

struct Modal {
pub mut:
	title      string
	lines      []string
	selectable bool
	sel        int
	tag        string
}

// Session is one tab: its own transcript, agent history, model, agent and view.
// Each session runs independently: busy/streaming/pending live here so tabs
// work in parallel; App mirrors the active session for rendering/input.
struct Session {
pub mut:
	id          string
	title       string
	untitled    bool = true
	transcript  []Block
	history     []llm.Message
	model       string
	agent       string = 'build'
	view_top    int
	follow      bool = true
	busy        bool
	streaming   string
	status      string = 'ready'
	pending     Pending
	has_pending bool
	open_tool   int = -1
	open_call   string
}

// TabHit is a clickable header region (0-based coords, same as text()).
struct TabHit {
	x0    int
	x1    int // exclusive
	idx   int // session index
	close bool
}

// find_hit returns the position in hits covering x, or -1.
fn find_hit(x int, hits []TabHit) int {
	for i, h in hits {
		if x >= h.x0 && x < h.x1 {
			return i
		}
	}
	return -1
}

pub struct App {
mut:
	ctx         &ui.Context = unsafe { nil }
	cfg         config.Config
	ag          agent.Agent
	evch        chan agent.UiEvent
	replych     chan string
	transcript  []Block
	streaming   string
	input       string
	cursor      int // byte offset into input
	view_top    int
	follow      bool = true
	busy        bool
	status      string
	spin        int
	pending     Pending
	has_pending bool
	modal       Modal
	has_modal   bool
	// model picker items (parallel to modal.lines when tag == 'model')
	model_items []string
	// agent picker items (parallel to modal.lines when tag == 'agent')
	agent_items []string
	// sessions (tabs); active is the visible one
	sessions []Session
	active   int
	next_sid int = 2
	tab_hits []TabHit
	// transcript text selection (mouse drag; right-click copies)
	sel_active bool
	sel_arow   int
	sel_acol   int
	sel_brow   int
	sel_bcol   int
	// input text selection (mouse drag on the input box, rune indices)
	isel_active  bool
	isel_a       int
	isel_b       int
	input_y      int // 0-based first input row (compat; equals input_y0)
	input_x0     int // 0-based col where input runes start
	input_y0     int // 0-based top visible input row
	input_rows   int // visible input rows drawn
	input_scroll int // first visible visual row (for >max_input_vis)
	git_branch   string
	// last drawn transcript rows + view (for selection mapping)
	drawn     []string
	tview_h   int
	tview_top int
	// tool head hitboxes (drawn-line ranges) for expand/collapse on click
	tool_heads []ToolHead
	// toast notification (top-right overlay, auto-expires by frame)
	toast_msg   string
	toast_until int
	toast_x0    int
	toast_x1    int
	toast_y0    int
	toast_y1    int
	open_tool   int = -1
	open_call   string
	comp_sel    int
	// @mention completion (file paths, cwd-relative)
	mention_files []MentionItem
	mention_at    int = -1 // '@' byte pos the cache was built for
}

pub fn run(cfg config.Config) ! {
	evch := chan agent.UiEvent{cap: 512}
	replych := chan string{cap: 8}
	mut app := &App{
		cfg:        cfg
		evch:       evch
		replych:    replych
		status:     'ready'
		git_branch: git_branch()
	}
	app.ag = agent.new_agent(cfg, evch, replych)
	app.sessions = [Session{ id: 's1', title: 'main', model: cfg.model, agent: cfg.agent, status: 'ready' }]
	app.ctx = ui.init(
		user_data:      app
		frame_fn:       frame
		event_fn:       on_event
		cleanup_fn:     restore_kb
		frame_rate:     30
		window_title:   'vcode'
		hide_cursor:    false
		capture_events: true
		mouse_enabled:  true
	)
	// Kitty keyboard: ask for the disambiguate flag so shift/alt/ctrl+enter
	// arrive as distinct CSI-u sequences (e.g. ESC[13;2u) instead of plain
	// enter. V's term.ui already pushes flags 2|8|16; flag 1 covers
	// terminals that only honor disambiguation. Stack-based: popped in
	// quit()/restore_kb; ignored (no-op) by terminals without support.
	print('\x1b[>1u')
	os.flush()
	app.ctx.run()!
}

// restore_kb pops one keyboard-enhancement level (our CSI > 1 u push).
// Backup path: term.ui calls cleanup_fn on trapped signals; normal quits
// go through quit() below. V's own push is popped by its at_exit hook.
fn restore_kb(_ voidptr) {
	print('\x1b[<u')
	os.flush()
}

// quit pops our keyboard-mode push, then exits (V's at_exit pops its own).
fn (mut app App) quit() {
	print('\x1b[<u')
	os.flush()
	exit(0)
}

// --- events from the agent thread (applied on the UI thread) ---

fn (mut app App) apply(ev agent.UiEvent) {
	// route background-session events to their session; live App mirrors active
	idx := app.sess_idx(ev.sid)
	if idx >= 0 && idx != app.active {
		app.apply_to_session(idx, ev)
		return
	}
	match ev.kind {
		'text_delta' {
			app.streaming += ev.text
			app.sessions[app.active].streaming = app.streaming
			app.follow = true
		}
		'tool_announce' {
			app.flush_stream()
			app.transcript << Block{
				kind: 'tool'
				head: '${ev.tool}(…)'
				body: 'running...'
			}
			app.open_tool = app.transcript.len - 1
			app.open_call = ev.call_id
			app.follow = true
			app.sync_live_to_active()
		}
		'tool_args' {
			if app.open_tool >= 0 && app.open_tool < app.transcript.len
				&& app.open_call == ev.call_id {
				app.transcript[app.open_tool].head = '${ev.tool}(${ev.text})'
				app.sync_live_to_active()
			}
		}
		'tool_result' {
			if app.open_tool >= 0 && app.open_tool < app.transcript.len {
				app.transcript[app.open_tool].body = '${ev.detail}: ${ev.text}'
			} else {
				app.transcript << Block{ kind: 'tool', head: ev.tool, body: ev.text }
			}
			app.open_tool = -1
			app.open_call = ''
			app.follow = true
			app.sync_live_to_active()
		}
		'approval_request' {
			app.pending = Pending{ tool: ev.tool, detail: ev.detail, call_id: ev.call_id }
			app.has_pending = true
			app.sync_live_to_active()
		}
		'status' {
			app.status = ev.text
			app.sessions[app.active].status = ev.text
		}
		'turn_done' {
			// streaming already holds the full text; just commit it.
			app.flush_stream()
			app.ag.history = ev.history
			app.busy = false
			app.status = 'ready'
			app.follow = true
			app.sync_live_to_active()
		}
		'turn_error' {
			app.flush_stream()
			app.transcript << Block{ kind: 'error', body: ev.text }
			app.busy = false
			app.status = 'error'
			app.follow = true
			app.sync_live_to_active()
		}
		else {}
	}
}

// apply_to_session folds a worker event into a background session. Text and
// tool blocks accumulate there; an approval pulls the user to that tab.
fn (mut app App) apply_to_session(idx int, ev agent.UiEvent) {
	mut s := &app.sessions[idx]
	match ev.kind {
		'text_delta' {
			s.streaming += ev.text
			s.follow = true
		}
		'tool_announce' {
			if s.streaming != '' {
				s.transcript << Block{ kind: 'assistant', body: s.streaming }
				s.streaming = ''
			}
			s.transcript << Block{ kind: 'tool', head: '${ev.tool}(…)', body: 'running...' }
			s.open_tool = s.transcript.len - 1
			s.open_call = ev.call_id
			s.follow = true
		}
		'tool_args' {
			if s.open_tool >= 0 && s.open_tool < s.transcript.len && s.open_call == ev.call_id {
				s.transcript[s.open_tool].head = '${ev.tool}(${ev.text})'
			}
		}
		'tool_result' {
			if s.open_tool >= 0 && s.open_tool < s.transcript.len {
				s.transcript[s.open_tool].body = '${ev.detail}: ${ev.text}'
			} else {
				s.transcript << Block{ kind: 'tool', head: ev.tool, body: ev.text }
			}
			s.open_tool = -1
			s.open_call = ''
			s.follow = true
		}
		'approval_request' {
			s.pending = Pending{ tool: ev.tool, detail: ev.detail, call_id: ev.call_id }
			s.has_pending = true
			// pull the user to the tab that needs a decision
			app.save_current()
			app.active = idx
			app.load_active()
			app.toast('Approval needed in tab ${idx + 1}')
		}
		'status' {
			s.status = ev.text
		}
		'turn_done' {
			if s.streaming != '' {
				s.transcript << Block{ kind: 'assistant', body: s.streaming }
				s.streaming = ''
			}
			s.history = ev.history
			s.busy = false
			s.status = 'ready'
			s.follow = true
		}
		'turn_error' {
			if s.streaming != '' {
				s.transcript << Block{ kind: 'assistant', body: s.streaming }
				s.streaming = ''
			}
			s.transcript << Block{ kind: 'error', body: ev.text }
			s.busy = false
			s.status = 'error'
			s.follow = true
		}
		else {}
	}
}

// sync_live_to_active mirrors live render state back into the active session.
fn (mut app App) sync_live_to_active() {
	if app.active < 0 || app.active >= app.sessions.len {
		return
	}
	app.sessions[app.active].transcript = app.transcript.clone()
	app.sessions[app.active].history = app.ag.history.clone()
	app.sessions[app.active].streaming = app.streaming
	app.sessions[app.active].status = app.status
	app.sessions[app.active].pending = app.pending
	app.sessions[app.active].has_pending = app.has_pending
	app.sessions[app.active].open_tool = app.open_tool
	app.sessions[app.active].open_call = app.open_call
	app.sessions[app.active].follow = app.follow
	app.sessions[app.active].agent = app.ag.agent_id
}

fn (mut app App) flush_stream() {
	if app.streaming != '' {
		app.transcript << Block{ kind: 'assistant', body: app.streaming }
		app.streaming = ''
	}
}

// --- input ---

fn worker(ag agent.Agent, prompt string) {
	mut m := ag
	m.run_turn(prompt)
}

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
		app.status = 'resolve the pending approval first (y/a/n)'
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
		app.sessions[app.active].title = if t == '' { 'session' } else { t }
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
	spawn worker(wag, text)
}

fn (mut app App) run_command(cmd string) {
	parts := cmd.split(' ')
	match parts[0] {
		'/quit', '/q', '/exit' {
			app.quit()
		}
		'/clear' {
			if app.busy || app.has_pending {
				app.status = 'tab is busy — wait for the turn to finish'
			} else {
				app.transcript = []Block{}
				app.streaming = ''
				app.ag.history = []llm.Message{}
				app.status = 'cleared'
				app.sync_live_to_active()
			}
		}
		'/help' {
			app.open_modal('help — commands', [
				'/agent      select agent (plan/build)',
				'/clear      clear transcript + history',
				'/exit       quit (also /q, /quit)',
				'/help       show this help',
				'/model      select model',
				'/new        new session tab (parallel agents)',
				'/sessions   list sessions (enter switch · ctrl+d delete)',
				'@/path       mention file (autocomplete · tab completes)',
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
				'  y allow · a always · n deny (permission prompt)',
			])
		}
		'/sessions' {
			app.save_current()
			app.open_modal('sessions', app.session_lines())
			app.modal.selectable = true
			app.modal.tag = 'sessions'
			app.modal.sel = app.active
		}
		'/new' {
			if app.has_pending {
				app.status = 'answer the pending approval first (y/a/n)'
			} else {
				app.save_current()
				app.active = app.new_session()
				app.load_active()
			}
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
		'/model' {
			mut items := [app.cfg.model]
			for m in known_models {
				if m != app.cfg.model {
					items << m
				}
			}
			app.model_items = items
			mut lines := []string{}
			for m in items {
				if m == app.cfg.model {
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
			app.transcript << Block{ kind: 'error', body: 'unknown command ${parts[0]} (try /help)' }
		}
	}
	app.follow = true
}

// cmd_matches returns cmd_list indices matching the current input.
// Only active for a partial '/cmd' token (no space, not an exact hit).
// Single-line only: multiline input never shows the popup.
// Aliases never list themselves: typing one matches its target.
fn (app &App) cmd_matches() []int {
	if !app.input.starts_with('/') || app.input.contains(' ') || app.input.contains('\n') {
		return []
	}
	mut out := []int{}
	for i, c in cmd_list {
		if c.name.starts_with(app.input) && c.name != app.input {
			out << i
		}
	}
	for alias, target in cmd_aliases {
		if alias.starts_with(app.input) && target != app.input {
			for i, c in cmd_list {
				if c.name == target && i !in out {
					out << i
				}
			}
		}
	}
	return out
}

// open_modal shows a centered dialog; close with esc/enter/q.
fn (mut app App) open_modal(title string, lines []string) {
	app.modal = Modal{ title: title, lines: lines }
	app.has_modal = true
}

fn (mut app App) close_modal() {
	app.has_modal = false
}

// save_current snapshots live state into the active session.
fn (mut app App) save_current() {
	if app.active < 0 || app.active >= app.sessions.len {
		return
	}
	app.sessions[app.active].transcript = app.transcript.clone()
	app.sessions[app.active].history = app.ag.history.clone()
	app.sessions[app.active].model = app.cfg.model
	app.sessions[app.active].agent = app.ag.agent_id
	app.sessions[app.active].view_top = app.view_top
	app.sessions[app.active].follow = app.follow
	app.sessions[app.active].busy = app.busy
	app.sessions[app.active].streaming = app.streaming
	app.sessions[app.active].status = app.status
	app.sessions[app.active].pending = app.pending
	app.sessions[app.active].has_pending = app.has_pending
	app.sessions[app.active].open_tool = app.open_tool
	app.sessions[app.active].open_call = app.open_call
}

// load_active restores live state from the active session.
fn (mut app App) load_active() {
	if app.active < 0 || app.active >= app.sessions.len {
		return
	}
	app.clear_selection()
	s := app.sessions[app.active]
	app.transcript = s.transcript.clone()
	app.ag.history = s.history.clone()
	app.ag.agent_id = s.agent
	app.cfg.model = s.model
	app.ag.cfg.model = s.model
	app.ag.client.model = s.model
	app.view_top = s.view_top
	app.follow = s.follow
	app.busy = s.busy
	app.streaming = s.streaming
	app.status = s.status
	app.pending = s.pending
	app.has_pending = s.has_pending
	app.open_tool = s.open_tool
	app.open_call = s.open_call
}

// sess_idx finds a session by id, or -1.
fn (app &App) sess_idx(sid string) int {
	if sid == '' {
		return app.active
	}
	for i, s in app.sessions {
		if s.id == sid {
			return i
		}
	}
	return -1
}

// any_pending reports whether any session waits for approval.
fn (app &App) any_pending() bool {
	for s in app.sessions {
		if s.has_pending {
			return true
		}
	}
	return app.has_pending
}

// switch_tab moves to sessions[i]. Always allowed except while the active tab
// waits for approval (that decision must be answered first). Busy tabs keep
// running in the background.
fn (mut app App) switch_tab(i int) bool {
	if i == app.active {
		return true
	}
	if i < 0 || i >= app.sessions.len {
		return false
	}
	if app.has_pending {
		app.status = 'answer the pending approval first (y/a/n)'
		return false
	}
	app.save_current()
	app.active = i
	app.load_active()
	return true
}

fn (mut app App) new_session() int {
	id := 's${app.next_sid}'
	app.next_sid++
	n := app.sessions.len + 1
	app.sessions << Session{ id: id, title: 'session ${n}', model: app.cfg.model, agent: app.ag.agent_id, status: 'ready' }
	return app.sessions.len - 1
}

// close_tab_at deletes sessions[i]; the list never becomes empty.
// A busy or approval-waiting tab cannot be closed (its worker is live).
fn (mut app App) close_tab_at(i int) {
	if app.sessions.len == 0 || i < 0 || i >= app.sessions.len {
		return
	}
	if app.sessions[i].busy || app.sessions[i].has_pending {
		app.status = 'tab is busy — wait for the turn to finish'
		return
	}
	if app.sessions.len == 1 {
		app.sessions[0] = Session{ id: 's${app.next_sid}', title: 'session 1', model: app.cfg.model, agent: app.ag.agent_id, status: 'ready' }
		app.next_sid++
		app.active = 0
	} else {
		app.sessions.delete(i)
		if app.active > i {
			app.active--
		} else if app.active == i {
			if app.active >= app.sessions.len {
				app.active = app.sessions.len - 1
			}
		}
	}
	app.load_active()
	app.status = 'session closed'
}

fn (mut app App) close_active_tab() {
	app.close_tab_at(app.active)
}

// session_lines builds /sessions modal rows (index-aligned).
fn (app &App) session_lines() []string {
	mut out := []string{}
	for i, s in app.sessions {
		mark := if i == app.active { '●' } else { '○' }
		busy := if s.busy { ' …running' } else { '' }
		pend := if s.has_pending { ' [approval]' } else { '' }
		out << '${mark} ${i + 1} ${s.title} [${s.agent}] (${s.history.len} msgs)${busy}${pend}'
	}
	return out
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
		if m != app.cfg.model {
			app.cfg.model = m
			app.ag.cfg.model = m
			app.ag.client.model = m
			app.save_current()
		}
		app.status = 'model: ${m}'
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
			if app.busy || app.has_pending {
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
	app.has_modal = false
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

// accept_completion replaces the input with the selected match.
fn (mut app App) accept_completion(ms []int) {
	if ms.len == 0 {
		return
	}
	idx := if app.comp_sel < ms.len { app.comp_sel } else { 0 }
	app.input = cmd_list[ms[idx]].name
	app.cursor = app.input.len
	app.comp_sel = 0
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

fn (mut app App) reply(decision string) {
	app.replych <- decision
	app.has_pending = false
	if decision == 'allow-always' {
		app.ag.allow_always[app.pending.tool] = true
	}
	app.status = 'running ${app.pending.tool}...'
	app.sync_live_to_active()
}

// extract_selection returns the rune-wise text span [a..b] joined by newline.
fn extract_selection(lines []string, ar int, ac int, br int, bc int) string {
	if lines.len == 0 {
		return ''
	}
	mut r0 := ar
	mut c0 := ac
	mut r1 := br
	mut c1 := bc
	if r1 < r0 || (r1 == r0 && c1 < c0) {
		r0, r1 = r1, r0
		c0, c1 = c1, c0
	}
	if r0 < 0 {
		r0 = 0
		c0 = 0
	}
	if r1 >= lines.len {
		r1 = lines.len - 1
		c1 = lines[r1].runes().len
	}
	if r0 >= lines.len {
		return ''
	}
	mut out := []string{}
	for r in r0 .. r1 + 1 {
		rs := lines[r].runes()
		mut a := if r == r0 { c0 } else { 0 }
		mut b := if r == r1 { c1 } else { rs.len }
		if a < 0 {
			a = 0
		}
		if b > rs.len {
			b = rs.len
		}
		if b < a {
			b = a
		}
		out << rs[a..b].string()
	}
	return out.join('\n')
}

fn (mut app App) clear_selection() {
	app.sel_active = false
	app.isel_active = false
}

// row_selected reports whether absolute transcript row idx is selected.
fn (app &App) row_selected(idx int) bool {
	if !app.sel_active {
		return false
	}
	mut r0 := app.sel_arow
	mut r1 := app.sel_brow
	if r1 < r0 {
		r0, r1 = r1, r0
	}
	return idx >= r0 && idx <= r1
}

// sel_range returns the selected rune column span [s0..s1] on row idx,
// or (-1, -1) when the row has no selected cells.
fn (app &App) sel_range(idx int) (int, int) {
	if !app.row_selected(idx) || idx < 0 || idx >= app.drawn.len {
		return -1, -1
	}
	rs := app.drawn[idx].runes()
	mut r0 := app.sel_arow
	mut c0 := app.sel_acol
	mut r1 := app.sel_brow
	mut c1 := app.sel_bcol
	if r1 < r0 || (r1 == r0 && c1 < c0) {
		r0, r1 = r1, r0
		c0, c1 = c1, c0
	}
	mut a := if idx == r0 { c0 } else { 0 }
	mut b := if idx == r1 { c1 } else { rs.len }
	if a < 0 {
		a = 0
	}
	if b > rs.len {
		b = rs.len
	}
	if b <= a {
		return -1, -1
	}
	return a, b
}

fn (app &App) selected_text() string {
	if !app.sel_active {
		return ''
	}
	return extract_selection(app.drawn, app.sel_arow, app.sel_acol, app.sel_brow, app.sel_bcol)
}

// input_selected_text returns the selected input span (rune cols).
fn (app &App) input_selected_text() string {
	if !app.isel_active {
		return ''
	}
	rs := app.input.runes()
	mut a := app.isel_a
	mut b := app.isel_b
	if b < a {
		a, b = b, a
	}
	if a < 0 {
		a = 0
	}
	if b > rs.len {
		b = rs.len
	}
	if b <= a {
		return ''
	}
	return rs[a..b].string()
}

// toast_layout returns (x0, width, text_len) for the toast box at
// terminal width w and message rune length msglen. Invariants:
// x0 >= 1 and x0 + width <= w - 1 (right edge inside the border col).
fn toast_layout(w int, msglen int) (int, int, int) {
	mut max_tw := w - 8
	if max_tw < 8 {
		max_tw = 8
	}
	mut tlen := msglen
	if tlen > max_tw {
		tlen = max_tw
	}
	if tlen < 0 {
		tlen = 0
	}
	mw := tlen + 5
	mut tx0 := w - 2 - mw
	if tx0 < 1 {
		tx0 = 1
	}
	return tx0, mw, tlen
}

// toast shows a top-right notification for ~2.5s (30fps frames).
fn (mut app App) toast(msg string) {
	app.toast_msg = msg
	app.toast_until = app.spin + 75
}

fn (app &App) has_toast() bool {
	return app.toast_msg != '' && app.spin <= app.toast_until
}

fn (mut app App) dismiss_toast() {
	app.toast_msg = ''
}

// copy_selection copies the active selection (input first) via OSC 52.
fn (mut app App) copy_selection() {
	itxt := app.input_selected_text()
	if itxt != '' {
		print('\x1b]52;c;' + base64.encode_str(itxt) + '\x1b\\')
		app.toast('Copied to clipboard')
		return
	}
	txt := app.selected_text()
	if txt == '' {
		return
	}
	print('\x1b]52;c;' + base64.encode_str(txt) + '\x1b\\')
	app.toast('Copied to clipboard')
}

// term_w returns the terminal width, defaulting to 80 when headless (tests).
fn (app &App) term_w() int {
	if voidptr(app.ctx) == unsafe { nil } {
		return 80
	}
	w := app.ctx.window_width
	if w <= 0 {
		return 80
	}
	return w
}

// input_rune_at_xy maps 0-based box coords to a whole-input rune idx.
fn (app &App) input_rune_at_xy(x int, y int) (int, bool) {
	if app.input_rows > 0 {
		if y < app.input_y0 || y >= app.input_y0 + app.input_rows || x < 3 {
			return 0, false
		}
		vw := input_wrap_w(app.term_w())
		vis := input_visuals(app.input, vw)
		mut vr := app.input_scroll + (y - app.input_y0)
		if vr < 0 {
			vr = 0
		}
		if vr >= vis.len {
			vr = vis.len - 1
		}
		if vr < 0 {
			return 0, false
		}
		v := vis[vr]
		maxc := v.end - v.start
		mut col := x - (3 + 2)
		if col < 0 {
			col = 0
		}
		if col > maxc {
			col = maxc
		}
		return v.start + col, true
	}
	// fallback for tests without a drawn box (single row)
	if y == app.input_y && y > 0 && x >= app.input_x0 {
		n := app.input.runes().len
		mut col := x - app.input_x0
		if col < 0 {
			col = 0
		}
		if col > n {
			col = n
		}
		return col, true
	}
	return 0, false
}

// handle_click processes a left-click in 0-based coords.
fn (mut app App) handle_click(x int, y int) {
	if y == 0 {
		pos := find_hit(x, app.tab_hits)
		if pos < 0 {
			return
		}
		h := app.tab_hits[pos]
		if h.close {
			app.close_tab_at(h.idx)
		} else {
			app.switch_tab(h.idx)
		}
		return
	}
	app.clear_selection()
	// click on the toast dismisses it (selection already cleared above)
	if app.has_toast() && x >= app.toast_x0 && x < app.toast_x1 && y >= app.toast_y0
		&& y < app.toast_y1 {
		app.dismiss_toast()
		return
	}
	r, ok := app.input_rune_at_xy(x, y)
	if ok {
		app.isel_active = true
		app.isel_a = r
		app.isel_b = r
		return
	}
	if y >= 2 && y < 2 + app.tview_h {
		idx := app.tview_top + (y - 2)
		// tool head click toggles expanded/collapsed (wins over selection)
		if app.toggle_tool_at(idx) {
			return
		}
		if idx >= 0 && idx < app.drawn.len {
			n := app.drawn[idx].runes().len
			mut col := x - 2
			if col < 0 {
				col = 0
			}
			if col > n {
				col = n
			}
			app.sel_active = true
			app.sel_arow = idx
			app.sel_acol = col
			app.sel_brow = idx
			app.sel_bcol = col
		}
	}
}

// toggle_tool_at flips the expanded state of the tool block whose head
// covers drawn line idx. Returns false when idx hits no tool head.
// Anchors the viewport (follow=false) so the head stays on its screen row
// and the body pushes content downward; without this, draw() re-pins to
// the bottom and the clicked head jumps upward.
fn (mut app App) toggle_tool_at(idx int) bool {
	for h in app.tool_heads {
		if idx >= h.first && idx < h.last && h.blk >= 0 && h.blk < app.transcript.len {
			app.transcript[h.blk].open = !app.transcript[h.blk].open
			app.follow = false
			app.sync_live_to_active()
			return true
		}
	}
	return false
}

// drag_select extends the selection to 0-based coords (mouse drag).
fn (mut app App) drag_select(x int, y int) {
	if app.isel_active {
		if app.input_rows > 0 {
			mut yy := y
			if yy < app.input_y0 {
				yy = app.input_y0
			}
			if yy > app.input_y0 + app.input_rows - 1 {
				yy = app.input_y0 + app.input_rows - 1
			}
			ir, iok := app.input_rune_at_xy(x, yy)
			if iok {
				app.isel_b = ir
				return
			}
			// x left of the box: snap to row start/end
			vw := input_wrap_w(app.term_w())
			vis := input_visuals(app.input, vw)
			mut vr := app.input_scroll + (yy - app.input_y0)
			if vr < 0 {
				vr = 0
			}
			if vr >= vis.len {
				vr = vis.len - 1
			}
			if vr >= 0 && vr < vis.len {
				if x < 3 {
					app.isel_b = vis[vr].start
				} else {
					app.isel_b = vis[vr].end
				}
				return
			}
		}
		// fallback single row
		n := app.input.runes().len
		mut col := x - app.input_x0
		if col < 0 {
			col = 0
		}
		if col > n {
			col = n
		}
		app.isel_b = col
		return
	}
	if !app.sel_active {
		return
	}
	mut yy := y
	if yy < 2 {
		yy = 2
	}
	if yy > 2 + app.tview_h - 1 {
		yy = 2 + app.tview_h - 1
	}
	idx := app.tview_top + (yy - 2)
	if idx < 0 || idx >= app.drawn.len {
		return
	}
	n := app.drawn[idx].runes().len
	mut col := x - 2
	if col < 0 {
		col = 0
	}
	if col > n {
		col = n
	}
	app.sel_brow = idx
	app.sel_bcol = col
}

fn on_event(e &ui.Event, x voidptr) {
	mut app := unsafe { &App(x) }
	// mouse: left = tabs/select, right = copy selection, drag = extend
	if e.typ == .mouse_down {
		if e.button == .left && !app.has_modal && !app.has_pending {
			app.handle_click(e.x - 1, e.y - 1)
		} else if e.button == .right && !app.has_modal && !app.has_pending {
			app.copy_selection()
		}
		return
	}
	if e.typ == .mouse_drag {
		if !app.has_modal && !app.has_pending {
			app.drag_select(e.x - 1, e.y - 1)
		}
		return
	}
	if e.typ == .mouse_scroll {
		if !app.has_modal && !app.has_pending {
			// NOTE: V term.ui inverts the wheel: SGR Cb=64 (physical
			// wheel-up) arrives as .down and Cb=65 (wheel-down) as .up
			// (termios_nix.c.v: `if typ & 1 == 0 { down } else { up }`).
			// Swap here so wheel-up shows older content. If V ever fixes
			// the mapping, this swap must be reverted.
			if e.direction == .down {
				app.follow = false
				app.view_top -= 3
				if app.view_top < 0 {
					app.view_top = 0
				}
			} else if e.direction == .up {
				app.view_top += 3
			}
		}
		return
	}
	if e.typ != .key_down {
		return
	}
	if app.has_pending {
		ch := if e.utf8 != '' { e.utf8 } else { e.ascii.ascii_str() }
		match ch.to_lower() {
			'y' {
				app.reply('allow')
			}
			'a' {
				app.reply('allow-always')
			}
			'n' {
				app.reply('deny')
			}
			else {}
		}
		if e.code == .escape {
			app.reply('deny')
		}
		return
	}
	is_ctrl := (int(e.modifiers) & int(ui.Modifiers.ctrl)) != 0
	is_shift := (int(e.modifiers) & int(ui.Modifiers.shift)) != 0
	is_alt := (int(e.modifiers) & int(ui.Modifiers.alt)) != 0
	// newline fallbacks that carry modifiers (terminals vary; shift may not arrive)
	if e.code == .enter && (is_ctrl || is_alt) {
		app.insert_newline()
		return
	}
	if is_ctrl {
		// ctrl+o is the guaranteed newline fallback: ctrl+j/ctrl+m are
		// indistinguishable from enter (ICRNL maps them all to \n),
		// and shift+enter only arrives distinctly on kitty-protocol terms.
		if e.code == .o {
			app.insert_newline()
			return
		}
		match e.code {
			.c { app.quit() }
			.d {
				// sessions modal steals ctrl+d to delete the marked item
				if app.has_modal && app.modal.selectable && app.modal.tag == 'sessions' {
					app.delete_marked_session()
				} else {
					app.quit()
				}
			}
			.w {
				if !app.has_modal && !app.has_pending {
					app.close_active_tab()
				}
			}
			else {}
		}
		return
	}
	// modal dialog open: picker keys or close keys, rest swallowed
	if app.has_modal {
		if app.modal.selectable {
			match e.code {
				.escape {
					app.close_modal()
					return
				}
				.enter {
					app.apply_modal()
					return
				}
				.up {
					if app.modal.sel > 0 {
						app.modal.sel--
					} else {
						app.modal.sel = app.modal.lines.len - 1
					}
					return
				}
				.down {
					app.modal.sel = (app.modal.sel + 1) % app.modal.lines.len
					return
				}
				else {}
			}
			mut ch := ''
			if e.utf8 != '' {
				ch = e.utf8
			} else if e.ascii >= 32 && e.ascii < 127 {
				ch = e.ascii.ascii_str()
			}
			if ch == 'q' || ch == 'Q' {
				app.close_modal()
			}
			return
		}
		if e.code == .escape || e.code == .enter {
			app.close_modal()
			return
		}
		mut ch2 := ''
		if e.utf8 != '' {
			ch2 = e.utf8
		} else if e.ascii >= 32 && e.ascii < 127 {
			ch2 = e.ascii.ascii_str()
		}
		if ch2 == 'q' || ch2 == 'Q' || ch2 == ' ' {
			app.close_modal()
		}
		return
	}
	match e.code {
		.enter {
			if is_shift || is_alt {
				app.insert_newline()
				return
			}
			if !app.busy && !app.has_pending {
				ms := app.cmd_matches()
				if ms.len > 0 {
					app.accept_completion(ms)
				} else {
					// @mention: accept the path and stay in the input
					// (a second enter submits)
					mm, _, _ := app.mention_matches()
					if mm.len > 0 {
						app.accept_mention(mm)
						return
					}
				}
			}
			app.submit()
		}
		.escape {
			app.input = ''
			app.cursor = 0
			app.comp_sel = 0
			app.sel_active = false
			app.isel_active = false
			app.input_scroll = 0
		}
		.tab {
			if !app.has_pending && !app.busy {
				ms := app.cmd_matches()
				if ms.len > 0 {
					app.accept_completion(ms)
				} else {
					mm, _, _ := app.mention_matches()
					if mm.len > 0 {
						app.accept_mention(mm)
					}
				}
			}
		}
		.backspace {
			if app.cursor > 0 && app.input.len > 0 {
				prev := prev_rune_start(app.input, app.cursor)
				app.input = app.input[..prev] + app.input[app.cursor..]
				app.cursor = prev
				app.comp_sel = 0
			}
		}
		.delete {
			if app.cursor < app.input.len {
				nxt := next_rune_start(app.input, app.cursor)
				app.input = app.input[..app.cursor] + app.input[nxt..]
				app.comp_sel = 0
			}
		}
		.home {
			a, _ := app.line_bounds()
			app.cursor = a
		}
		.end {
			_, b := app.line_bounds()
			app.cursor = b
		}
		.up {
			vw := input_wrap_w(app.term_w())
			if input_visuals(app.input, vw).len > 1 && app.move_cursor_vert(true, vw) {
				return
			}
			ms := app.cmd_matches()
			if ms.len > 0 {
				app.comp_sel = (app.comp_sel - 1 + ms.len) % ms.len
			} else {
				mm, _, _ := app.mention_matches()
				if mm.len > 0 {
					app.comp_sel = (app.comp_sel - 1 + mm.len) % mm.len
				} else {
					app.follow = false
					app.view_top -= 5
					if app.view_top < 0 {
						app.view_top = 0
					}
				}
			}
		}
		.down {
			vw := input_wrap_w(app.term_w())
			if input_visuals(app.input, vw).len > 1 && app.move_cursor_vert(false, vw) {
				return
			}
			ms := app.cmd_matches()
			if ms.len > 0 {
				app.comp_sel = (app.comp_sel + 1) % ms.len
			} else {
				mm, _, _ := app.mention_matches()
				if mm.len > 0 {
					app.comp_sel = (app.comp_sel + 1) % mm.len
				} else {
					app.view_top += 5
				}
			}
		}
		.page_up {
			app.follow = false
			app.view_top -= 20
			if app.view_top < 0 {
				app.view_top = 0
			}
		}
		.page_down {
			app.view_top += 20
		}
		.left {
			if app.cursor > 0 {
				app.cursor = prev_rune_start(app.input, app.cursor)
			}
		}
		.right {
			if app.cursor < app.input.len {
				app.cursor = next_rune_start(app.input, app.cursor)
			}
		}
		else {
			mut s := ''
			if e.utf8 != '' {
				s = e.utf8
			} else if e.ascii >= 32 && e.ascii < 127 {
				s = e.ascii.ascii_str()
			}
			if s != '' {
				// pasted text may carry newlines; normalize and keep them
				app.insert_text(s)
			}
		}
	}
}

fn prev_rune_start(s string, at int) int {
	mut i := at - 1
	for i > 0 && !is_utf8_leading(s[i]) {
		i--
	}
	return i
}

fn next_rune_start(s string, at int) int {
	mut i := at + 1
	for i < s.len && !is_utf8_leading(s[i]) {
		i++
	}
	return i
}

fn is_utf8_leading(b u8) bool {
	return b & 0xC0 != 0x80
}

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

fn frame(x voidptr) {
	mut app := unsafe { &App(x) }
	for _ in 0 .. 256 {
		mut ev := agent.UiEvent{}
		if app.evch.try_pop(mut ev) != .success {
			break
		}
		app.apply(ev)
	}
	app.spin++
	if app.spin % 60 == 0 {
		app.git_branch = git_branch()
	}
	app.draw()
}

fn (mut app App) draw() {
	mut ctx := app.ctx
	w := ctx.window_width
	h := ctx.window_height
	if w < 20 || h < 10 {
		return
	}
	ctx.clear()
	app.tab_hits = []TabHit{}
	// header: session tabs left, model info right
	right := '${app.cfg.model} · ${app.cfg.api}'
	mut rx := w - 1 - right.runes().len
	if rx < 4 {
		rx = 4
	}
	ctx.set_color(c_dim)
	app.text(rx, 0, right)
	ctx.reset()
	mut x := 1
	for i, s in app.sessions {
		tr := s.title.runes()
		tshow := if tr.len > 12 { tr[..12].string() + '…' } else { s.title }
		// busy tabs show a spinner-ish dot; pending approval shows '?'
		flag := if s.has_pending {
			'?'
		} else if s.busy {
			'●'
		} else {
			''
		}
		body := ' ${i + 1}:${tshow}${flag} '
		blen := body.runes().len
		if x + blen + 1 > rx - 2 {
			ctx.set_color(c_dim)
			app.text(x, 0, '+${app.sessions.len - i}')
			break
		}
		ctx.reset()
		if i == app.active {
			ctx.bold()
			ctx.set_color(c_user)
		} else {
			ctx.set_color(c_dim)
		}
		app.text(x, 0, body)
		app.tab_hits << TabHit{ x0: x, x1: x + blen, idx: i }
		ctx.reset()
		ctx.set_color(c_dim)
		app.text(x + blen, 0, '×')
		app.tab_hits << TabHit{ x0: x + blen, x1: x + blen + 1, idx: i, close: true }
		x += blen + 2
	}
	ctx.reset()
	ctx.set_color(c_dim)
	app.text(1, 1, '─'.repeat(w - 2))
	ctx.reset()
	// build visible lines
	ms := app.cmd_matches()
	// @mention popup shares the same floating box; slash wins when active
	mm, _, _ := app.mention_matches()
	mut pop_ids := ms.clone()
	mut pop_is_mention := false
	if ms.len == 0 && mm.len > 0 {
		pop_ids = mm.clone()
		pop_is_mention = true
	}
	if app.comp_sel >= pop_ids.len {
		app.comp_sel = 0
	}
	// completion popup window: at most pop_n rows, scrolled to selection
	// NOTE: popup is a true floating overlay — input stays fixed at the
	// bottom, popup draws over the transcript area.
	pending_h := if app.has_pending { 4 } else { 0 }
	// multiline input: wrap, grow upward (max_input_vis), scroll the rest.
	vis_w := input_wrap_w(w)
	vis_all := input_visuals(app.input, vis_w)
	total_vis := vis_all.len
	cur_vis, cur_col := cursor_to_visual(app.input, app.cursor, vis_w)
	app.input_scroll = ensure_input_scroll(app.input_scroll, cur_vis, total_vis)
	mut vis_count := total_vis - app.input_scroll
	if vis_count > max_input_vis {
		vis_count = max_input_vis
	}
	if vis_count < 1 {
		vis_count = 1
	}
	mut input_h := vis_count + 3
	mut view_h := h - 2 - input_h - pending_h - 1
	for view_h < 1 && vis_count > 1 {
		vis_count--
		input_h = vis_count + 3
		view_h = h - 2 - input_h - pending_h - 1
	}
	if view_h < 1 {
		view_h = 1
	}
	mut pop_n := pop_ids.len
	mut pop_off := 0
	// y_div is the input border row (stable, no popup offset).
	// The input border is always drawn identically. The popup is an
	// open-bottom box: top + sides only, its content sits directly on
	// the input border — one shared line, no double line, no padding.
	y_div := 2 + view_h + if app.has_pending { 2 } else { 0 }
	if pop_ids.len > 0 {
		mut max_n := y_div - 2 - 1
		if max_n < 1 {
			max_n = 1
		}
		if max_n > pop_ids.len {
			max_n = pop_ids.len
		}
		pop_n = max_n
		if app.comp_sel >= pop_off + pop_n {
			pop_off = app.comp_sel - pop_n + 1
		}
		if app.comp_sel < pop_off {
			pop_off = app.comp_sel
		}
	}
	comp_h := if pop_ids.len > 0 { pop_n + 1 } else { 0 }
	mut lines := []string{}
	mut colors := []ui.Color{}
	app.tool_heads = []ToolHead{}
	for bi, b in app.transcript {
		match b.kind {
			'user' {
				for wl in wrap(b.body, w - 4) {
					lines << wl
					colors << c_user
				}
			}
			'assistant' {
				for wl in wrap(b.body, w - 4) {
					lines << wl
					colors << ui.Color{ r: 230, g: 230, b: 230 }
				}
				lines << ''
				colors << c_dim
			}
			'tool' {
				sym := if b.open { '▾' } else { '▸' }
				hfirst := lines.len
				for wl in wrap('${sym} ' + b.head, w - 4) {
					lines << wl
					colors << c_tool
				}
				app.tool_heads << ToolHead{ blk: bi, first: hfirst, last: lines.len }
				if b.open {
					for wl in wrap('  └ ' + b.body, w - 4) {
						lines << wl
						colors << c_dim
					}
				}
			}
			'error' {
				for wl in wrap('✖ ' + b.body, w - 4) {
					lines << wl
					colors << c_err
				}
			}
			else {
				for wl in wrap('· ' + b.body, w - 4) {
					lines << wl
					colors << c_dim
				}
			}
		}
	}
	if app.streaming != '' {
		for wl in wrap(app.streaming, w - 4) {
			lines << wl
			colors << ui.Color{ r: 230, g: 230, b: 230 }
		}
	}
	if app.busy && app.streaming == '' && app.open_tool < 0 {
		frames := ['⠋', '⠙', '⠹', '⠸', '⠼', '⠾', '⠦', '⠧', '⠇', '⠏']
		lines << frames[app.spin % frames.len] + ' ' + app.status
		colors << c_dim
	}
	if app.follow {
		app.view_top = lines.len - view_h
	}
	if app.view_top < 0 {
		app.view_top = 0
	}
	mut max_top := lines.len - view_h
	if max_top < 0 {
		max_top = 0
	}
	if app.view_top > max_top {
		app.view_top = max_top
		app.follow = true
	}
	if app.view_top == max_top {
		app.follow = true
	}
	for i in 0 .. view_h {
		idx := app.view_top + i
		if idx < 0 || idx >= lines.len {
			break
		}
		if app.row_selected(idx) {
			app.draw_selected_row(2, 2 + i, lines[idx], colors[idx], idx)
		} else {
			ctx.set_color(colors[idx])
			app.text(2, 2 + i, lines[idx])
		}
	}
	ctx.reset()
	// snapshot for mouse selection mapping
	app.drawn = lines
	app.tview_h = view_h
	app.tview_top = app.view_top
	mut y := 2 + view_h
	// permission box
	if app.has_pending {
		ctx.set_color(c_tool)
		app.text(2, y, 'Allow `${app.pending.tool}`?  [y]es  [a]lways  [n]o')
		app.text(2, y + 1, app.pending.detail)
		ctx.reset()
		y += 2
	}
	// completion popup (slash commands or @mention files; full-width,
	// open bottom: the static input border closes it — single line,
	// no gap, no padding)
	if pop_ids.len > 0 {
		mut iw := w - 6
		if iw < 10 {
			iw = 10
		}
		top := y - comp_h
		ctx.set_color(c_dim)
		app.text(1, top, '┌' + '─'.repeat(w - 4) + '┐')
		for i in 0 .. pop_n {
			mi := pop_ids[pop_off + i]
			row := if pop_is_mention {
				'@' + app.mention_files[mi].path + if app.mention_files[mi].is_dir {
					'/'
				} else {
					''
				}
			} else {
				cmd_list[mi].name + '  ' + cmd_list[mi].desc
			}
			rs := row.runes()
			cell := if rs.len > iw { rs[..iw].string() } else { row + ' '.repeat(iw - rs.len) }
			ctx.reset()
			if pop_off + i == app.comp_sel {
				ctx.bold()
				ctx.set_color(c_user)
			} else {
				ctx.set_color(c_dim)
			}
			app.text(1, top + 1 + i, '│ ${cell} │')
		}
		ctx.reset()
	}
	// input box (rounded, opencode-style; grows upward, max max_input_vis rows)
	prompt := if app.busy { '· ' } else { '' }
	app.input_y0 = y + 1
	app.input_rows = vis_count
	app.input_y = app.input_y0 + (cur_vis - app.input_scroll)
	app.input_x0 = 3 + prompt.runes().len
	ctx.set_color(c_dim)
	app.text(1, y, '╭' + '─'.repeat(w - 4) + '╮')
	for i in 0 .. vis_count {
		app.text(1, y + 1 + i, '│')
		app.text(w - 2, y + 1 + i, '│')
	}
	arow := y + 1 + vis_count
	app.text(1, arow, '│')
	app.text(w - 2, arow, '│')
	app.text(1, arow + 1, '╰' + '─'.repeat(w - 4) + '╯')
	ctx.reset()
	// input rows (prompt on first visual row, indent on continuations)
	mut sa := -1
	mut sb := -1
	if app.isel_active {
		sa = app.isel_a
		sb = app.isel_b
		if sb < sa {
			sa, sb = sb, sa
		}
		if sa < 0 {
			sa = 0
		}
	}
	ctx.bold()
	mspans := mention_spans_all(app.input)
	for i in 0 .. vis_count {
		g := app.input_scroll + i
		if g < 0 || g >= vis_all.len {
			continue
		}
		v := vis_all[g]
		row_y := y + 1 + i
		prefix := if g == 0 { prompt } else { '' }
		vrs := v.text.runes()
		if sa >= 0 && sb > sa && sb > v.start && sa < v.end {
			mut ovs := sa
			if ovs < v.start {
				ovs = v.start
			}
			mut ove := sb
			if ove > v.end {
				ove = v.end
			}
			if ove > ovs {
				lo := ovs - v.start
				hi := ove - v.start
				pre := prefix + vrs[..lo].string()
				mid := vrs[lo..hi].string()
				post := if hi < vrs.len { vrs[hi..].string() } else { '' }
				app.text(3, row_y, pre)
				ctx.reset()
				ctx.set_color(c_sel_fg)
				ctx.set_bg_color(c_sel_bg)
				app.text(3 + pre.runes().len, row_y, mid)
				ctx.reset()
				ctx.bold()
				if post != '' {
					app.text(3 + pre.runes().len + mid.runes().len, row_y, post)
				}
				continue
			}
		}
		// @mentions draw in c_mention; the rest in the default input color.
		// (mouse selection above takes precedence while it overlaps a row)
		app.text(3, row_y, prefix)
		mut mx := 3 + prefix.runes().len
		mut ri := 0
		for sp in mspans {
			if sp.end <= v.start || sp.start >= v.end {
				continue
			}
			mut lo := sp.start - v.start
			if lo < 0 {
				lo = 0
			}
			mut hi := sp.end - v.start
			if hi > vrs.len {
				hi = vrs.len
			}
			if lo > ri {
				app.text(mx, row_y, vrs[ri..lo].string())
				mx += lo - ri
			}
			if hi > lo {
				ctx.reset()
				ctx.bold()
				ctx.set_color(c_mention)
				app.text(mx, row_y, vrs[lo..hi].string())
				mx += hi - lo
				ctx.reset()
				ctx.bold()
			}
			ri = hi
		}
		if ri < vrs.len {
			app.text(mx, row_y, vrs[ri..].string())
		}
	}
	ctx.reset()
	// agent row: active agent name + model
	ctx.bold()
	ctx.set_color(c_head)
	app.text(3, arow, app.ag.agent_id)
	ctx.reset()
	ctx.set_color(c_dim)
	arow_info := '  ${app.cfg.model} · ${app.cfg.api}'
	app.text(3 + app.ag.agent_id.runes().len, arow, arow_info)
	ctx.reset()
	ctx.set_color(c_dim)
	app.text(1, arow + 1, '╰' + '─'.repeat(w - 4) + '╯')
	ctx.reset()
	// footer (replaces the old status bar): cwd:branch left, usage right.
	// transient status takes the left slot while it is not 'ready'.
	mut fleft := short_cwd()
	if app.git_branch != '' {
		fleft += ':' + app.git_branch
	}
	if app.status != 'ready' {
		fleft = app.status
	}
	hints := '/help'
	mut fright := usage_ph
	if fleft.runes().len + 1 + usage_ph.runes().len + 2 + hints.runes().len <= w - 2 {
		fright = usage_ph + '  ' + hints
	}
	fr := fright.runes()
	mut frx := w - 1 - fr.len
	if frx < 1 {
		frx = 1
	}
	max_fl := frx - 1 - 1
	flrs := fleft.runes()
	mut fcell := fleft
	if max_fl <= 0 {
		fcell = ''
	} else if flrs.len > max_fl {
		if max_fl > 8 {
			fcell = '…' + flrs[flrs.len - max_fl + 1..].string()
		} else {
			fcell = flrs[..max_fl].string()
		}
	}
	ctx.set_color(c_dim)
	if fcell != '' {
		app.text(1, h - 1, fcell)
	}
	app.text(frx, h - 1, fright)
	ctx.reset()
	// toast (top-right overlay, above transcript, below modal)
	if app.has_toast() {
		mrs := app.toast_msg.runes()
		tx0, tmw, tlen := toast_layout(w, mrs.len)
		tcell := if mrs.len > tlen { mrs[..tlen - 1].string() + '…' } else { app.toast_msg }
		ty0 := 2
		app.toast_x0 = tx0
		app.toast_x1 = tx0 + tmw
		app.toast_y0 = ty0
		app.toast_y1 = ty0 + 3
		ctx.set_color(c_dim)
		app.text(tx0, ty0, '╭' + '─'.repeat(tmw - 2) + '╮')
		app.text(tx0, ty0 + 2, '╰' + '─'.repeat(tmw - 2) + '╯')
		ctx.reset()
		ctx.bold()
		ctx.set_color(c_head)
		app.text(tx0, ty0 + 1, '│')
		ctx.reset()
		ctx.set_color(c_bright)
		app.text(tx0 + 1, ty0 + 1, ' ${tcell} ')
		ctx.set_color(c_dim)
		app.text(tx0 + 1 + 1 + tlen + 1, ty0 + 1, '×│')
		ctx.reset()
	}
	// modal dialog (centered overlay, drawn last so it floats on top)
	if app.has_modal {
		hint := if app.modal.selectable && app.modal.tag == 'sessions' {
			'up/down select · enter switch · ctrl+d delete · esc close'
		} else if app.modal.selectable {
			'up/down select · enter use · esc close'
		} else {
			'esc close'
		}
		mut mw := app.modal.title.runes().len + 4
		for ln in app.modal.lines {
			l := ln.runes().len + 4
			if l > mw {
				mw = l
			}
		}
		if mw < hint.runes().len + 6 {
			mw = hint.runes().len + 6
		}
		if mw > w - 2 {
			mw = w - 2
		}
		if mw < 10 {
			mw = 10
		}
		iw := mw - 4
		mut vis := app.modal.lines.clone()
		mut max_vis := h - 9
		if max_vis < 1 {
			max_vis = 1
		}
		mut vis_off := 0
		if app.modal.selectable && app.modal.sel >= max_vis {
			vis_off = app.modal.sel - max_vis + 1
		}
		if vis.len > vis_off + max_vis {
			vis = vis[vis_off..vis_off + max_vis]
			vis << '…'
		} else if vis_off > 0 {
			vis = vis[vis_off..]
		}
		mh := vis.len + 4
		x0 := (w - mw) / 2
		y0 := (h - mh) / 2
		ctx.set_color(c_dim)
		app.text(x0, y0, '┌' + '─'.repeat(mw - 2) + '┐')
		ctx.reset()
		ctx.bold()
		ctx.set_color(c_head)
		trs := app.modal.title.runes()
		tcell := if trs.len > iw {
			trs[..iw].string()
		} else {
			app.modal.title + ' '.repeat(iw - trs.len)
		}
		app.text(x0, y0 + 1, '│ ${tcell} │')
		for i, ln in vis {
			ctx.reset()
			if app.modal.selectable && vis_off + i == app.modal.sel {
				ctx.bold()
				ctx.set_color(c_user)
			} else {
				ctx.set_color(c_dim)
			}
			rs := ln.runes()
			cell := if rs.len > iw { rs[..iw].string() } else { ln + ' '.repeat(iw - rs.len) }
			app.text(x0, y0 + 2 + i, '│ ${cell} │')
		}
		ctx.reset()
		ctx.set_color(c_dim)
		hrs := hint.runes()
		hcell := if hrs.len > iw { hrs[..iw].string() } else { hint + ' '.repeat(iw - hrs.len) }
		app.text(x0, y0 + 2 + vis.len, '│ ${hcell} │')
		app.text(x0, y0 + 3 + vis.len, '└' + '─'.repeat(mw - 2) + '┘')
		ctx.reset()
	}
	// cursor (multiline: col within its visual row)
	ccx := 3 + prompt.runes().len + cur_col
	ccy := app.input_y0 + (cur_vis - app.input_scroll)
	ctx.set_cursor_position(ccx + 1, ccy + 1)
	ctx.flush()
}

// draw_selected_row draws one transcript row with the selected span highlighted.
fn (mut app App) draw_selected_row(x int, y int, line string, fg ui.Color, idx int) {
	mut ctx := app.ctx
	s0, s1 := app.sel_range(idx)
	if s0 < 0 {
		ctx.set_color(fg)
		app.text(x, y, line)
		return
	}
	rs := line.runes()
	before := rs[..s0].string()
	mid := rs[s0..s1].string()
	after := if s1 < rs.len { rs[s1..].string() } else { '' }
	ctx.reset()
	if before != '' {
		ctx.set_color(fg)
		app.text(x, y, before)
	}
	ctx.reset()
	ctx.set_color(c_sel_fg)
	ctx.set_bg_color(c_sel_bg)
	app.text(x + s0, y, mid)
	ctx.reset()
	if after != '' {
		ctx.set_color(fg)
		app.text(x + s1, y, after)
	}
}

// text draws at 0-based coords (term.ui passes them raw to 1-based ANSI CSI).
fn (mut app App) text(x int, y int, s string) {
	app.ctx.draw_text(x + 1, y + 1, s)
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
