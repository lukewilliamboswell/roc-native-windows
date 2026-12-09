//! Strict Windows 11 toast notification XML builder and activation argument
//! codec.
//!
//! Guarantees zero XML injection by:
//! - Enforcing WinRT field bounds (`tag`/`group` <= 64 ASCII `[A-Za-z0-9._-]`,
//!   max 5 buttons with unique IDs, bounded title/body/attribution/payload,
//!   bounded expiration `1..=2_592_000` seconds, `file:///`-only asset image
//!   URIs).
//! - Rejecting NUL and illegal XML 1.0 control characters (`0x00..=0x08`,
//!   `0x0B`, `0x0C`, `0x0E..=0x1F`) across every field.
//! - Escaping all five XML metacharacters (`&`, `<`, `>`, `"`, `'`) in every
//!   text node and attribute value.
//! - Encoding structured `<toast launch="...">` and `<action arguments="...">`
//!   values using RFC 3986 percent-encoding (`v=1&tag=...&group=...&action=...&payload=...`)
//!   with strict round-trip decoding.

use std::collections::BTreeSet;
use std::fmt;

/// Maximum UTF-8 byte length for toast titles.
pub const MAX_TITLE_BYTES: usize = 256;

/// Maximum UTF-8 byte length for toast body text.
pub const MAX_BODY_BYTES: usize = 1024;

/// Maximum UTF-8 byte length for toast attribution text.
pub const MAX_ATTRIBUTION_BYTES: usize = 128;

/// Maximum ASCII byte length for WinRT toast tags.
pub const MAX_TAG_LEN: usize = 64;

/// Maximum ASCII byte length for WinRT toast groups.
pub const MAX_GROUP_LEN: usize = 64;

/// Maximum UTF-8 byte length for custom toast activation payloads.
pub const MAX_PAYLOAD_BYTES: usize = 1024;

/// WinRT hard limit on action buttons per toast notification.
pub const MAX_BUTTONS: usize = 5;

/// Maximum ASCII byte length for a button action ID.
pub const MAX_BUTTON_ID_LEN: usize = 64;

/// Maximum UTF-8 byte length for a button label.
pub const MAX_BUTTON_LABEL_BYTES: usize = 64;

/// Minimum explicit toast expiration duration in seconds.
pub const MIN_EXPIRATION_SEC: u32 = 1;

/// Maximum explicit toast expiration duration in seconds (30 days).
pub const MAX_EXPIRATION_SEC: u32 = 2_592_000;

/// Maximum byte length for an asset `file:///` image URI.
pub const MAX_IMAGE_URI_BYTES: usize = 2048;

/// Toast notification scenario attribute (`<toast scenario="...">`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ToastScenario {
    #[default]
    Default,
    Reminder,
    Alarm,
    IncomingCall,
}

impl ToastScenario {
    #[must_use]
    pub const fn as_xml_attr(self) -> Option<&'static str> {
        match self {
            Self::Default => None,
            Self::Reminder => Some("reminder"),
            Self::Alarm => Some("alarm"),
            Self::IncomingCall => Some("incomingCall"),
        }
    }
}

/// Toast notification display duration (`<toast duration="...">`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ToastDuration {
    #[default]
    Default,
    Short,
    Long,
}

impl ToastDuration {
    #[must_use]
    pub const fn as_xml_attr(self) -> Option<&'static str> {
        match self {
            Self::Default => None,
            Self::Short => Some("short"),
            Self::Long => Some("long"),
        }
    }
}

/// Toast audio configuration (`<audio .../>`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ToastAudio {
    #[default]
    Default,
    Silent,
    LoopingAlarm,
    LoopingCall,
}

/// Activation kind for a toast action button.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ToastActivationKind {
    #[default]
    Foreground,
    Background,
}

impl ToastActivationKind {
    #[must_use]
    pub const fn as_xml_attr(self) -> &'static str {
        match self {
            Self::Foreground => "foreground",
            Self::Background => "background",
        }
    }
}

/// A single action button rendered in `<actions>`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ToastButton {
    /// Button identifier (`1..=64` ASCII `[A-Za-z0-9._-]`, unique within a toast).
    pub id: String,
    /// User-visible button label (`1..=64` UTF-8 bytes).
    pub label: String,
    /// Foreground or background activation mode.
    pub activation: ToastActivationKind,
}

/// Complete declarative specification for a Windows 11 toast notification.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ToastSpec {
    pub title: String,
    pub body: String,
    pub attribution: String,
    pub tag: String,
    pub group: String,
    pub payload: String,
    pub scenario: ToastScenario,
    pub duration: ToastDuration,
    pub audio: ToastAudio,
    pub suppress_popup: bool,
    pub expiration_sec: Option<u32>,
    pub app_logo_uri: Option<String>,
    pub hero_image_uri: Option<String>,
    pub buttons: Vec<ToastButton>,
}

/// Which interactive region of a toast was activated.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ToastActionTarget {
    /// The user clicked the main toast body.
    Body,
    /// The user clicked a specific action button by its ID.
    Button(String),
}

/// Structured arguments round-tripped through `<toast launch="...">` and
/// `<action arguments="...">`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ToastActivationArgs {
    pub tag: String,
    pub group: String,
    pub action: ToastActionTarget,
    pub payload: String,
}

