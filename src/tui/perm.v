module tui

// Approval card buttons. Labels carry their shortcut keys so the card
// is self-documenting; actions are the reply() decision strings.
const perm_labels = ['Yes (y)', 'Always (a)', 'No (n)']
const perm_actions = ['allow', 'allow-always', 'deny']

// perm_max_detail caps wrapped detail rows inside the approval card.
const perm_max_detail = 2

// perm_detail_rows wraps detail to inner width, at most perm_max_detail
// rows; overflow is truncated with an ellipsis. Never empty (one blank
// row when detail is empty) so the card height stays predictable.
fn perm_detail_rows(detail string, inner int) []string {
	mut w := inner
	if w < 8 {
		w = 8
	}
	mut rows := wrap(detail, w)
	if rows.len == 0 {
		rows = ['']
	}
	if rows.len > perm_max_detail {
		rows = rows[..perm_max_detail]
		mut last := rows[perm_max_detail - 1].runes()
		if last.len > w {
			last = last[..w]
		}
		if last.len == w {
			last = last[..w - 1]
		}
		rows[perm_max_detail - 1] = last.string() + '…'
	}
	return rows
}

// perm_card_h is the full card height: top border + tool row +
// detail rows + button row + bottom border.
fn perm_card_h(drows int) int {
	mut d := drows
	if d < 1 {
		d = 1
	}
	if d > perm_max_detail {
		d = perm_max_detail
	}
	return d + 4
}

// perm_reply maps a button index to its reply() decision (clamped).
fn perm_reply(sel int) string {
	mut s := sel
	if s < 0 {
		s = 0
	}
	if s >= perm_actions.len {
		s = perm_actions.len - 1
	}
	return perm_actions[s]
}

// click_perm answers the pending approval when a card button is hit.
// Anything else just hints at the keys (all other clicks stay blocked
// while an approval is open).
fn (mut app App) click_perm(x int, y int) {
	for h in app.perm_hits {
		if y == h.y && x >= h.x0 && x < h.x1 {
			app.reply(h.action)
			return
		}
	}
	app.status = 'pick Yes / Always / No (y/a/n, arrows+enter)'
}
