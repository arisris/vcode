module config

import json2
import os

// Layered config: global <- project <- env, env wins.
//
// Lives in this file so config.v stays untouched. Merging happens at the
// JSON level (encode current -> overlay present keys -> decode back), so new
// fields added elsewhere keep layering for free. Only 'perms' and 'mcp' are
// deep-merged key by key; every other key is replaced wholesale by the
// higher layer. Explicit nulls decode to zero values.

// project_layer_path returns the project config file when one exists:
// './.vcode/vcode.json' wins over './vcode.json', '' when neither exists.
pub fn project_layer_path() string {
	for p in ['./.vcode/vcode.json', './vcode.json'] {
		if os.is_file(p) {
			return p
		}
	}
	return ''
}

// apply_file overlays one JSON object file onto c. Missing/unreadable files
// and non-object JSON are ignored; only keys present in the file change c.
fn apply_file(mut c Config, path string) {
	data := os.read_file(path) or { return }
	if data.trim_space() == '' {
		return
	}
	raw := json2.decode[json2.Any](data) or { return }
	over := raw.as_map()
	// as_map coerces non-objects into {'0': ...}; only real objects merge.
	if over.len == 1 && '0' in over && !data.trim_space().starts_with('{') {
		return
	}
	mut base := json2.decode[map[string]json2.Any](json2.encode(c)) or { return }
	for k, v in over {
		if (k == 'perms' || k == 'mcp') && k in base {
			mut bm := (base[k] or { json2.Any(map[string]json2.Any{}) }).as_map()
			for sk, sv in v.as_map() {
				bm[sk] = sv
			}
			base[k] = bm
			continue
		}
		base[k] = v
	}
	c = json2.decode[Config](base.str()) or { return }
}

// apply_env_overrides applies VCODE_*/OPENAI_* on top (highest precedence).
// Mirrors load() so both paths agree; keep them in sync when adding vars.
fn apply_env_overrides(mut c Config) {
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
	if v := os.getenv_opt('VCODE_API') {
		c.api = v.to_lower()
	}
	if v := os.getenv_opt('VCODE_PROVIDER') {
		c.provider = v.trim_space()
	}
	// provider:model selection (mirrors load()); bare models stay legacy,
	// unknown `name:` prefixes are kept verbatim.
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
}

// finalize clamps/normalizes after all layers merged (same tail as load()).
fn finalize(mut c Config) {
	if c.agent != 'plan' && c.agent != 'build' {
		c.agent = 'build'
	}
	c.norm_perms()
	c.norm_providers()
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
}

// load_layered reads global (~/.config/vcode/vcode.json), then the project
// file (./.vcode/vcode.json or ./vcode.json), then env — each higher layer
// overriding only keys it sets. A './.env' file is loaded first (same as
// load()); real environment always wins. First run writes global defaults.
pub fn load_layered() Config {
	load_dotenv()
	mut c := Config{}
	gpath := config_path()
	if os.is_file(gpath) {
		apply_file(mut c, gpath)
	} else {
		c.save()
	}
	p := project_layer_path()
	if p != '' {
		apply_file(mut c, p)
	}
	apply_env_overrides(mut c)
	finalize(mut c)
	return c
}

// reload re-reads every layer and reports which files contributed.
// Pure helper for the /reload command and tests.
pub fn reload() (Config, []string) {
	mut srcs := []string{}
	gpath := config_path()
	if os.is_file(gpath) {
		srcs << gpath
	}
	p := project_layer_path()
	if p != '' {
		srcs << p
	}
	return load_layered(), srcs
}
