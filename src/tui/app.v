module tui

import agent
import config
import mcp
import os
import term.ui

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
	// MCP servers start here (non-fatal: failures stay visible in /mcp).
	mut reg := mcp.new_registry()
	reg.start_all(cfg)
	app.mcp = reg
	app.has_mcp = true
	app.ag.bind_mcp(reg)
	app.sessions = [Session{ id: 's1', title: 'New Session', model: cfg.model, agent: cfg.agent, status: 'ready' }]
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
	if app.has_mcp {
		app.mcp.stop_all()
	}
	print('\x1b[<u')
	os.flush()
	exit(0)
}
