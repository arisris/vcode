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