/// Validation and codec errors for Windows toast XML.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ToastXmlError {
    EmptyTitle,
    TitleTooLong { len: usize, max: usize },
    BodyTooLong { len: usize, max: usize },
    AttributionTooLong { len: usize, max: usize },
    TagTooLong { len: usize, max: usize },
    InvalidTagChar(char),
    GroupTooLong { len: usize, max: usize },
    InvalidGroupChar(char),
    PayloadTooLong { len: usize, max: usize },
    TooManyButtons { count: usize, max: usize },
    EmptyButtonId,
    ButtonIdTooLong { len: usize, max: usize },
    InvalidButtonIdChar(char),
    DuplicateButtonId(String),
    EmptyButtonLabel,
    ButtonLabelTooLong { len: usize, max: usize },
    ExpirationOutOfRange { value: u32, min: u32, max: u32 },
    InvalidImageUri(&'static str),
    ControlCharInField(&'static str),
    MalformedLaunchArgs,
}

impl fmt::Display for ToastXmlError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::EmptyTitle => f.write_str("toast title must not be empty"),
            Self::TitleTooLong { len, max } => {
                write!(f, "toast title length {len} exceeds maximum {max} bytes")
            }
            Self::BodyTooLong { len, max } => {
                write!(f, "toast body length {len} exceeds maximum {max} bytes")
            }
            Self::AttributionTooLong { len, max } => {
                write!(
                    f,
                    "toast attribution length {len} exceeds maximum {max} bytes"
                )
            }
            Self::TagTooLong { len, max } => {
                write!(f, "toast tag length {len} exceeds maximum {max}")
            }
            Self::InvalidTagChar(ch) => write!(f, "toast tag contains invalid character {ch:?}"),
            Self::GroupTooLong { len, max } => {
                write!(f, "toast group length {len} exceeds maximum {max}")
            }
            Self::InvalidGroupChar(ch) => {
                write!(f, "toast group contains invalid character {ch:?}")
            }
            Self::PayloadTooLong { len, max } => {
                write!(f, "toast payload length {len} exceeds maximum {max} bytes")
            }
            Self::TooManyButtons { count, max } => {
                write!(f, "toast has {count} buttons, exceeding maximum {max}")
            }
            Self::EmptyButtonId => f.write_str("toast button id must not be empty"),
            Self::ButtonIdTooLong { len, max } => {
                write!(f, "toast button id length {len} exceeds maximum {max}")
            }
            Self::InvalidButtonIdChar(ch) => {
                write!(f, "toast button id contains invalid character {ch:?}")
            }
            Self::DuplicateButtonId(id) => write!(f, "duplicate toast button id {id:?}"),
            Self::EmptyButtonLabel => f.write_str("toast button label must not be empty"),
            Self::ButtonLabelTooLong { len, max } => {
                write!(
                    f,
                    "toast button label length {len} exceeds maximum {max} bytes"
                )
            }
            Self::ExpirationOutOfRange { value, min, max } => {
                write!(
                    f,
                    "toast expiration {value}s outside allowed range {min}..={max}s"
                )
            }
            Self::InvalidImageUri(field) => {
                write!(f, "toast {field} must be a valid file:/// URI")
            }
            Self::ControlCharInField(field) => {
                write!(f, "toast {field} contains an illegal XML control character")
            }
            Self::MalformedLaunchArgs => f.write_str("malformed toast activation arguments"),
        }
    }
}

impl std::error::Error for ToastXmlError {}

/// Return `true` if `ch` is illegal in XML 1.0 (`0x00..=0x08`, `0x0B`, `0x0C`,
/// `0x0E..=0x1F`, or Unicode non-characters `U+FFFE`/`U+FFFF`).
#[must_use]
pub const fn is_illegal_xml_char(ch: char) -> bool {
    let code = ch as u32;
    matches!(code, 0x00..=0x08 | 0x0B | 0x0C | 0x0E..=0x1F | 0xFFFE | 0xFFFF)
}

/// Return `true` if `text` contains any illegal XML 1.0 control character.
#[must_use]
pub fn contains_illegal_xml_control(text: &str) -> bool {
    text.chars().any(is_illegal_xml_char)
}

/// Strip all illegal XML 1.0 control characters from `input`, preserving valid
/// whitespace (`\t`, `\n`, `\r`) and all printable Unicode scalar values.
#[must_use]
pub fn sanitize_xml_text(input: &str) -> String {
    input
        .chars()
        .filter(|&ch| !is_illegal_xml_char(ch))
        .collect()
}

/// Escape all five XML 1.0 special characters (`&`, `<`, `>`, `"`, `'`) so the
/// resulting string is safe in both element text nodes and quoted attributes.
#[must_use]
pub fn xml_escape(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            other => out.push(other),
        }
    }
    out
}

/// Check whether `ch` is allowed in WinRT toast tags, groups, and button IDs
/// (`[A-Za-z0-9._-]`).
#[must_use]
const fn is_id_char(ch: char) -> bool {
    ch.is_ascii_alphanumeric() || matches!(ch, '.' | '_' | '-')
}

