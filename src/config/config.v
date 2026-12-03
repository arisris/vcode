module config

import json2
import os

// Permission policy values: 'allow' | 'ask' | 'deny'
pub struct Permissions {
pub mut:
	read  string = 'allow'
	write string = 'ask'
	edit  string = 'ask'
	bash  string = 'ask'
	glob  string = 'allow'
	grep  string = 'allow'
	list  string = 'allow'
}

// McpConf describes one MCP server. transport is 'local' (stdio child
// process) or 'remote' (Streamable HTTP / SSE endpoint).
pub struct McpConf {
pub mut:
	transport string = 'local'
	command   []string
	env       map[string]string
	url       string
	headers   map[string]string
	enabled   bool = true
	timeout_s int  = 30
}

pub struct Config {
pub mut:
	base_url string = 'https://api.openai.com/v1'
	api_key  string
	model    string = 'gpt-4o-mini'
	// default primary agent id: 'build' | 'plan'
	agent string = 'build'
	// api wire: 'chat' | 'responses' | 'auto' (try responses, fall back to chat)
	api       string = 'chat'
	max_steps int    = 25
	timeout_s int    = 600
	perms     Permissions
	mcp       map[string]McpConf
}

pub fn config_path() string {
	return os.join_path(os.home_dir(), '.config', 'vcode', 'vcode.json')
}

// load_dotenv parses `./.env` (KEY=VALUE per line, `#` comments,
// optional `export ` prefix and surrounding quotes) and exports keys
// that are not already set in the real environment.
fn load_dotenv() {
	data := os.read_file('.env') or { return }
	for line in data.split_into_lines() {
		mut s := line.trim_space()
		if s == '' || s.starts_with('#') {
			continue
		}
		if s.starts_with('export ') {
			s = s[7..].trim_space()
		}
		idx := s.index('=') or { continue }
		key := s[..idx].trim_space()
		if key == '' {
			continue
		}
		mut val := s[idx + 1..].trim_space()
		if val.len >= 2
			&& ((val.starts_with('"') && val.ends_with('"'))
				|| (val.starts_with("'") && val.ends_with("'"))) {
			val = val[1..val.len - 1]
		}
		if _ := os.getenv_opt(key) {
			continue
		}
		os.setenv(key, val, false)
	}
}

// load reads ~/.config/vcode/vcode.json (if present) and applies
// VCODE_*/OPENAI_* environment overrides. Writes defaults on first run.
// A `./.env` file (if present) is loaded first; real environment wins.
pub fn load() Config {
	load_dotenv()
	mut c := Config{}
	path := config_path()
	if os.is_file(path) {
		data := os.read_file(path) or { '' }
		if data != '' {
			c = json2.decode[Config](data) or { Config{} }
		}
	} else {
		c.save()
	}
	if v := os.getenv_opt('VCODE_BASE_URL') {
		c.base_url = v
	} else if v := os.getenv_opt('OPENAI_BASE_URL') {
		c.base_url = v
	}
	if v := os.getenv_opt('VCODE_API_KEY') {
		c.api_key = v
	} else if v := os.getenv_opt('OPENAI_API_KEY') {
		c.api_key = v
	}
	if v := os.getenv_opt('VCODE_MODEL') {
		c.model = v
	} else if v := os.getenv_opt('OPENAI_MODEL') {
		c.model = v
	}
	if v := os.getenv_opt('VCODE_AGENT') {
		c.agent = v.to_lower()
	}
	if c.agent != 'plan' && c.agent != 'build' {
		c.agent = 'build'
	}
	if v := os.getenv_opt('VCODE_API') {
		c.api = v.to_lower()
	}
	if c.max_steps <= 0 {
		c.max_steps = 25
	}
	if c.timeout_s <= 0 {
		c.timeout_s = 600
	}
	for _, mut mc in c.mcp {
		if mc.transport != 'remote' {
			mc.transport = 'local'
		}
		if mc.timeout_s <= 0 {
			mc.timeout_s = 30
		}
	}
	return c
}

pub fn (c Config) save() {
	path := config_path()
	dir := os.dir(path)
	if !os.is_dir(dir) {
		os.mkdir_all(dir) or { return }
	}
	os.write_file(path, json2.encode(c)) or {}
}

pub fn (c Config) chat_url() string {
	return c.base_url.trim_string_right('/') + '/chat/completions'
}

pub fn (c Config) responses_url() string {
	return c.base_url.trim_string_right('/') + '/responses'
}

// policy_for returns the configured policy for a tool name.
pub fn (c Config) policy_for(tool string) string {
	return match tool {
		'read' { c.perms.read }
		'write' { c.perms.write }
		'edit' { c.perms.edit }
		'bash' { c.perms.bash }
		'glob' { c.perms.glob }
		'grep' { c.perms.grep }
		'list' { c.perms.list }
		else { 'ask' }
	}
}
