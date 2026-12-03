module config

import json2

fn test_policy_for_defaults() {
	c := Config{}
	// safe (read-only) tools default allow; mutating tools default ask
	assert c.policy_for('read') == 'allow'
	assert c.policy_for('glob') == 'allow'
	assert c.policy_for('grep') == 'allow'
	assert c.policy_for('list') == 'allow'
	assert c.policy_for('write') == 'ask'
	assert c.policy_for('edit') == 'ask'
	assert c.policy_for('bash') == 'ask'
	// unknown tools (incl. MCP) default ask
	assert c.policy_for('mcp_srv_tool') == 'ask'
	assert c.policy_for('whatever') == 'ask'
}

fn test_norm_policy() {
	assert norm_policy('allow', 'ask') == 'allow'
	assert norm_policy('ASK', 'allow') == 'ask'
	assert norm_policy('  deny ', 'allow') == 'deny'
	assert norm_policy('weird', 'ask') == 'ask'
	assert norm_policy('', 'deny') == 'deny'
}

fn test_norm_perms_fixes_garbage() {
	mut c := Config{}
	c.perms.read = 'bogus'
	c.perms.bash = 'DENY'
	c.norm_perms()
	assert c.perms.read == 'allow'
	assert c.perms.bash == 'deny'
	assert c.perms.write == 'ask'
}

fn test_set_perm() {
	mut c := Config{}
	assert c.set_perm('read', 'ask')
	assert c.perms.read == 'ask'
	assert c.set_perm('bash', 'DENY')
	assert c.perms.bash == 'deny'
	assert c.set_perm('read', 'bogus')
	assert c.perms.read == 'ask'
	assert c.set_perm('diagnose', 'allow')
	assert c.perms.diagnose == 'allow'
	assert c.set_perm('webfetch', 'deny')
	assert c.perms.webfetch == 'deny'
	assert !c.set_perm('nope', 'allow')
}

fn test_next_policy_cycles() {
	assert next_policy('allow') == 'ask'
	assert next_policy('ask') == 'deny'
	assert next_policy('deny') == 'allow'
	assert next_policy('bogus') == 'allow'
}

fn test_perms_json_round_trip() {
	// vcode.json hand-edits must survive encode/decode
	mut c := Config{}
	assert c.set_perm('read', 'ask')
	assert c.set_perm('bash', 'deny')
	dec := json2.decode[Config](json2.encode(c)) or { Config{} }
	assert dec.perms.read == 'ask'
	assert dec.perms.bash == 'deny'
	assert dec.perms.write == 'ask'
}

fn test_policy_for_new_tools() {
	c := Config{}
	assert c.policy_for('webfetch') == 'ask'
	assert c.policy_for('todowrite') == 'ask'
	assert c.policy_for('todoread') == 'allow'
	assert c.policy_for('question') == 'allow'
	assert c.policy_for('diagnose') == 'ask'
}

fn test_match_glob() {
	assert match_glob('git *', 'git status')
	assert match_glob('git *', 'git ')
	assert !match_glob('git *', 'git')
	assert !match_glob('git *', 'xgit status')
	assert match_glob('src/**', 'src/a/b.v')
	assert match_glob('*.v', 'a.v')
	assert !match_glob('*.v', 'a.vx')
	assert match_glob('a?c', 'abc')
	assert !match_glob('a?c', 'ac')
	assert match_glob('exact', 'exact')
	assert !match_glob('exact', 'exact!')
	assert match_glob('*', 'anything at all')
	assert match_glob('', '')
	assert !match_glob('', 'x')
}

fn test_match_rule_last_match_wins() {
	pats := ['git *', '!rm -rf *']
	assert match_rule(pats, 'git status') == 'allow'
	assert match_rule(pats, 'rm -rf /') == 'deny'
	assert match_rule(pats, 'ls') == ''
	// later patterns override earlier ones
	assert match_rule(['!rm *', 'rm -rf /tmp/*'], 'rm -rf /tmp/x') == 'allow'
	assert match_rule(['rm -rf /tmp/*', '!rm *'], 'rm -rf /tmp/x') == 'deny'
	// blank patterns are skipped
	assert match_rule(['', '  ', 'git *'], 'git log') == 'allow'
	assert match_rule([], 'git log') == ''
}

fn test_policy_for_arg_falls_back() {
	mut c := Config{}
	// no rules: identical to policy_for
	assert c.policy_for_arg('bash', 'rm -rf /') == c.policy_for('bash')
	assert c.policy_for_arg('read', 'x') == 'allow'
	// matching rules override the base policy
	c.rules = {
		'bash': ['git *', '!rm -rf *']
		'edit': ['src/**']
	}
	assert c.policy_for_arg('bash', 'git status') == 'allow'
	assert c.policy_for_arg('bash', 'rm -rf /') == 'deny'
	assert c.policy_for_arg('bash', 'ls -la') == 'ask'
	assert c.policy_for_arg('edit', 'src/a.v') == 'allow'
	assert c.policy_for_arg('edit', 'other/b.v') == 'ask'
	// empty arg never matches: falls back
	assert c.policy_for_arg('bash', '') == 'ask'
}

fn test_add_and_clear_rules() {
	mut c := Config{}
	assert !c.add_rule('nope', 'x', false)
	assert !c.add_rule('bash', '', false)
	assert !c.add_rule('bash', '   ', true)
	assert c.add_rule('bash', 'git *', false)
	assert c.rules['bash'] == ['git *']
	// deny=true stores the `!` prefix; exact duplicates rejected
	assert c.add_rule('bash', 'rm -rf *', true)
	assert c.rules['bash'] == ['git *', '!rm -rf *']
	assert !c.add_rule('bash', '!rm -rf *', true)
	assert !c.add_rule('bash', 'rm -rf *', true)
	// an explicit `!` pattern with deny=false is kept verbatim (new entry)
	assert c.add_rule('bash', '!rm /tmp/*', false)
	assert '!rm /tmp/*' in c.rules['bash']
	assert c.policy_for_arg('bash', 'rm -rf /') == 'deny'
	assert c.clear_rules('bash')
	assert !c.clear_rules('bash')
	// rules survive a json round trip (vcode.json persistence)
	assert c.add_rule('edit', 'src/**', false)
	dec := json2.decode[Config](json2.encode(c)) or { Config{} }
	assert dec.rules['edit'] == ['src/**']
}