/// Validate a WinRT toast `tag` (0..=64 ASCII `[A-Za-z0-9._-]`).
pub fn validate_tag(tag: &str) -> Result<(), ToastXmlError> {
    if tag.len() > MAX_TAG_LEN {
        return Err(ToastXmlError::TagTooLong {
            len: tag.len(),
            max: MAX_TAG_LEN,
        });
    }
    for ch in tag.chars() {
        if !is_id_char(ch) {
            return Err(ToastXmlError::InvalidTagChar(ch));
        }
    }
    Ok(())
}

/// Validate a WinRT toast `group` (0..=64 ASCII `[A-Za-z0-9._-]`).
pub fn validate_group(group: &str) -> Result<(), ToastXmlError> {
    if group.len() > MAX_GROUP_LEN {
        return Err(ToastXmlError::GroupTooLong {
            len: group.len(),
            max: MAX_GROUP_LEN,
        });
    }
    for ch in group.chars() {
        if !is_id_char(ch) {
            return Err(ToastXmlError::InvalidGroupChar(ch));
        }
    }
    Ok(())
}

/// Validate a toast action button ID (1..=64 ASCII `[A-Za-z0-9._-]`).
pub fn validate_button_id(id: &str) -> Result<(), ToastXmlError> {
    if id.is_empty() {
        return Err(ToastXmlError::EmptyButtonId);
    }
    if id.len() > MAX_BUTTON_ID_LEN {
        return Err(ToastXmlError::ButtonIdTooLong {
            len: id.len(),
            max: MAX_BUTTON_ID_LEN,
        });
    }
    for ch in id.chars() {
        if !is_id_char(ch) {
            return Err(ToastXmlError::InvalidButtonIdChar(ch));
        }
    }
    Ok(())
}

fn validate_image_uri(uri: &str, field: &'static str) -> Result<(), ToastXmlError> {
    if uri.len() > MAX_IMAGE_URI_BYTES || !uri.starts_with("file:///") || uri.len() <= 8 {
        return Err(ToastXmlError::InvalidImageUri(field));
    }
    if contains_illegal_xml_control(uri)
        || uri
            .chars()
            .any(|c| c.is_ascii_control() || c.is_ascii_whitespace())
    {
        return Err(ToastXmlError::InvalidImageUri(field));
    }
    Ok(())
}

/// Validate all fields of a [`ToastSpec`] without emitting XML.
pub fn validate_toast_spec(spec: &ToastSpec) -> Result<(), ToastXmlError> {
    if spec.title.is_empty() {
        return Err(ToastXmlError::EmptyTitle);
    }
    if spec.title.len() > MAX_TITLE_BYTES {
        return Err(ToastXmlError::TitleTooLong {
            len: spec.title.len(),
            max: MAX_TITLE_BYTES,
        });
    }
    if contains_illegal_xml_control(&spec.title) {
        return Err(ToastXmlError::ControlCharInField("title"));
    }

    if spec.body.len() > MAX_BODY_BYTES {
        return Err(ToastXmlError::BodyTooLong {
            len: spec.body.len(),
            max: MAX_BODY_BYTES,
        });
    }
    if contains_illegal_xml_control(&spec.body) {
        return Err(ToastXmlError::ControlCharInField("body"));
    }

    if spec.attribution.len() > MAX_ATTRIBUTION_BYTES {
        return Err(ToastXmlError::AttributionTooLong {
            len: spec.attribution.len(),
            max: MAX_ATTRIBUTION_BYTES,
        });
    }
    if contains_illegal_xml_control(&spec.attribution) {
        return Err(ToastXmlError::ControlCharInField("attribution"));
    }

    validate_tag(&spec.tag)?;
    validate_group(&spec.group)?;

    if spec.payload.len() > MAX_PAYLOAD_BYTES {
        return Err(ToastXmlError::PayloadTooLong {
            len: spec.payload.len(),
            max: MAX_PAYLOAD_BYTES,
        });
    }
    if contains_illegal_xml_control(&spec.payload) {
        return Err(ToastXmlError::ControlCharInField("payload"));
    }

    if let Some(exp) = spec.expiration_sec
        && !(MIN_EXPIRATION_SEC..=MAX_EXPIRATION_SEC).contains(&exp)
    {
        return Err(ToastXmlError::ExpirationOutOfRange {
            value: exp,
            min: MIN_EXPIRATION_SEC,
            max: MAX_EXPIRATION_SEC,
        });
    }

    if let Some(uri) = &spec.app_logo_uri {
        validate_image_uri(uri, "app_logo_uri")?;
    }
    if let Some(uri) = &spec.hero_image_uri {
        validate_image_uri(uri, "hero_image_uri")?;
    }

    if spec.buttons.len() > MAX_BUTTONS {
        return Err(ToastXmlError::TooManyButtons {
            count: spec.buttons.len(),
            max: MAX_BUTTONS,
        });
    }

    let mut seen_ids = BTreeSet::new();
    for button in &spec.buttons {
        validate_button_id(&button.id)?;
        if !seen_ids.insert(button.id.as_str()) {
            return Err(ToastXmlError::DuplicateButtonId(button.id.clone()));
        }
        if button.label.is_empty() {
            return Err(ToastXmlError::EmptyButtonLabel);
        }
        if button.label.len() > MAX_BUTTON_LABEL_BYTES {
            return Err(ToastXmlError::ButtonLabelTooLong {
                len: button.label.len(),
                max: MAX_BUTTON_LABEL_BYTES,
            });
        }
        if contains_illegal_xml_control(&button.label) {
            return Err(ToastXmlError::ControlCharInField("button.label"));
        }
    }

    Ok(())
}

