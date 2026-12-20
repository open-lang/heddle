//! message — what `update` receives.
//!
//! A message is an object with a fixed set of fields, so a program reads
//! `msg.tag` and `msg.arg` with a dot and never meets a missing field:
//!
//!   tag     the name `update` matches on (a key's action, an effect's tag)
//!   arg     the argument: `1` from `"move:1"`, an index, an edit
//!   result  an effect's answer on success, `()` otherwise
//!   error   an effect's failure as text, `()` on success
//!   key     the node key a message came from (a list, an input), or `()`
//!   source  "key", "mouse", "effect", "timer", "sub", "runtime", or "app"
//!
//! Messages cross the runtime as data: `message_of` accepts the spelling
//! a key table uses (`"move:1"`), a map, or an object, and answers the
//! one shape.

// Between a tag and its argument in a message's text: `"move:1"`.
let TAG_ARG_SEPARATOR = ":"

// The fields a map or object spec may set beside `tag` and `arg`.
let OPTIONAL_MESSAGE_FIELDS = ["result", "error", "key", "source"]

fn parse_message_arg(spelling) = {
    match str.parse_int(spelling) {
        Ok(number) => number,
        Err(error) => if spelling == "true" => true else if spelling == "false" => false else => spelling
    }
}

/// A value read by its keys: a map, a record `{ k: v }` or a parsed JSON
/// object (not a declared struct). Where Heddle asks "is this a map", it
/// asks this, so a program may hand it records or maps alike.
share fn is_record_value(value) = {
    let type_name = typeof(value)
    type_name == "Map" || type_name == "Object" || type_name == "JsonObject"
}

/// A message with `tag` and `arg` (default `()`).
share fn msg(tag, arg = ()) = { tag: tag, arg: arg, result: (), error: (), key: (), source: "app" }

/// The message a spec names: `"tag"` or `"tag:arg"` (an integer `arg`
/// reads as an Int), a map or object with at least a `tag`, or `()`.
share fn message_of(spec) = {
    if spec == () => return ()
    let type_name = typeof(spec)
    if type_name == "String" => {
        let colon_at = str.index_of(spec, TAG_ARG_SEPARATOR)
        if colon_at == () => msg(spec) else => msg(str.substring(spec, 0, colon_at), parse_message_arg(str.substring(spec, colon_at + 1, str.length(spec))))
    } else if type_name == "Map" || type_name == "Object" || type_name == "JsonObject" => {
        let base = msg(spec.tag, spec.arg)
        let mut message = base
        for field in OPTIONAL_MESSAGE_FIELDS {
            let value = map_get(spec, field)
            if value != () => { message = map_set(message, field, value) }
        }
        message
    } else => msg(to_string(spec))
}

/// `message` with field `field` set to `value`.
share fn message_with_field(message, field, value) = map_set(message, field, value)

/// A message's canonical text, `"tag"` or `"tag:arg"`: the action's name
/// in the palette, the help, a remap, and a recording.
share fn message_text(message) = {
    if message == () => return ""
    let tag = message.tag
    let arg = message.arg
    if arg == () => show(tag) else => show(tag) + TAG_ARG_SEPARATOR + show(arg)
}

/// The tag of a message spec, whatever its spelling.
share fn message_spec_tag(spec) = {
    let message = message_of(spec)
    message.tag
}

/// Raise a runtime error with `text` as its message (olang's `raise`;
/// `attempt` answers `Err(text)`). The name stays: every caller says
/// `refuse`.
share fn refuse(text_) = raise(text_)
