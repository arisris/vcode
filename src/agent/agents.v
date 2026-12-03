module agent

// AgentDef is a named assistant profile: system prompt, where it may run,
// and which tools it may use. Mirrors the OpenCode built-in set.
pub struct AgentDef {
pub:
	id          string
	description string
	// 'primary' | 'subagent' | 'all'
	mode   string
	system string
	// tool allow-list; empty means all 12 file/shell/tools. The `subagent`
	// tool itself is granted separately (primaries only, never nested).
	tools []string
	// max model steps for this agent (0 = use global default)
	max_steps int
}

pub const readonly_tools = ['read', 'glob', 'grep', 'list', 'webfetch', 'todoread', 'question',
	'diagnose']

pub const builtin_agents = [
	AgentDef{
		id:          'build'
		description: 'Default coding agent. Reads, edits, and runs commands.'
		mode:        'primary'
		system:      ''
	},
	AgentDef{
		id:          'plan'
		description: 'Explores and plans without editing files. Read-only.'
		mode:        'primary'
		system:      'You are vcode in plan mode. Explore the codebase with read-only tools (read, glob, grep, list) and produce a concrete step-by-step plan. Do NOT create, edit, or overwrite project files, and avoid running shell commands that modify state. If the user explicitly asks to implement, say the plan is ready and wait for confirmation.'
		tools:       readonly_tools
	},
	AgentDef{
		id:          'explore'
		description: 'Fast read-only search specialist for code and file discovery.'
		mode:        'subagent'
		system:      'You are vcode explore subagent. Answer with short factual findings: file paths with line references. Use only read-only tools (read, glob, grep, list). Do not edit or create files and do not run shell commands.'
		tools:       readonly_tools
	},
	AgentDef{
		id:          'general'
		description: 'Multi-step subagent for research and complex tasks. Cannot launch further subagents.'
		mode:        'subagent'
		system:      'You are vcode general subagent. Handle the delegated multi-step task with broad tool access and return a compact summary with file references. You cannot launch further subagents.'
	},
]

pub fn get_agent(id string) AgentDef {
	for a in builtin_agents {
		if a.id == id {
			return a
		}
	}
	return builtin_agents[0]
}

pub fn is_primary(id string) bool {
	d := get_agent(id)
	return d.mode == 'primary' || d.mode == 'all'
}

pub fn is_subagent(id string) bool {
	d := get_agent(id)
	return d.mode == 'subagent' || d.mode == 'all'
}

// can_launch reports whether agent `parent` may launch `child` as subagent.
// Only primaries launch, only subagent-capable targets, never self-nesting
// beyond depth 1 (enforced at runtime via depth).
pub fn can_launch(parent string, child string) bool {
	if !is_primary(parent) {
		return false
	}
	if !is_subagent(child) {
		return false
	}
	return true
}

pub fn primary_agents() []AgentDef {
	mut out := []AgentDef{}
	for a in builtin_agents {
		if a.mode == 'primary' || a.mode == 'all' {
			out << a
		}
	}
	return out
}

pub fn subagent_agents() []AgentDef {
	mut out := []AgentDef{}
	for a in builtin_agents {
		if a.mode == 'subagent' || a.mode == 'all' {
			out << a
		}
	}
	return out
}