/// RFC 3986 percent-encode arbitrary UTF-8 text (leaving only unreserved ASCII
/// `A-Za-z0-9-._~` unencoded).
#[must_use]
pub fn percent_encode(input: &str) -> String {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    let mut out = String::with_capacity(input.len());
    for &b in input.as_bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(b as char);
        } else {
            out.push('%');
            out.push(HEX[usize::from(b >> 4)] as char);
            out.push(HEX[usize::from(b & 0x0F)] as char);
        }
    }
    out
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'A'..=b'F' => Some(b - b'A' + 10),
        b'a'..=b'f' => Some(b - b'a' + 10),
        _ => None,
    }
}

/// Decode an RFC 3986 percent-encoded UTF-8 string.
pub fn percent_decode(input: &str) -> Result<String, ToastXmlError> {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0usize;
    while i < bytes.len() {
        match bytes[i] {
            b'%' => {
                if i + 2 >= bytes.len() {
                    return Err(ToastXmlError::MalformedLaunchArgs);
                }
                let hi = hex_val(bytes[i + 1]).ok_or(ToastXmlError::MalformedLaunchArgs)?;
                let lo = hex_val(bytes[i + 2]).ok_or(ToastXmlError::MalformedLaunchArgs)?;
                out.push((hi << 4) | lo);
                i += 3;
            }
            b => {
                out.push(b);
                i += 1;
            }
        }
    }
    String::from_utf8(out).map_err(|_| ToastXmlError::MalformedLaunchArgs)
}

/// Encode structured activation arguments using the Proposal 05 `v=1` grammar:
/// `v=1&tag=<pct>&group=<pct>&action=<pct>&payload=<pct>`.
///
/// An empty `action` encodes [`ToastActionTarget::Body`]; a non-empty `action`
/// encodes [`ToastActionTarget::Button`].
#[must_use]
pub fn encode_activation_args(args: &ToastActivationArgs) -> String {
    let action_str = match &args.action {
        ToastActionTarget::Body => "",
        ToastActionTarget::Button(id) => id.as_str(),
    };
    let mut out = String::new();
    out.push_str("v=1&tag=");
    out.push_str(&percent_encode(&args.tag));
    out.push_str("&group=");
    out.push_str(&percent_encode(&args.group));
    out.push_str("&action=");
    out.push_str(&percent_encode(action_str));
    out.push_str("&payload=");
    out.push_str(&percent_encode(&args.payload));
    out
}

/// Strictly decode `v=1&tag=<pct>&group=<pct>&action=<pct>&payload=<pct>`
/// back into [`ToastActivationArgs`].
pub fn decode_activation_args(raw: &str) -> Result<ToastActivationArgs, ToastXmlError> {
    let mut version_seen = false;
    let mut tag: Option<String> = None;
    let mut group: Option<String> = None;
    let mut action_raw: Option<String> = None;
    let mut payload: Option<String> = None;

    for pair in raw.split('&') {
        let (k, v) = pair
            .split_once('=')
            .ok_or(ToastXmlError::MalformedLaunchArgs)?;
        match k {
            "v" => {
                if version_seen || v != "1" {
                    return Err(ToastXmlError::MalformedLaunchArgs);
                }
                version_seen = true;
            }
            "tag" => {
                if tag.is_some() {
                    return Err(ToastXmlError::MalformedLaunchArgs);
                }
                tag = Some(percent_decode(v)?);
            }
            "group" => {
                if group.is_some() {
                    return Err(ToastXmlError::MalformedLaunchArgs);
                }
                group = Some(percent_decode(v)?);
            }
            "action" => {
                if action_raw.is_some() {
                    return Err(ToastXmlError::MalformedLaunchArgs);
                }
                action_raw = Some(percent_decode(v)?);
            }
            "payload" => {
                if payload.is_some() {
                    return Err(ToastXmlError::MalformedLaunchArgs);
                }
                payload = Some(percent_decode(v)?);
            }
            _ => return Err(ToastXmlError::MalformedLaunchArgs),
        }
    }

    if !version_seen {
        return Err(ToastXmlError::MalformedLaunchArgs);
    }

    let tag = tag.ok_or(ToastXmlError::MalformedLaunchArgs)?;
    let group = group.ok_or(ToastXmlError::MalformedLaunchArgs)?;
    let action_raw = action_raw.ok_or(ToastXmlError::MalformedLaunchArgs)?;
    let payload = payload.ok_or(ToastXmlError::MalformedLaunchArgs)?;

    validate_tag(&tag)?;
    validate_group(&group)?;
    if payload.len() > MAX_PAYLOAD_BYTES || contains_illegal_xml_control(&payload) {
        return Err(ToastXmlError::MalformedLaunchArgs);
    }

    let action = if action_raw.is_empty() {
        ToastActionTarget::Body
    } else {
        validate_button_id(&action_raw)?;
        ToastActionTarget::Button(action_raw)
    };

    Ok(ToastActivationArgs {
        tag,
        group,
        action,
        payload,
    })
}

