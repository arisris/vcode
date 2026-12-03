module tui

import config

// reload_config re-reads every config layer (global <- project <- env) and
// swaps the result into the live app and its agent. Triggered by /reload,
// so hand-edited vcode.json files (or changed env) apply without restart.
// MCP servers are intentionally left alone: toggle/reconnect them via /mcp.
fn (mut app App) reload_config() {
	cfg, srcs := config.reload()
	app.cfg = cfg
	app.ag.cfg = cfg
	app.ag.client.model = cfg.model
	app.save_current()
	if srcs.len == 0 {
		app.status = 'config reloaded (defaults + env)'
	} else {
		app.status = 'config reloaded from ${srcs.join(', ')}'
	}
	app.follow = true
}
