// schema.v — declarative JSON Schema builder for tool definitions.
//
// It replaces hand-written raw JSON strings (see src/tools/tools.v)
// with composable V values. `Schema.to_json()` renders the value as a
// JSON Schema object string: keys are emitted in a fixed order
// (type, description, properties, required, items, minItems), object
// property names are sorted for determinism, and leaf values are
// escaped via json2.encode.
module schema

import json2

// Schema is a small subset of JSON Schema: objects, arrays and scalars.
pub struct Schema {
pub mut:
	typ         string
	description string
	properties  map[string]Schema
	required    []string
	items       &Schema
	min_items   int = -1
}

// Scalar helpers.

pub fn s_str(desc string) Schema {
	return Schema{
		typ:         'string'
		description: desc
		items:       unsafe { nil }
	}
}

pub fn s_int(desc string) Schema {
	return Schema{
		typ:         'integer'
		description: desc
		items:       unsafe { nil }
	}
}

pub fn s_bool(desc string) Schema {
	return Schema{
		typ:         'boolean'
		description: desc
		items:       unsafe { nil }
	}
}

pub fn s_num(desc string) Schema {
	return Schema{
		typ:         'number'
		description: desc
		items:       unsafe { nil }
	}
}

// Array helpers. min_items stays -1 (unset, omitted) unless set otherwise.

// s_arr builds an array schema without description.
pub fn s_arr(items Schema) Schema {
	return s_arr_desc(items, '')
}

// s_arr_desc builds an array schema with a description.
pub fn s_arr_desc(items Schema, desc string) Schema {
	return Schema{
		typ:         'array'
		description: desc
		items:       heap_items(items)
	}
}

// s_arr_min builds an array schema with a minItems constraint.
pub fn s_arr_min(items Schema, min_items int) Schema {
	return Schema{
		typ:       'array'
		items:     heap_items(items)
		min_items: min_items
	}
}

// s_arr_full builds an array schema with both description and minItems.
pub fn s_arr_full(items Schema, desc string, min_items int) Schema {
	return Schema{
		typ:         'array'
		description: desc
		items:       heap_items(items)
		min_items:   min_items
	}
}

// heap_items copies a Schema value onto the heap for the items pointer.
fn heap_items(s Schema) &Schema {
	return &Schema{
		typ:         s.typ
		description: s.description
		properties:  s.properties.clone()
		required:    s.required.clone()
		items:       s.items
		min_items:   s.min_items
	}
}

// Object helpers.

// s_obj builds an object schema without description.
pub fn s_obj(props map[string]Schema, req []string) Schema {
	return s_obj_desc(props, req, '')
}

// s_obj_desc builds an object schema with a description.
pub fn s_obj_desc(props map[string]Schema, req []string, desc string) Schema {
	return Schema{
		typ:         'object'
		description: desc
		properties:  props
		required:    req
		items:       unsafe { nil }
	}
}

// to_json renders the schema as a JSON Schema object string.
pub fn (s Schema) to_json() string {
	mut parts := []string{cap: 6}
	parts << '"type":${json2.encode(s.typ)}'
	if s.description != '' {
		parts << '"description":${json2.encode(s.description)}'
	}
	if s.properties.len > 0 {
		mut keys := s.properties.keys()
		keys.sort()
		mut props := []string{cap: keys.len}
		for k in keys {
			prop := s.properties[k] or { Schema{ items: unsafe { nil } } }
			props << '${json2.encode(k)}:${prop.to_json()}'
		}
		parts << '"properties":{${props.join(',')}}'
	}
	if s.required.len > 0 {
		parts << '"required":${json2.encode(s.required)}'
	}
	if s.items != unsafe { nil } {
		parts << '"items":${s.items.to_json()}'
	}
	if s.min_items >= 0 {
		parts << '"minItems":${s.min_items}'
	}
	return '{${parts.join(',')}}'
}