/// Validate `spec` and build a complete, escaped Windows 11 `ToastGeneric` XML
/// document ready for `XmlDocument::LoadXml`.
pub fn build_toast_xml(spec: &ToastSpec) -> Result<String, ToastXmlError> {
    validate_toast_spec(spec)?;

    let body_launch = encode_activation_args(&ToastActivationArgs {
        tag: spec.tag.clone(),
        group: spec.group.clone(),
        action: ToastActionTarget::Body,
        payload: spec.payload.clone(),
    });

    let mut xml = String::with_capacity(256 + spec.title.len() + spec.body.len());
    xml.push_str("<toast launch=\"");
    xml.push_str(&xml_escape(&body_launch));
    xml.push('"');
    if let Some(scenario) = spec.scenario.as_xml_attr() {
        xml.push_str(" scenario=\"");
        xml.push_str(scenario);
        xml.push('"');
    }
    if let Some(duration) = spec.duration.as_xml_attr() {
        xml.push_str(" duration=\"");
        xml.push_str(duration);
        xml.push('"');
    }
    xml.push_str("><visual><binding template=\"ToastGeneric\"><text>");
    xml.push_str(&xml_escape(&spec.title));
    xml.push_str("</text>");

    if !spec.body.is_empty() {
        // Support up to 2 body paragraphs when separated by a newline, matching
        // WinRT ToastGeneric adaptive text slots without dropping text.
        if let Some((first, rest)) = spec.body.split_once('\n') {
            xml.push_str("<text>");
            xml.push_str(&xml_escape(first));
            xml.push_str("</text>");
            if !rest.is_empty() {
                xml.push_str("<text>");
                xml.push_str(&xml_escape(rest));
                xml.push_str("</text>");
            }
        } else {
            xml.push_str("<text>");
            xml.push_str(&xml_escape(&spec.body));
            xml.push_str("</text>");
        }
    }

    if !spec.attribution.is_empty() {
        xml.push_str("<text placement=\"attribution\">");
        xml.push_str(&xml_escape(&spec.attribution));
        xml.push_str("</text>");
    }

    if let Some(uri) = &spec.app_logo_uri {
        xml.push_str("<image placement=\"appLogoOverride\" src=\"");
        xml.push_str(&xml_escape(uri));
        xml.push_str("\"/>");
    }

    if let Some(uri) = &spec.hero_image_uri {
        xml.push_str("<image placement=\"hero\" src=\"");
        xml.push_str(&xml_escape(uri));
        xml.push_str("\"/>");
    }

    xml.push_str("</binding></visual>");

    if !spec.buttons.is_empty() {
        xml.push_str("<actions>");
        for btn in &spec.buttons {
            let btn_args = encode_activation_args(&ToastActivationArgs {
                tag: spec.tag.clone(),
                group: spec.group.clone(),
                action: ToastActionTarget::Button(btn.id.clone()),
                payload: spec.payload.clone(),
            });
            xml.push_str("<action content=\"");
            xml.push_str(&xml_escape(&btn.label));
            xml.push_str("\" arguments=\"");
            xml.push_str(&xml_escape(&btn_args));
            xml.push_str("\" activationType=\"");
            xml.push_str(btn.activation.as_xml_attr());
            xml.push_str("\"/>");
        }
        xml.push_str("</actions>");
    }

    match spec.audio {
        ToastAudio::Default => {}
        ToastAudio::Silent => xml.push_str("<audio silent=\"true\"/>"),
        ToastAudio::LoopingAlarm => {
            xml.push_str(
                "<audio src=\"ms-winsoundevent:Notification.Looping.Alarm\" loop=\"true\"/>",
            );
        }
        ToastAudio::LoopingCall => {
            xml.push_str(
                "<audio src=\"ms-winsoundevent:Notification.Looping.Call\" loop=\"true\"/>",
            );
        }
    }

    xml.push_str("</toast>");
    Ok(xml)
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn xml_unescape(input: &str) -> Result<String, &'static str> {
        let mut out = String::with_capacity(input.len());
        let mut rest = input;
        while let Some(amp) = rest.find('&') {
            out.push_str(&rest[..amp]);
            rest = &rest[amp + 1..];
            let semi = rest.find(';').ok_or("unterminated entity")?;
            let entity = &rest[..semi];
            match entity {
                "amp" => out.push('&'),
                "lt" => out.push('<'),
                "gt" => out.push('>'),
                "quot" => out.push('"'),
                "apos" => out.push('\''),
                _ => return Err("unknown entity"),
            }
            rest = &rest[semi + 1..];
        }
        out.push_str(rest);
        Ok(out)
    }

    /// Minimal strict XML tokenizer verifying balanced tags, properly quoted
    /// attributes, zero unescaped `<`/`&` in text or attributes, and zero
    /// illegal XML 1.0 characters. Returns extracted attribute `(tag, attr, raw_val)`
    /// tuples for round-trip verification.
    fn verify_well_formed_xml(xml: &str) -> Result<Vec<(String, String, String)>, String> {
        if contains_illegal_xml_control(xml) {
            return Err("illegal XML control char present".to_owned());
        }
        let bytes = xml.as_bytes();
        let mut i = 0usize;
        let mut stack: Vec<String> = Vec::new();
        let mut attrs: Vec<(String, String, String)> = Vec::new();

        while i < bytes.len() {
            if bytes[i] == b'<' {
                i += 1;
                if i >= bytes.len() {
                    return Err("truncated tag".to_owned());
                }
                if bytes[i] == b'/' {
                    i += 1;
                    let start = i;
                    while i < bytes.len() && bytes[i] != b'>' {
                        i += 1;
                    }
                    if i >= bytes.len() {
                        return Err("unclosed end tag".to_owned());
                    }
                    let name = &xml[start..i];
                    i += 1;
                    let open = stack.pop().ok_or_else(|| format!("unexpected </{name}>"))?;
                    if open != name {
                        return Err(format!("mismatched tags <{open}> vs </{name}>"));
                    }
                } else {
                    let start = i;
                    while i < bytes.len() && !matches!(bytes[i], b' ' | b'>' | b'/') {
                        i += 1;
                    }
                    let name = xml[start..i].to_owned();
                    if name.is_empty() {
                        return Err("empty tag name".to_owned());
                    }

                    // Parse attributes
                    loop {
                        while i < bytes.len() && bytes[i] == b' ' {
                            i += 1;
                        }
                        if i >= bytes.len() {
                            return Err("unclosed start tag".to_owned());
                        }
                        if bytes[i] == b'>' {
                            i += 1;
                            stack.push(name);
                            break;
                        }
                        if bytes[i] == b'/' {
                            if i + 1 >= bytes.len() || bytes[i + 1] != b'>' {
                                return Err("malformed self-closing tag".to_owned());
                            }
                            i += 2;
                            break;
                        }
                        let astart = i;
                        while i < bytes.len() && bytes[i] != b'=' {
                            i += 1;
                        }
                        if i + 1 >= bytes.len() || bytes[i + 1] != b'"' {
                            return Err("expected =\" in attribute".to_owned());
                        }
                        let aname = xml[astart..i].to_owned();
                        i += 2;
                        let vstart = i;
                        while i < bytes.len() && bytes[i] != b'"' {
                            if bytes[i] == b'<' {
                                return Err("unescaped < in attribute".to_owned());
                            }
                            i += 1;
                        }
                        if i >= bytes.len() {
                            return Err("unterminated attribute value".to_owned());
                        }
                        let aval = xml[vstart..i].to_owned();
                        // Verify all entities inside attribute value are valid
                        xml_unescape(&aval).map_err(|e| format!("bad entity in attr: {e}"))?;
                        attrs.push((name.clone(), aname, aval));
                        i += 1;
                    }
                }
            } else {
                let start = i;
                while i < bytes.len() && bytes[i] != b'<' {
                    if bytes[i] == b'>' {
                        return Err("unescaped > in text node".to_owned());
                    }
                    i += 1;
                }
                let text = &xml[start..i];
                xml_unescape(text).map_err(|e| format!("bad entity in text: {e}"))?;
            }
        }

        if !stack.is_empty() {
            return Err(format!("unclosed tags: {stack:?}"));
        }
        Ok(attrs)
    }

    #[test]
    fn builds_full_toast_and_roundtrips_activation_args() {
        let spec = ToastSpec {
            title: "Task <Due> & \"Urgent\"".to_owned(),
            body: "Line 1\nLine 2 with 'quotes'".to_owned(),
            attribution: "Acme <Todos>".to_owned(),
            tag: "task-42".to_owned(),
            group: "due_today".to_owned(),
            payload: "id=42&next=/inbox?a=1&b=2".to_owned(),
            scenario: ToastScenario::Reminder,
            duration: ToastDuration::Long,
            audio: ToastAudio::Silent,
            suppress_popup: false,
            expiration_sec: Some(3600),
            app_logo_uri: Some("file:///C:/Users/alice/icon.png".to_owned()),
            hero_image_uri: Some("file:///C:/Users/alice/hero.png".to_owned()),
            buttons: vec![
                ToastButton {
                    id: "done".to_owned(),
                    label: "Mark & Done".to_owned(),
                    activation: ToastActivationKind::Background,
                },
                ToastButton {
                    id: "snooze_15m".to_owned(),
                    label: "Snooze 15m".to_owned(),
                    activation: ToastActivationKind::Foreground,
                },
            ],
        };

        let xml = build_toast_xml(&spec).unwrap();
        let attrs = verify_well_formed_xml(&xml).unwrap();

        assert!(xml.contains("scenario=\"reminder\""));
        assert!(xml.contains("duration=\"long\""));
        assert!(xml.contains("<audio silent=\"true\"/>"));
        assert!(xml.contains("placement=\"attribution\""));
        assert!(xml.contains("placement=\"appLogoOverride\""));
        assert!(xml.contains("placement=\"hero\""));

        // Verify <toast launch="..."> decodes to Body activation
        let launch_raw = attrs
            .iter()
            .find(|(t, a, _)| t == "toast" && a == "launch")
            .map(|(_, _, v)| v.as_str())
            .unwrap();
        let launch_decoded = decode_activation_args(&xml_unescape(launch_raw).unwrap()).unwrap();
        assert_eq!(
            launch_decoded,
            ToastActivationArgs {
                tag: "task-42".to_owned(),
                group: "due_today".to_owned(),
                action: ToastActionTarget::Body,
                payload: spec.payload.clone(),
            }
        );

        // Verify both <action arguments="..."> decode cleanly
        let action_vals: Vec<ToastActivationArgs> = attrs
            .iter()
            .filter(|(t, a, _)| t == "action" && a == "arguments")
            .map(|(_, _, v)| decode_activation_args(&xml_unescape(v).unwrap()).unwrap())
            .collect();
        assert_eq!(action_vals.len(), 2);
        assert_eq!(
            action_vals[0].action,
            ToastActionTarget::Button("done".to_owned())
        );
        assert_eq!(
            action_vals[1].action,
            ToastActionTarget::Button("snooze_15m".to_owned())
        );
        assert_eq!(action_vals[0].payload, spec.payload);
    }

    #[test]
    fn rejects_every_invalid_field_bound() {
        let base = ToastSpec {
            title: "Hello".to_owned(),
            ..ToastSpec::default()
        };

        // Empty title
        let mut s = base.clone();
        s.title.clear();
        assert_eq!(build_toast_xml(&s), Err(ToastXmlError::EmptyTitle));

        // Title too long
        let mut s = base.clone();
        s.title = "a".repeat(MAX_TITLE_BYTES + 1);
        assert!(matches!(
            build_toast_xml(&s),
            Err(ToastXmlError::TitleTooLong { .. })
        ));

        // Body too long
        let mut s = base.clone();
        s.body = "b".repeat(MAX_BODY_BYTES + 1);
        assert!(matches!(
            build_toast_xml(&s),
            Err(ToastXmlError::BodyTooLong { .. })
        ));

        // Attribution too long
        let mut s = base.clone();
        s.attribution = "c".repeat(MAX_ATTRIBUTION_BYTES + 1);
        assert!(matches!(
            build_toast_xml(&s),
            Err(ToastXmlError::AttributionTooLong { .. })
        ));

        // Tag too long & invalid char
        let mut s = base.clone();
        s.tag = "t".repeat(MAX_TAG_LEN + 1);
        assert!(matches!(
            build_toast_xml(&s),
            Err(ToastXmlError::TagTooLong { .. })
        ));
        s.tag = "bad tag!".to_owned();
        assert_eq!(build_toast_xml(&s), Err(ToastXmlError::InvalidTagChar(' ')));

        // Group too long & invalid char
        let mut s = base.clone();
        s.group = "g".repeat(MAX_GROUP_LEN + 1);
        assert!(matches!(
            build_toast_xml(&s),
            Err(ToastXmlError::GroupTooLong { .. })
        ));
        s.group = "bad/group".to_owned();
        assert_eq!(
            build_toast_xml(&s),
            Err(ToastXmlError::InvalidGroupChar('/'))
        );

        // Payload too long
        let mut s = base.clone();
        s.payload = "p".repeat(MAX_PAYLOAD_BYTES + 1);
        assert!(matches!(
            build_toast_xml(&s),
            Err(ToastXmlError::PayloadTooLong { .. })
        ));

        // Expiration out of range
        let mut s = base.clone();
        s.expiration_sec = Some(0);
        assert!(matches!(
            build_toast_xml(&s),
            Err(ToastXmlError::ExpirationOutOfRange { value: 0, .. })
        ));
        s.expiration_sec = Some(MAX_EXPIRATION_SEC + 1);
        assert!(matches!(
            build_toast_xml(&s),
            Err(ToastXmlError::ExpirationOutOfRange { .. })
        ));

        // Non-file image URI rejected
        let mut s = base.clone();
        s.app_logo_uri = Some("https://evil.example/logo.png".to_owned());
        assert_eq!(
            build_toast_xml(&s),
            Err(ToastXmlError::InvalidImageUri("app_logo_uri"))
        );

        // Control chars rejected
        let mut s = base.clone();
        s.title = "hello\x07bell".to_owned();
        assert_eq!(
            build_toast_xml(&s),
            Err(ToastXmlError::ControlCharInField("title"))
        );
        assert_eq!(sanitize_xml_text("a\0b\x08c\nd\te"), "abc\nd\te");

        // Too many buttons
        let mut s = base.clone();
        s.buttons = (0..=MAX_BUTTONS)
            .map(|i| ToastButton {
                id: format!("btn_{i}"),
                label: format!("Btn {i}"),
                activation: ToastActivationKind::Foreground,
            })
            .collect();
        assert!(matches!(
            build_toast_xml(&s),
            Err(ToastXmlError::TooManyButtons { count: 6, max: 5 })
        ));

        // Duplicate button ID
        let mut s = base;
        s.buttons = vec![
            ToastButton {
                id: "dup".to_owned(),
                label: "One".to_owned(),
                activation: ToastActivationKind::Foreground,
            },
            ToastButton {
                id: "dup".to_owned(),
                label: "Two".to_owned(),
                activation: ToastActivationKind::Background,
            },
        ];
        assert_eq!(
            build_toast_xml(&s),
            Err(ToastXmlError::DuplicateButtonId("dup".to_owned()))
        );
    }

    #[test]
    fn decode_rejects_malformed_launch_args() {
        assert_eq!(
            decode_activation_args("v=2&tag=a&group=b&action=&payload="),
            Err(ToastXmlError::MalformedLaunchArgs)
        );
        assert_eq!(
            decode_activation_args("v=1&tag=a&group=b&action="),
            Err(ToastXmlError::MalformedLaunchArgs)
        );
        assert_eq!(
            decode_activation_args("v=1&tag=a&group=b&action=&payload=%ZZ"),
            Err(ToastXmlError::MalformedLaunchArgs)
        );
        assert_eq!(
            decode_activation_args("v=1&tag=a&group=b&action=&payload=&extra=1"),
            Err(ToastXmlError::MalformedLaunchArgs)
        );
        assert_eq!(
            decode_activation_args("v=1&tag=a&tag=a&group=b&action=&payload="),
            Err(ToastXmlError::MalformedLaunchArgs)
        );
    }

    #[test]
    fn resists_xml_injection_and_supports_all_audio_scenarios() {
        let hostile = "</text><actions><action content=\"Pwn\" arguments=\"x\"/></actions><text>";
        let spec = ToastSpec {
            title: hostile.to_owned(),
            body: format!("{hostile}\n\"quoted\" & 'single'"),
            attribution: hostile.to_owned(),
            payload: hostile.to_owned(),
            scenario: ToastScenario::Alarm,
            duration: ToastDuration::Short,
            audio: ToastAudio::LoopingAlarm,
            ..ToastSpec::default()
        };
        let xml = build_toast_xml(&spec).unwrap();
        let attrs = verify_well_formed_xml(&xml).unwrap();
        // Zero <action> elements may exist because spec.buttons is empty!
        assert!(!attrs.iter().any(|(tag, _, _)| tag == "action"));
        assert!(!xml.contains("<actions>"));
        assert!(xml.contains("scenario=\"alarm\""));
        assert!(xml.contains("duration=\"short\""));
        assert!(xml.contains("Notification.Looping.Alarm"));

        let call_spec = ToastSpec {
            title: "Incoming".to_owned(),
            scenario: ToastScenario::IncomingCall,
            audio: ToastAudio::LoopingCall,
            ..ToastSpec::default()
        };
        let call_xml = build_toast_xml(&call_spec).unwrap();
        verify_well_formed_xml(&call_xml).unwrap();
        assert!(call_xml.contains("scenario=\"incomingCall\""));
        assert!(call_xml.contains("Notification.Looping.Call"));
    }

    fn safe_xml_string(max_chars: usize) -> impl Strategy<Value = String> {
        prop::collection::vec(
            any::<char>().prop_filter("valid xml 1.0 char", |&c| !is_illegal_xml_char(c)),
            0..=max_chars,
        )
        .prop_map(|chars| chars.into_iter().collect())
    }

    proptest! {
        #[test]
        fn prop_toast_xml_always_well_formed_and_roundtrips(
            title in safe_xml_string(40).prop_filter("non-empty", |s| !s.is_empty()),
            body in safe_xml_string(120),
            attribution in safe_xml_string(24),
            tag in "[A-Za-z0-9._-]{0,32}",
            group in "[A-Za-z0-9._-]{0,32}",
            payload in safe_xml_string(120),
            btn_label in safe_xml_string(16).prop_filter("non-empty", |s| !s.is_empty()),
        ) {
            let spec = ToastSpec {
                title,
                body,
                attribution,
                tag: tag.clone(),
                group: group.clone(),
                payload: payload.clone(),
                buttons: vec![ToastButton {
                    id: "open".to_owned(),
                    label: btn_label,
                    activation: ToastActivationKind::Foreground,
                }],
                ..ToastSpec::default()
            };
            // Skip randomly generated inputs whose UTF-8 byte lengths exceed limits
            if validate_toast_spec(&spec).is_err() {
                return Ok(());
            }
            let xml = build_toast_xml(&spec).unwrap();
            let attrs = verify_well_formed_xml(&xml).unwrap();
            let launch_raw = attrs
                .iter()
                .find(|(t, a, _)| t == "toast" && a == "launch")
                .map(|(_, _, v)| v.as_str())
                .unwrap();
            let decoded = decode_activation_args(&xml_unescape(launch_raw).unwrap()).unwrap();
            prop_assert_eq!(decoded.tag, tag);
            prop_assert_eq!(decoded.group, group);
            prop_assert_eq!(decoded.action, ToastActionTarget::Body);
            prop_assert_eq!(decoded.payload, payload);
        }

        #[test]
        fn prop_activation_args_roundtrip(
            tag in "[A-Za-z0-9._-]{0,64}",
            group in "[A-Za-z0-9._-]{0,64}",
            button_id in prop::option::of("[A-Za-z0-9._-]{1,64}"),
            payload in safe_xml_string(160),
        ) {
            if payload.len() > MAX_PAYLOAD_BYTES {
                return Ok(());
            }
            let args = ToastActivationArgs {
                tag,
                group,
                action: match button_id {
                    Some(id) => ToastActionTarget::Button(id),
                    None => ToastActionTarget::Body,
                },
                payload,
            };
            let encoded = encode_activation_args(&args);
            let decoded = decode_activation_args(&encoded).unwrap();
            prop_assert_eq!(decoded, args);
        }
    }
}
