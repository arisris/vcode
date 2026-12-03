module config

import json2
import os

// Permission policy values: 'allow' | 'ask' | 'deny'
pub struct Permissions {
pub mut:
	read      string = 'allow'
	write     string = 'ask'
	edit      string = 'ask'
	bash      string = 'ask'
	glob      string = 'allow'
	grep      string = 'allow'
	list      string = 'allow'
	webfetch  string = 'ask'
	todowrite string = 'ask'
	todoread  string = 'allow'
	question  string = 'allow'
	diagnose  string = 'ask'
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

// Provider is one named OpenAI-compatible endpoint. api_key_env names
// the environment variable holding its key (preferred over storing the
// key in vcode.json); api_key is an optional direct key fallback.
pub struct Provider {
pub mut:
	name        string
	base_url    string
	api_key_env string
	api_key     string
	model       string
	// api wire: 'chat' | 'responses' | 'auto'
	api string = 'chat'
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
	// provider selects one entry of providers by name ('' = legacy fields).
	provider  string
	providers []Provider
	// rules holds granular per-tool arg patterns; `!`-prefixed deny.
	rules map[string][]string
	perms Permissions
	mcp   map[string]McpConf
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

// norm_policy cleans a policy string: lowercase, trimmed, and only
// 'allow' | 'ask' | 'deny' pass through — anything else keeps fallback
// (decide() would treat garbage as ask anyway, but clean values here
// keep the saved config and any UI display predictable).
fn norm_policy(v string, fallback string) string {
	p := v.trim_space().to_lower()
	return if p == 'allow' || p == 'ask' || p == 'deny' { p } else { fallback }
}

// perm_tools lists builtin tools in stable (help/modal) order.
pub const perm_tools = ['read', 'write', 'edit', 'bash', 'glob', 'grep', 'list', 'webfetch', 'todowrite',
	'todoread', 'question', 'diagnose']

// perm_descs is a one-line hint per tool for the /perms modal.
pub const perm_descs = {
	'read':      'read files'
	'write':     'create/overwrite files'
	'edit':      'patch files'
	'bash':      'run shell commands'
	'glob':      'find files by pattern'
	'grep':      'search file contents'
	'list':      'list directories'
	'webfetch':  'fetch URLs'
	'todowrite': 'manage todo list'
	'todoread':  'read todo list'
	'question':  'ask user a question'
	'diagnose':  'run diagnostics'
}

// norm_perms normalizes hand-edited vcode.json values against defaults
// (unknown strings fall back per tool, so decide() never sees garbage).
pub fn (mut c Config) norm_perms() {
	d := Permissions{}
	c.perms.read = norm_policy(c.perms.read, d.read)
	c.perms.write = norm_policy(c.perms.write, d.write)
	c.perms.edit = norm_policy(c.perms.edit, d.edit)
	c.perms.bash = norm_policy(c.perms.bash, d.bash)
	c.perms.glob = norm_policy(c.perms.glob, d.glob)
	c.perms.grep = norm_policy(c.perms.grep, d.grep)
	c.perms.list = norm_policy(c.perms.list, d.list)
	c.perms.webfetch = norm_policy(c.perms.webfetch, d.webfetch)
	c.perms.todowrite = norm_policy(c.perms.todowrite, d.todowrite)
	c.perms.todoread = norm_policy(c.perms.todoread, d.todoread)
	c.perms.question = norm_policy(c.perms.question, d.question)
	c.perms.diagnose = norm_policy(c.perms.diagnose, d.diagnose)
}

// set_perm sets one tool policy (normalized); false when the tool is unknown.
pub fn (mut c Config) set_perm(tool string, policy string) bool {
	p := norm_policy(policy, 'ask')
	match tool {
		'read' {
			c.perms.read = p
		}
		'write' {
			c.perms.write = p
		}
		'edit' {
			c.perms.edit = p
		}
		'bash' {
			c.perms.bash = p
		}
		'glob' {
			c.perms.glob = p
		}
		'grep' {
			c.perms.grep = p
		}
		'list' {
			c.perms.list = p
		}
		'webfetch' {
			c.perms.webfetch = p
		}
		'todowrite' {
			c.perms.todowrite = p
		}
		'todoread' {
			c.perms.todoread = p
		}
		'question' {
			c.perms.question = p
		}
		'diagnose' {
			c.perms.diagnose = p
		}
		else {
			return false
		}
	}
	return true
}

// next_policy cycles allow -> ask -> deny -> allow.
pub fn next_policy(cur string) string {
	return match cur {
		'allow' { 'ask' }
		'ask' { 'deny' }
		else { 'allow' }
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
	if v := os.getenv_opt('VCODE_AGENT') {
		c.agent = v.to_lower()
	}
	if c.agent != 'plan' && c.agent != 'build' {
		c.agent = 'build'
	}
	if v := os.getenv_opt('VCODE_API') {
		c.api = v.to_lower()
	}
	if v := os.getenv_opt('VCODE_PROVIDER') {
		c.provider = v.trim_space()
	}
	// provider:model selection (e.g. VCODE_MODEL=openrouter:anthropic/claude).
	// A bare model keeps legacy behavior; unknown `name:` prefixes are kept
	// verbatim as the model so old values never break.
	mut model_given := false
	if v := os.getenv_opt('VCODE_MODEL') {
		c.apply_model_ref(v)
		model_given = true
	} else if v := os.getenv_opt('OPENAI_MODEL') {
		c.apply_model_ref(v)
		model_given = true
	}
	if !model_given {
		c.apply_provider_default_model()
	}
	// vcode.json values may be hand-edited: normalize against defaults
	c.norm_perms()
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
	c.norm_providers()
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
		'webfetch' { c.perms.webfetch }
		'todowrite' { c.perms.todowrite }
		'todoread' { c.perms.todoread }
		'question' { c.perms.question }
		'diagnose' { c.perms.diagnose }
		else { 'ask' }
	}
}

// --- multi-provider (OpenAI-compatible) ---

// norm_api keeps only known wire values ('chat' | 'responses' | 'auto').
fn norm_api(v string) string {
	a := v.trim_space().to_lower()
	return if a == 'responses' || a == 'auto' { a } else { 'chat' }
}

// norm_providers cleans hand-edited provider entries: trims names/urls,
// lowercases the wire value with a 'chat' fallback.
pub fn (mut c Config) norm_providers() {
	c.provider = c.provider.trim_space()
	for mut p in c.providers {
		p.name = p.name.trim_space()
		p.base_url = p.base_url.trim_space()
		p.api_key_env = p.api_key_env.trim_space()
		p.model = p.model.trim_space()
		p.api = norm_api(p.api)
	}
}

// active_provider returns the selected provider, or none when the legacy
// fields are in effect (empty or unknown name falls back to legacy).
pub fn (c Config) active_provider() ?Provider {
	for p in c.providers {
		if p.name != '' && p.name == c.provider {
			return p
		}
	}
	return none
}

// apply_model_ref handles `--model REF` / VCODE_MODEL values. `REF` is either
// a bare model (legacy: overrides the model on the current endpoint) or
// `provider:model` (selects a configured provider and overrides its model).
// Unknown `name:` prefixes are kept verbatim as the model.
pub fn (mut c Config) apply_model_ref(ref string) {
	r := ref.trim_space()
	if r == '' {
		return
	}
	idx := r.index(':') or {
		c.model = r
		return
	}
	pname := r[..idx].trim_space()
	mname := r[idx + 1..].trim_space()
	if pname != '' && mname != '' {
		for p in c.providers {
			if p.name == pname {
				c.provider = pname
				c.model = mname
				return
			}
		}
	}
	c.model = r
}

// select_provider picks a configured provider by name. When use_default is
// true the provider's default model applies (explicit --model wins when
// false). Returns false for unknown names (selection unchanged).
pub fn (mut c Config) select_provider(name string, use_default bool) bool {
	n := name.trim_space()
	for p in c.providers {
		if p.name != '' && p.name == n {
			c.provider = n
			if use_default && p.model != '' {
				c.model = p.model
			}
			return true
		}
	}
	return false
}

// apply_provider_default_model fills the model from the selected provider
// when no explicit model was given (env/flag path).
pub fn (mut c Config) apply_provider_default_model() {
	if p := c.active_provider() {
		if p.model != '' {
			c.model = p.model
		}
	}
}

// effective_* resolve the live endpoint: selected provider wins per field,
// legacy top-level fields stay as the fallback (never removed).
pub fn (c Config) effective_base_url() string {
	if p := c.active_provider() {
		if p.base_url != '' {
			return p.base_url
		}
	}
	return c.base_url
}

pub fn (c Config) effective_api_key() string {
	if p := c.active_provider() {
		if p.api_key != '' {
			return p.api_key
		}
		if p.api_key_env != '' {
			if v := os.getenv_opt(p.api_key_env) {
				return v
			}
		}
	}
	return c.api_key
}

pub fn (c Config) effective_api() string {
	if p := c.active_provider() {
		if p.api != '' {
			return norm_api(p.api)
		}
	}
	return norm_api(c.api)
}

// provider_display is `name:model` (or just the model for legacy).
pub fn (c Config) provider_display() string {
	if p := c.active_provider() {
		return '${p.name}:${c.model}'
	}
	return c.model
}

// auth_issues reports blocking problems: empty key (naming the env var to
// set) or a provider name with no match in vcode.json.
pub fn (c Config) auth_issues() []string {
	mut out := []string{}
	if c.provider != '' {
		mut found := false
		for p in c.providers {
			if p.name == c.provider {
				found = true
				key := c.effective_api_key()
				if key == '' {
					if p.api_key_env != '' {
						out << 'provider `${p.name}`: set ${p.api_key_env} (or api_key in vcode.json)'
					} else {
						out << 'provider `${p.name}`: no api key (set api_key_env/api_key in vcode.json, or VCODE_API_KEY)'
					}
				}
				break
			}
		}
		if !found {
			out << 'unknown provider `${c.provider}` (not in vcode.json providers; selection ignored)'
		}
		return out
	}
	if c.effective_api_key() == '' {
		out << 'missing API key: set VCODE_API_KEY or OPENAI_API_KEY (or api_key in ~/.config/vcode/vcode.json)'
	}
	return out
}

// auth_lines renders `vcode auth` status: legacy endpoint plus each provider
// with its key source (env var name + set/missing, never the secret).
pub fn (c Config) auth_lines() []string {
	mut out := []string{}
	cur := if c.provider == '' { ' (active)' } else { '' }
	out << 'default${cur}: ${c.base_url} model=${c.model} key=${key_origin('', c.api_key)}'
	for p in c.providers {
		mark := if p.name == c.provider { ' (active)' } else { '' }
		shown := if p.name == c.provider { c.model } else { p.model }
		out << '${p.name}${mark}: ${p.base_url} model=${shown} key=${key_origin(p.api_key_env, p.api_key)}'
	}
	return out
}

fn key_origin(env_name string, direct string) string {
	if direct != '' {
		return 'vcode.json'
	}
	if env_name != '' {
		if _ := os.getenv_opt(env_name) {
			return '${env_name}=set'
		}
		return '${env_name}=missing'
	}
	if v := os.getenv_opt('VCODE_API_KEY') {
		if v != '' {
			return 'VCODE_API_KEY=set'
		}
	}
	if v := os.getenv_opt('OPENAI_API_KEY') {
		if v != '' {
			return 'OPENAI_API_KEY=set'
		}
	}
	return 'missing'
}

// match_glob reports whether s matches a simple glob: `*` spans any run
// of characters (including `/`), `?` matches exactly one character, all
// other bytes match literally. Matching is case-sensitive.
pub fn match_glob(pattern string, s string) bool {
	mut px := 0
	mut sx := 0
	mut star := -1
	mut ss := 0
	for sx < s.len {
		if px < pattern.len && (pattern[px] == `?` || pattern[px] == s[sx]) {
			px++
			sx++
		} else if px < pattern.len && pattern[px] == `*` {
			star = px
			ss = sx
			px++
		} else if star != -1 {
			px = star + 1
			ss++
			sx = ss
		} else {
			return false
		}
	}
	for px < pattern.len && pattern[px] == `*` {
		px++
	}
	return px == pattern.len
}

// match_rule evaluates ordered rule patterns against arg and returns the
// verdict of the last matching pattern: 'allow' for plain patterns,
// 'deny' for `!`-prefixed ones. Returns '' when nothing matches (caller
// falls back to the per-tool policy).
pub fn match_rule(patterns []string, arg string) string {
	mut verdict := ''
	for raw in patterns {
		p := raw.trim_space()
		if p == '' {
			continue
		}
		if p.starts_with('!') {
			if match_glob(p[1..].trim_space(), arg) {
				verdict = 'deny'
			}
		} else if match_glob(p, arg) {
			verdict = 'allow'
		}
	}
	return verdict
}

// policy_for_arg returns the effective policy for a tool call: granular
// rules win when one matches arg, otherwise the per-tool policy applies
// (policy_for fallback, so tools without rules behave exactly as before).
pub fn (c Config) policy_for_arg(tool string, arg string) string {
	if arg != '' {
		pats := c.rules[tool] or { []string{} }
		if pats.len > 0 {
			verdict := match_rule(pats, arg)
			if verdict != '' {
				return verdict
			}
		}
	}
	return c.policy_for(tool)
}

// add_rule appends a pattern to a tool's rule list (deny=true stores it
// `!`-prefixed). False when the tool is unknown, the pattern is empty,
// or the exact rule already exists.
pub fn (mut c Config) add_rule(tool string, pattern string, deny bool) bool {
	if tool !in perm_tools {
		return false
	}
	p := pattern.trim_space()
	if p == '' {
		return false
	}
	mut rule := p
	if deny && !p.starts_with('!') {
		rule = '!' + p
	}
	if c.rules.len == 0 {
		c.rules = {}
	}
	mut pats := c.rules[tool] or { []string{} }
	if rule in pats {
		return false
	}
	pats << rule
	c.rules[tool] = pats
	return true
}

// clear_rules drops every rule for a tool (false when it had none).
pub fn (mut c Config) clear_rules(tool string) bool {
	pats := c.rules[tool] or { return false }
	if pats.len == 0 {
		return false
	}
	c.rules.delete(tool)
	return true
}
