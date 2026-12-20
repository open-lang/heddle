//! form — labelled fields, validation, and submission over the controls.
//!
//! A form is a spec — a list of fields `#{ name, label, kind, options,
//! required, validate, placeholder }` with `kind` one of `"text"`,
//! `"password"`, `"textarea"`, `"checkbox"`, `"select"` — and a state in
//! the model from `form_state(spec, values)`. `form_view` draws it; every
//! field sends the message `on` (default `"form"`) with the field's key,
//! and `form_update(spec, state, message)` applies it. `form_errors` validates;
//! `form_values` reads the values out.

use lib.view { column, row, text, input, textarea, checkbox, select, button, box }
use lib.components.input { input_state, input_edit, input_value }

// A field's kinds; one with no `kind` is text.
let KIND_TEXT = "text"
let KIND_PASSWORD = "password"
let KIND_TEXTAREA = "textarea"
let KIND_CHECKBOX = "checkbox"
let KIND_SELECT = "select"

// A textarea's height when its field gives no `rows`.
let DEFAULT_TEXTAREA_ROWS = 3
// What a password field shows for each character typed.
let PASSWORD_MASK = "•"

fn form_field_kind(field) = field.kind ?? KIND_TEXT

/// A form's state: each field's control state from `values` (a map by name).
share fn form_state(spec, values = #{}) = {
    let mut fields = #{}
    for field in spec {
        let name = field.name
        let given = map_get(values, name)
        let kind = form_field_kind(field)
        let control_state = if kind == KIND_CHECKBOX => given == true
            else if kind == KIND_SELECT => { let options = field.options ?? []; let index = col.index_of(options, given); index ?? 0 }
            else => input_state(if given == () => "" else => show(given))
        fields = map_set(fields, name, control_state)
    }
    { fields: fields, errors: #{}, submitted: false }
}

/// The values of a form: a map by field name (text as text, a checkbox as
/// a Bool, a select as the chosen option).
share fn form_values(spec, state) = {
    let mut values_by_name = #{}
    for field in spec {
        let name = field.name
        let control_state = map_get(state.fields, name)
        let kind = form_field_kind(field)
        let field_value = if kind == KIND_CHECKBOX => control_state == true else if kind == KIND_SELECT => { let options = field.options ?? []; if control_state >= 0 && control_state < len(options) => options[control_state] else => () } else => input_value(control_state)
        values_by_name = map_set(values_by_name, name, field_value)
    }
    values_by_name
}

/// The problems with a form's values: a map of field name → message, from
/// `required` and each field's `validate(value) → message or ()`.
share fn form_errors(spec, state) = {
    let values_by_name = form_values(spec, state)
    let mut errors = #{}
    for field in spec {
        let name = field.name
        let field_value = map_get(values_by_name, name)
        let label = field.label ?? name
        if field.required == true && (field_value == () || field_value == "" || field_value == false) => { errors = map_set(errors, name, label + " is required") }
        else if field.validate != () => {
            let problem = (field.validate)(field_value)
            if problem != () => { errors = map_set(errors, name, problem) }
        }
    }
    errors
}

fn form_field_name_from_key(key, message_key) = {
    let prefix = key + "."
    if message_key == () || !starts_with(show(message_key), prefix) => () else => str.substring(message_key, str.length(prefix), str.length(message_key))
}

/// The state after a field message (the `on` tag `form_view` sends):
/// an edit to a text field, a checkbox toggle, a select move. After a
/// submit attempt the errors follow the values as they change.
share fn form_update(spec, state, message, key = "form") = {
    let name = form_field_name_from_key(key, message.key)
    if name == () => return state
    let found = filter(spec, (field) => field.name == name)
    if len(found) == 0 => return state
    let field = found[0]
    let kind = form_field_kind(field)
    let current = map_get(state.fields, name)
    let argument = message.arg
    let next = if kind == KIND_CHECKBOX => !(current == true)
        else if kind == KIND_SELECT => if typeof(argument) == "Int" => clamp(argument, 0, max(0, len(field.options ?? []) - 1)) else => current
        else => input_edit(current, argument, kind == KIND_TEXTAREA)
    let updated = map_set(state, "fields", map_set(state.fields, name, next))
    if state.submitted => map_set(updated, "errors", form_errors(spec, updated)) else => updated
}

/// The state after a submit attempt: errors computed and shown from now on.
/// Answers `(state, ok)`.
share fn form_submit(spec, state) = {
    let errors = form_errors(spec, state)
    (#{ ...state, "errors": errors, "submitted": true }, map_len(errors) == 0)
}

/// The form: each field under its label, its error below it once the form
/// was submitted, then a submit button sending `on_submit`.
share fn form_view(key, spec, state, props = #{}) = {
    let on = props.on ?? "form"
    let mut children = []
    for field in spec {
        let name = field.name
        let label = field.label ?? name
        let kind = form_field_kind(field)
        let field_key = key + "." + name
        let current = map_get(state.fields, name)
        let required_mark = if field.required == true => " *" else => ""
        let control = if kind == KIND_CHECKBOX => checkbox(field_key, label, current == true, { tag: on, key: field_key, arg: "toggle" })
            else if kind == KIND_SELECT => select(field_key, field.options ?? [], current, { label: label, on_change: on })
            else if kind == KIND_TEXTAREA => textarea(field_key, current, { label: label, on_edit: on, rows: field.rows ?? DEFAULT_TEXTAREA_ROWS, placeholder: field.placeholder })
            else => input(field_key, current, { label: label, on_edit: on, mask: if kind == KIND_PASSWORD => PASSWORD_MASK else => (), placeholder: field.placeholder })
        let error = map_get(state.errors, name)
        let label_node = if kind == KIND_CHECKBOX || kind == KIND_SELECT => () else => text(field_key + ":label", label + required_mark, { style: "muted", truncate: "end" })
        let error_node = if error == () => () else => text(field_key + ":error", "! " + error, { style: "danger", wrap: true })
        children = children + [box({ dir: "column", key: field_key + ":field" }, [label_node, control, error_node])]
    }
    let submit = button(key + ":submit", props.submit_label ?? "Submit", props.on_submit ?? "submit")
    column(children + [row([submit], { justify: "start" })], { gap: 1, key: key, label: props.label })
}
