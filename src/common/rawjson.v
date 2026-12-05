module common

import json2

// RawJson embeds pre-encoded JSON verbatim when a struct is serialized
// with json2.encode. (`@[raw]` only affects decoding, not encoding:
// json2's encoder writes a `to_json()` result into the output as-is,
// see vlib/json2/encode.v and custom.v JsonEncoder.)
//
// The payload is validated on the way out: anything that is not valid
// JSON (or an empty string) encodes as `{}` instead of corrupt output.
pub struct RawJson {
pub mut:
	raw string
}

// new_raw stores s trimmed and validated; '' / invalid becomes '{}'
// so the invariant holds: RawJson.raw is always valid JSON.
pub fn new_raw(s string) RawJson {
	return RawJson{ raw: raw_or(s, '{}') }
}

// raw_or returns s trimmed when it is valid JSON, else fallback.
// new_raw is raw_or with a '{}' fallback; to_json falls back the same way.
pub fn raw_or(s string, fallback string) string {
	t := s.trim_space()
	if t == '' {
		return fallback
	}
	json2.decode[json2.Any](t) or { return fallback }
	return t
}

// to_json satisfies json2.JsonEncoder. The encoder writes the result
// without escaping, so the stored payload lands in the output verbatim.
// Invalid/empty payloads fall back to '{}' to keep the document valid.
pub fn (r RawJson) to_json() string {
	return raw_or(r.raw, '{}')
}

// from_json satisfies json2.ValueDecoder so a RawJson field also decodes:
// the incoming value is re-encoded canonically and stored as the payload.
pub fn (mut r RawJson) from_json(value json2.Any) {
	r.raw = value.json_str()
}
