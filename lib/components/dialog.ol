//! dialog — ready-made dialogs over `dialog`.

use lib.view { dialog, text, button }

/// A yes/no question: `yes` and `no` are the messages its two buttons send.
share fn confirm_dialog(title, question, yes, no, labels = ("OK", "Cancel")) =
    dialog(title, text("confirm:body", question, { wrap: true }), [button("confirm:yes", labels[0], yes), button("confirm:no", labels[1], no)], { key: "confirm", modal: true })

/// A notice with one button that sends `ok`.
share fn alert_dialog(title, message_, ok) = dialog(title, text("alert:body", message_, { wrap: true }), [button("alert:ok", "OK", ok)], { key: "alert", modal: true })
