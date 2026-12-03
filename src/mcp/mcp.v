module mcp

import config
import llm
import os
import sync

// McpToolInfo is one discovered MCP tool: display is the OpenCode-style
// `server.tool` name shown in the UI; wire is the sanitized function name
// actually sent to the OpenAI-compatible API (dots are not allowed there).
pub struct McpToolInfo {
pub:
	server      string
	name        string
	display     string
	wire        string
	description string
	schema      string
}

// McpTarget resolves a wire name back to its owning server + tool.
pub struct McpTarget {
pub:
	server string
	tool   string
}

// ServerStatus is a UI-facing snapshot of one configured server.
pub struct ServerStatus {
pub:
	name      string
	transport string
	enabled   bool
	ok        bool
	err       string
	ntools    int
}

// sanitize maps an arbitrary name to [A-Za-z0-9_] for the LLM wire.
// Capped so `mcp_<server>_<tool>` stays within the 64-char API limit.
pub fn sanitize(s string) string {
	mut out := []u8{cap: s.len}
	for i := 0; i < s.len; i++ {
		c := s[i]
		if (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || (c >= `0` && c <= `9`)
			|| c == `_` {
			out << c
		} else {
			out << `_`
		}
	}
	mut r := out.bytestr()
	if r.len > 24 {
		r = r[..24]
	}
	if r == '' {
		r = 'tool'
	}
	return r
}

// wire_name is the function name sent to the model for server+tool.
pub fn wire_name(server string, tool string) string {
	w := 'mcp_${sanitize(server)}_${sanitize(tool)}'
	if w.len > 64 {
		return w[..64]
	}
	return w
}

// display_name is the OpenCode-style `server.tool` name shown in the UI.
pub fn display_name(server string, tool string) string {
	return '${server}.${tool}'
}

// McpHandle is one configured server: process (local) or endpoint (remote)
// plus its discovered tools and last connection state.
pub struct McpHandle {
pub:
	name string
mut:
	conf     config.McpConf
	mu       sync.Mutex
	proc     &os.Process = unsafe { nil }
	has_proc bool
	buf      string
	next_id  int = 1
	tools    []McpToolInfo
	ok       bool
	err      string
	session  string // remote Mcp-Session-Id (empty until assigned)
}

// Registry owns all configured MCP servers. Handles are created at startup
// (start_all) and toggled from the /mcp modal; workers only call into it.
pub struct Registry {
mut:
	handles  map[string]&McpHandle
	order    []string
	targets  map[string]McpTarget // wire -> target
	displays map[string]string    // wire -> display
	tools    []llm.ToolDef
	mu       sync.Mutex
}

pub fn new_registry() &Registry {
	return &Registry{}
}

// start_all (re)builds every configured server; failures stay visible as
// status rows instead of aborting startup.
pub fn (mut r Registry) start_all(cfg config.Config) {
	r.mu.lock()
	r.handles = {}
	r.order = []
	r.targets = {}
	r.displays = {}
	r.tools = []
	r.mu.unlock()
	mut names := cfg.mcp.keys()
	names.sort()
	for n in names {
		mc := cfg.mcp[n] or { continue }
		r.connect(n, mc)
	}
}

// connect starts one server (or records a disabled/failed placeholder)
// and rebuilds the shared tool index.
pub fn (mut r Registry) connect(name string, conf config.McpConf) {
	mut h := &McpHandle{
		name: name
		conf: conf
	}
	if !conf.enabled {
		h.ok = false
		h.err = 'disabled'
		r.put_handle(name, h)
		r.rebuild()
		return
	}
	if conf.transport == 'remote' {
		h.connect_remote()
	} else {
		h.connect_local()
	}
	r.put_handle(name, h)
	r.rebuild()
}

fn (mut r Registry) put_handle(name string, h &McpHandle) {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	if name !in r.handles {
		r.order << name
	}
	r.handles[name] = h
}

// rebuild refreshes the wire/target/display/tool index from all handles.
fn (mut r Registry) rebuild() {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	r.targets = {}
	r.displays = {}
	r.tools = []
	for _, name in r.order {
		h := r.handles[name] or { continue }
		if !h.ok {
			continue
		}
		for t in h.tools {
			r.targets[t.wire] = McpTarget{ server: name, tool: t.name }
			r.displays[t.wire] = t.display
			schema := if t.schema == '' { '{"type":"object","properties":{}}' } else { t.schema }
			desc := if t.description == '' { t.display } else { '[${name}] ${t.description}' }
			r.tools << llm.ToolDef{ name: t.wire, description: desc, parameters: schema }
		}
	}
}

// resolve accepts a wire name or a `server.tool` display name.
pub fn (mut r Registry) resolve(name string) (string, bool) {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	if name in r.targets {
		return name, true
	}
	for wire, d in r.displays {
		if d == name {
			return wire, true
		}
	}
	return '', false
}

// is_mcp_tool reports whether name is a known MCP tool (either form).
pub fn (mut r Registry) is_mcp_tool(name string) bool {
	_, ok := r.resolve(name)
	return ok
}

// display_of maps a wire name to its `server.tool` form (wire on miss).
pub fn (mut r Registry) display_of(wire string) string {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.displays[wire] or { wire }
}

// display_map returns a wire -> display snapshot for agent copies.
pub fn (mut r Registry) display_map() map[string]string {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.displays.clone()
}

// tool_snapshot returns the LLM tool defs for all connected servers.
pub fn (mut r Registry) tool_snapshot() []llm.ToolDef {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.tools.clone()
}

// server_names returns configured server names in stable (sorted) order.
pub fn (mut r Registry) server_names() []string {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.order.clone()
}

// statuses returns one row per configured server.
pub fn (mut r Registry) statuses() []ServerStatus {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	mut out := []ServerStatus{cap: r.order.len}
	for _, name in r.order {
		h := r.handles[name] or { continue }
		out << ServerStatus{
			name:      name
			transport: h.conf.transport
			enabled:   h.conf.enabled
			ok:        h.ok
			err:       h.err
			ntools:    h.tools.len
		}
	}
	return out
}

// status_lines renders /mcp modal rows (index-aligned with server_names).
// With no servers configured a placeholder row explains what to do;
// the modal then never has zero rows (zero rows crashed modal nav).
pub fn (mut r Registry) status_lines() []string {
	mut out := []string{}
	for s in r.statuses() {
		if !s.enabled {
			out << '○ ${s.name} (${s.transport}) — disabled'
		} else if s.ok {
			out << '● ${s.name} (${s.transport}) — ${s.ntools} tools'
		} else {
			out << '✖ ${s.name} (${s.transport}) — ${s.err}'
		}
	}
	if out.len == 0 {
		out << '(no MCP servers configured — add "mcp" to vcode.json)'
	}
	return out
}

// is_enabled reports the configured enabled flag for a server.
pub fn (mut r Registry) is_enabled(name string) bool {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	h := r.handles[name] or { return false }
	return h.conf.enabled
}

// set_enabled flips a server on/off, persists vcode.json, and applies it.
pub fn (mut r Registry) set_enabled(name string, enabled bool, mut cfg config.Config) string {
	mut mc := cfg.mcp[name] or { return 'unknown server ${name}' }
	mc.enabled = enabled
	cfg.mcp[name] = mc
	cfg.save()
	if enabled {
		r.connect(name, mc)
		r.mu.lock()
		h := r.handles[name] or {
			r.mu.unlock()
			return 'mcp ${name}: enabled (no handle)'
		}
		ok := h.ok
		err := h.err
		n := h.tools.len
		r.mu.unlock()
		if ok {
			return 'mcp ${name}: enabled (${n} tools)'
		}
		return 'mcp ${name}: failed — ${err}'
	}
	r.stop(name)
	return 'mcp ${name}: disabled'
}

// reconnect restarts one server with its stored config.
pub fn (mut r Registry) reconnect(name string) string {
	r.mu.lock()
	h := r.handles[name] or {
		r.mu.unlock()
		return 'unknown server ${name}'
	}
	conf := h.conf
	r.mu.unlock()
	r.connect(name, conf)
	r.mu.lock()
	nh := r.handles[name] or {
		r.mu.unlock()
		return 'mcp ${name}: reconnected (no handle)'
	}
	ok := nh.ok
	err := nh.err
	n := nh.tools.len
	r.mu.unlock()
	if ok {
		return 'mcp ${name}: ok (${n} tools)'
	}
	return 'mcp ${name}: failed — ${err}'
}

// stop terminates one server's process and marks it unavailable.
pub fn (mut r Registry) stop(name string) {
	r.mu.lock()
	mut h := r.handles[name] or {
		r.mu.unlock()
		return
	}
	r.mu.unlock()
	h.close()
	h.mu.lock()
	h.err = 'disabled'
	h.conf.enabled = false
	h.mu.unlock()
	r.rebuild()
}

// stop_all terminates every local server child process.
pub fn (mut r Registry) stop_all() {
	names := r.server_names()
	for n in names {
		r.mu.lock()
		h := r.handles[n] or {
			r.mu.unlock()
			continue
		}
		r.mu.unlock()
		h.close()
	}
}

// call_tool routes a tools/call to the owning server.
// Returns (text, is_error). Accepts wire or display names.
pub fn (mut r Registry) call_tool(wire_or_display string, args_json string) (string, bool) {
	wire, ok := r.resolve(wire_or_display)
	if !ok {
		return 'unknown MCP tool: ${wire_or_display}', true
	}
	r.mu.lock()
	t := r.targets[wire] or {
		r.mu.unlock()
		return 'unknown MCP tool: ${wire_or_display}', true
	}
	h := r.handles[t.server] or {
		r.mu.unlock()
		return 'MCP server ${t.server} unavailable', true
	}
	r.mu.unlock()
	if !h.ok {
		return 'MCP server ${t.server} unavailable: ${h.err}', true
	}
	return h.call(t.tool, args_json)
}
