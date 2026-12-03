module tui

fn test_perm_detail_rows_wrap_and_cap() {
	rows := perm_detail_rows('0123456789abcdef', 8)
	assert rows == ['01234567', '89abcdef']
	// 20 runes at width 8 = 3 rows, capped to 2 with ellipsis
	rows2 := perm_detail_rows('0123456789abcdefghij', 8)
	assert rows2.len == 2
	assert rows2[0] == '01234567'
	assert rows2[1] == '89abcde…'
	assert rows2[1].runes().len == 8
}

fn test_perm_detail_rows_never_empty() {
	assert perm_detail_rows('', 20) == ['']
}

fn test_perm_card_h() {
	assert perm_card_h(1) == 5
	assert perm_card_h(2) == 6
	assert perm_card_h(0) == 5
	assert perm_card_h(99) == 6
}

fn test_perm_reply_mapping_clamped() {
	assert perm_reply(0) == 'allow'
	assert perm_reply(1) == 'allow-always'
	assert perm_reply(2) == 'deny'
	assert perm_reply(-5) == 'allow'
	assert perm_reply(99) == 'deny'
}

fn test_perm_labels_ascii() {
	// button labels are measured in runes for hitboxes: ASCII only
	for lb in perm_labels {
		for ch in lb.runes() {
			assert int(ch) >= 32 && int(ch) < 127
		}
	}
	assert perm_labels.len == perm_actions.len
}
