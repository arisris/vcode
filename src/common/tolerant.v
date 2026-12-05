module common

import json2

// Tolerant JSON navigation helpers (single source of truth).
// Decoders may surface numbers as int/i64/f64 and missing keys as absent,
// so all callers (llm streaming, mcp rpc, tools args) go through here
// instead of duplicating match logic.

// any_map coerces a dynamic value to an object map (non-maps -> {}).
// Check key presence first: as_map-style coercion hides missing vs null.
pub fn any_map(v json2.Any) map[string]json2.Any {
	match v {
		map[string]json2.Any {
			return v
		}
		else {
			return {}
		}
	}
}

// any_arr coerces a dynamic value to an array (non-arrays -> []).
pub fn any_arr(v json2.Any) []json2.Any {
	match v {
		[]json2.Any {
			return v
		}
		else {
			return []
		}
	}
}

// get_str reads one string field tolerantly (missing -> '', numbers/bools via str()).
pub fn get_str(m map[string]json2.Any, k string) string {
	v := m[k] or { return '' }
	return v.str()
}

// decode_map parses a JSON object string tolerantly (invalid/non-object -> {}).
pub fn decode_map(s string) map[string]json2.Any {
	obj := json2.decode[json2.Any](s) or { return {} }
	return any_map(obj)
}

// id_matches reports whether a decoded JSON-RPC id equals our numeric id.
// Decoders may surface the number as int/i64/f64 (or string).
pub fn id_matches(v json2.Any, id int) bool {
	match v {
		int {
			return v == id
		}
		i64 {
			return v == i64(id)
		}
		f64 {
			return int(v) == id
		}
		string {
			return v == id.str()
		}
		else {
			return false
		}
	}
}
