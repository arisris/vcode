module config

import os

fn test_apply_model_ref_bare_keeps_legacy() {
	mut c := Config{}
	c.apply_model_ref('gpt-4o')
	assert c.model == 'gpt-4o'
	assert c.provider == ''
}

fn test_apply_model_ref_selects_provider() {
	mut c := Config{
		providers: [
			Provider{
				name:        'openrouter'
				base_url:    'https://openrouter.ai/api/v1'
				api_key_env: 'OPENROUTER_API_KEY'
				model:       'anthropic/claude'
			},
		]
	}
	c.apply_model_ref('openrouter:anthropic/claude-sonnet')
	assert c.provider == 'openrouter'
	assert c.model == 'anthropic/claude-sonnet'
}

fn test_apply_model_ref_unknown_prefix_kept_verbatim() {
	mut c := Config{
		providers: [Provider{ name: 'openrouter' }]
	}
	c.apply_model_ref('foo:bar')
	assert c.provider == ''
	assert c.model == 'foo:bar'
}

fn test_effective_fields_prefer_provider_fallback_legacy() {
	mut c := Config{
		base_url:  'https://api.openai.com/v1'
		api_key:   'legacy'
		model:     'gpt-4o-mini'
		providers: [
			Provider{
				name:     'local'
				base_url: 'http://127.0.0.1:11434/v1'
				model:    'qwen'
			},
		]
	}
	c.provider = 'local'
	assert c.effective_base_url() == 'http://127.0.0.1:11434/v1'
	// provider has no key of its own: falls back to legacy key
	assert c.effective_api_key() == 'legacy'
	c.provider = 'nope'
	assert c.effective_base_url() == 'https://api.openai.com/v1'
}

fn test_provider_key_from_env() {
	os.setenv('VCODE_TEST_PROV_KEY', 'sekret', true)
	mut c := Config{
		providers: [
			Provider{
				name:        'p1'
				base_url:    'https://x.test/v1'
				api_key_env: 'VCODE_TEST_PROV_KEY'
			},
		]
	}
	c.provider = 'p1'
	assert c.effective_api_key() == 'sekret'
	os.unsetenv('VCODE_TEST_PROV_KEY')
	// env gone: legacy fallback (empty here)
	assert c.effective_api_key() == ''
}

fn test_select_provider_default_model() {
	mut c := Config{
		model:     'gpt-4o-mini'
		providers: [Provider{ name: 'p1', model: 'm1' }]
	}
	assert c.select_provider('p1', true) == true
	assert c.provider == 'p1'
	assert c.model == 'm1'
	assert c.select_provider('nope', true) == false
	assert c.provider == 'p1'
	// explicit model wins when use_default is false
	mut c2 := Config{
		model:     'gpt-4o-mini'
		providers: [Provider{ name: 'p1', model: 'm1' }]
	}
	assert c2.select_provider('p1', false) == true
	assert c2.model == 'gpt-4o-mini'
}

fn test_auth_issues_names_env_var() {
	mut c := Config{
		providers: [
			Provider{
				name:        'p1'
				api_key_env: 'VCODE_TEST_MISSING_KEY'
			},
		]
	}
	os.unsetenv('VCODE_TEST_MISSING_KEY')
	c.provider = 'p1'
	issues := c.auth_issues()
	assert issues.len == 1
	assert issues[0].contains('VCODE_TEST_MISSING_KEY')
	c.provider = 'ghost'
	assert c.auth_issues()[0].contains('unknown provider')
}

fn test_legacy_config_without_providers_unaffected() {
	// old vcode.json has no providers/provider keys: zero value keeps
	// every effective getter on the legacy fields
	c := Config{
		base_url: 'https://api.openai.com/v1'
		api_key:  'k'
		model:    'gpt-4o-mini'
	}
	assert c.provider == ''
	assert c.providers.len == 0
	assert c.effective_base_url() == 'https://api.openai.com/v1'
	assert c.effective_api_key() == 'k'
	assert c.effective_api() == 'chat'
	assert c.provider_display() == 'gpt-4o-mini'
}
