module tui

import agent
import config
import llm
import mcp
import term.ui

const c_user = ui.Color{ r: 120, g: 220, b: 140 }

// user-message bubble background: a deep slate, only a shade above black so
// the block reads as structure rather than a bright panel.
const c_user_bg = ui.Color{ r: 20, g: 22, b: 28 }

// left accent bar of the user bubble (matches the reference chat panel)
const c_user_bar = ui.Color{ r: 88, g: 132, b: 204 }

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

// markdown: inline/block code and single-asterisk emphasis
const c_md_code = ui.Color{ r: 178, g: 205, b: 178 }

const c_md_ital = ui.Color{ r: 205, g: 210, b: 225 }

// spinner frames for loading states (header tab mark + transcript status;
// opencode's SPINNER_FRAMES, braille ascending)
const spin_frames = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏']

// active session tab background (inactive tabs stay unhighlighted)
const c_tab_bg = ui.Color{ r: 55, g: 60, b: 78 }

// modal dialog background (opaque panel so the input box and transcript
// behind it never bleed through the gaps)
const c_modal_bg = ui.Color{ r: 26, g: 30, b: 46 }

// modal_max_w caps dialog width on wide terminals (matches the
// centered new-session input width so panels fully cover it)
const modal_max_w = 72

struct Block {
mut:
	kind    string // 'user' | 'assistant' | 'tool' | 'error' | 'info'
	head    string // tool: concise arg summary (legacy: raw `tool(args)` head)
	body    string // tool: output text (legacy: `detail: output`)
	open    bool   // tool blocks: expanded result (default collapsed)
	tool    string // tool blocks: display name ('' = legacy block)
	status  string // tool blocks: running|ok|failed|denied|cancelled|answered
	call_id string // tool blocks: wire call id (matches tool_result to its row)
}

// ToolHead maps a tool block to its head rows in drawn-line coords. A head
// with group=true is an activity-group header (toggles the whole run via
// App.group_open); otherwise it toggles that block's own expanded body.
struct ToolHead {
	blk   int // index into transcript
	first int // first drawn line of the head
	last  int // one past the last drawn line of the head
	group bool
}

// Bubble is the background extent of one user-message row: painted before
// the text so the message reads as a padded block.
struct Bubble {
	x0 int // 0-based first painted column
	w  int // painted width in cells
	bg ui.Color
}

// MdCache memoizes a rendered markdown block keyed by its body and width.
// The transcript is re-laid-out every frame; without this the parser would
// rerun over every assistant reply on each spinner tick.
struct MdCache {
mut:
	body  string
	width int
	lines []MdLine
}

struct Pending {
mut:
	tool    string
	detail  string
	call_id string
}

// QuestionState is the interactive `question` tool UI (opencode parity):
// one question at a time, options + always-available custom answer.
struct QuestionState {
mut:
	call_id string
	sid     string
	headers []string
	asks    []string
	multi   []bool
	labels  [][]string
	descs   [][]string
	q_idx   int    // current question
	opt_sel int    // cursor among options + custom row (last)
	picked  []bool // selected set for current question (len options)
	answers [][]string
	custom  string
}

// PermHit is a clickable approval-card button (0-based coords, same as text()).
struct PermHit {
	x0     int // inclusive
	x1     int // exclusive
	y      int
	action string // 'allow' | 'allow-always' | 'deny'
}

struct CmdInfo {
	name string
	desc string
}

const cmd_list = [
	CmdInfo{'/agent', 'select agent (plan/build)'},
	CmdInfo{'/clear', 'clear transcript'},
	CmdInfo{'/compact', 'shrink context (summarize)'},
	CmdInfo{'/exit', 'quit'},
	CmdInfo{'/help', 'show help'},
	CmdInfo{'/mcp', 'list MCP servers'},
	CmdInfo{'/model', 'select model'},
	CmdInfo{'/new', 'new session'},
	CmdInfo{'/perms', 'view/change tool permissions'},
	CmdInfo{'/reload', 'reload config files'},
	CmdInfo{'/resume', 'load saved session'},
	CmdInfo{'/sessions', 'list sessions'},
]

// aliases resolve to a main command; they never appear in the popup
// but typing them still matches (and submits) their target.
const cmd_aliases = {
	'/q':           '/exit'
	'/quit':        '/exit'
	'/permissions': '/perms'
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
	id           string
	title        string
	untitled     bool = true
	transcript   []Block
	history      []llm.Message
	model        string
	agent        string = 'build'
	view_top     int
	follow       bool = true
	busy         bool
	streaming    string
	status       string = 'ready'
	pending      Pending
	has_pending  bool
	perm_sel     int // approval-card button (0=yes, 1=always, 2=no)
	question     QuestionState
	has_question bool
	// just_done stamps a finished turn: '~' shows whenever the tab is
	// active (hidden while inactive, like the cross); /clear resets it
	just_done bool
	open_tool int = -1
	open_call string
}

// TabHit is a clickable header region (0-based coords, same as text()).
// A hit with idx == -1 is the '+' new-session button.
struct TabHit {
	x0    int
	x1    int // exclusive
	idx   int // session index
	close bool
}

pub struct App {
mut:
	ctx          &ui.Context = unsafe { nil }
	cfg          config.Config
	ag           agent.Agent
	evch         chan agent.UiEvent
	replych      chan string
	transcript   []Block
	streaming    string
	input        string
	cursor       int // byte offset into input
	view_top     int
	follow       bool = true
	busy         bool
	status       string
	spin         int
	pending      Pending
	has_pending  bool
	perm_sel     int // approval-card button (0=yes, 1=always, 2=no)
	question     QuestionState
	has_question bool
	modal        Modal
	has_modal    bool
	// model picker items (parallel to modal.lines when tag == 'model')
	model_items []string
	// agent picker items (parallel to modal.lines when tag == 'agent')
	agent_items []string
	// mcp picker state (parallel to modal.lines when tag == 'mcp')
	mcp_names []string
	// resume picker items: saved session ids (parallel to modal.lines)
	resume_items []string
	// shared MCP registry (servers started at launch, toggled via /mcp)
	mcp     &mcp.Registry = unsafe { nil }
	has_mcp bool
	// sessions (tabs); active is the visible one
	sessions []Session
	active   int
	next_sid int = 2
	// compacting guards overlapping /compact runs (summary arrives via event)
	compacting bool
	tab_hits   []TabHit
	// mouse hover position, 0-based coords (drives hover-only UI like tab ×)
	hover_x int = -1
	hover_y int = -1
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
	// drawn input box geometry (narrow + centered on empty sessions,
	// full-width once the session has content; 0 = unset/headless)
	input_bx   int
	input_bw   int
	git_branch string
	// last drawn transcript rows + view (for selection mapping)
	drawn     []string
	drawn_x   []int // per-row text origin in 0-based cols (bubble rows inset)
	tview_h   int
	tview_top int
	// tool head hitboxes (drawn-line ranges) for expand/collapse on click
	tool_heads []ToolHead
	// activity-group expansion, keyed 'session_id:first_block_idx' so tab
	// switches keep each session's collapsed/expanded runs (view-only state,
	// never persisted)
	group_open map[string]bool
	// approval-card button hitboxes (rebuilt every draw while pending)
	perm_hits []PermHit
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
	// markdown render caches: transcript blocks by index, plus the live
	// streaming text (re-parsed only when its source or width changes)
	md_blocks     []MdCache
	md_stream_src string
	md_stream_w   int
	md_stream_out []MdLine
	// @mention completion (file paths, cwd-relative)
	mention_files []MentionItem
	mention_at    int = -1 // '@' byte pos the cache was built for
}
