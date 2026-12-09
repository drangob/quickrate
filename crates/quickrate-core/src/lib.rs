pub mod commands;
pub mod filter;
pub mod flashpix;
pub mod scanner;
pub mod tags;
pub mod xmp;

use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

uniffi::setup_scaffolding!();

// ---------------------------------------------------------------------------
// UniFFI facade types & exports for Swift (macOS)
// ---------------------------------------------------------------------------

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum CoreError {
    #[error("no XMP rating field")]
    NoRatingField,
    #[error("more than one XMP rating field")]
    MultipleRatingFields,
    #[error("XMP packet is marked read-only")]
    ReadOnlyPacket,
    #[error("existing rating isn't a single digit")]
    UnpatchableValue,
    #[error("rating {rating} is outside 0–5")]
    OutOfRange { rating: i32 },
    #[error("rating didn't read back after writing")]
    VerifyFailed,
    #[error("{message}")]
    Io { message: String },
}

impl From<xmp::RatingError> for CoreError {
    fn from(e: xmp::RatingError) -> Self {
        match e {
            xmp::RatingError::NoRatingField => Self::NoRatingField,
            xmp::RatingError::MultipleRatingFields => Self::MultipleRatingFields,
            xmp::RatingError::ReadOnlyPacket => Self::ReadOnlyPacket,
            xmp::RatingError::UnpatchableValue => Self::UnpatchableValue,
            xmp::RatingError::OutOfRange(rating) => Self::OutOfRange { rating },
            xmp::RatingError::VerifyFailed => Self::VerifyFailed,
            xmp::RatingError::Io(message) => Self::Io { message },
        }
    }
}

impl From<std::io::Error> for CoreError {
    fn from(e: std::io::Error) -> Self {
        Self::Io {
            message: e.to_string(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiRatingField {
    pub offset: u64,
    pub length: u64,
    pub value: Option<i32>,
    pub is_writable: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiTagColor {
    None,
    Gray,
    Green,
    Purple,
    Blue,
    Yellow,
    Red,
    Orange,
}

impl From<tags::TagColor> for FfiTagColor {
    fn from(c: tags::TagColor) -> Self {
        match c {
            tags::TagColor::None => Self::None,
            tags::TagColor::Gray => Self::Gray,
            tags::TagColor::Green => Self::Green,
            tags::TagColor::Purple => Self::Purple,
            tags::TagColor::Blue => Self::Blue,
            tags::TagColor::Yellow => Self::Yellow,
            tags::TagColor::Red => Self::Red,
            tags::TagColor::Orange => Self::Orange,
        }
    }
}

impl From<FfiTagColor> for tags::TagColor {
    fn from(c: FfiTagColor) -> Self {
        match c {
            FfiTagColor::None => Self::None,
            FfiTagColor::Gray => Self::Gray,
            FfiTagColor::Green => Self::Green,
            FfiTagColor::Purple => Self::Purple,
            FfiTagColor::Blue => Self::Blue,
            FfiTagColor::Yellow => Self::Yellow,
            FfiTagColor::Red => Self::Red,
            FfiTagColor::Orange => Self::Orange,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiTag {
    pub name: String,
    pub color: FfiTagColor,
}

impl From<tags::PhotoTag> for FfiTag {
    fn from(t: tags::PhotoTag) -> Self {
        Self {
            name: t.name,
            color: t.color.into(),
        }
    }
}

impl From<FfiTag> for tags::PhotoTag {
    fn from(t: FfiTag) -> Self {
        Self {
            name: t.name,
            color: t.color.into(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiTagChange {
    Add { tags: Vec<FfiTag> },
    Remove { tags: Vec<FfiTag> },
    Clear,
}

impl From<tags::TagChange> for FfiTagChange {
    fn from(c: tags::TagChange) -> Self {
        match c {
            tags::TagChange::Add(ts) => Self::Add {
                tags: ts.into_iter().map(Into::into).collect(),
            },
            tags::TagChange::Remove(ts) => Self::Remove {
                tags: ts.into_iter().map(Into::into).collect(),
            },
            tags::TagChange::Clear => Self::Clear,
        }
    }
}

impl From<FfiTagChange> for tags::TagChange {
    fn from(c: FfiTagChange) -> Self {
        match c {
            FfiTagChange::Add { tags: ts } => Self::Add(ts.into_iter().map(Into::into).collect()),
            FfiTagChange::Remove { tags: ts } => {
                Self::Remove(ts.into_iter().map(Into::into).collect())
            }
            FfiTagChange::Clear => Self::Clear,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPhoto {
    pub id: String,
    pub name: String,
    pub jpeg: Option<String>,
    pub raw: Option<String>,
    pub date_unix_secs: Option<f64>,
}

impl From<scanner::Photo> for FfiPhoto {
    fn from(p: scanner::Photo) -> Self {
        let date_unix_secs = p
            .date
            .and_then(|d| d.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_secs_f64());
        Self {
            id: p.id,
            name: p.name,
            jpeg: p.jpeg.map(|x| x.to_string_lossy().into_owned()),
            raw: p.raw.map(|x| x.to_string_lossy().into_owned()),
            date_unix_secs,
        }
    }
}

impl From<FfiPhoto> for scanner::Photo {
    fn from(p: FfiPhoto) -> Self {
        let date = p
            .date_unix_secs
            .filter(|&s| s >= 0.0)
            .map(|s| UNIX_EPOCH + Duration::from_secs_f64(s));
        Self {
            id: p.id,
            name: p.name,
            jpeg: p.jpeg.map(PathBuf::from),
            raw: p.raw.map(PathBuf::from),
            date,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPhotoMetadata {
    pub rating: Option<i32>,
    pub tags: Vec<FfiTag>,
}

impl From<FfiPhotoMetadata> for filter::PhotoMetadata {
    fn from(m: FfiPhotoMetadata) -> Self {
        Self {
            rating: m.rating,
            tags: m.tags.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiRatingFilter {
    Any,
    Unrated,
    AtLeast { value: i32 },
    Exactly { value: i32 },
    AtMost { value: i32 },
}

impl From<filter::RatingFilter> for FfiRatingFilter {
    fn from(r: filter::RatingFilter) -> Self {
        match r {
            filter::RatingFilter::Any => Self::Any,
            filter::RatingFilter::Unrated => Self::Unrated,
            filter::RatingFilter::AtLeast(value) => Self::AtLeast { value },
            filter::RatingFilter::Exactly(value) => Self::Exactly { value },
            filter::RatingFilter::AtMost(value) => Self::AtMost { value },
        }
    }
}

impl From<FfiRatingFilter> for filter::RatingFilter {
    fn from(r: FfiRatingFilter) -> Self {
        match r {
            FfiRatingFilter::Any => Self::Any,
            FfiRatingFilter::Unrated => Self::Unrated,
            FfiRatingFilter::AtLeast { value } => Self::AtLeast(value),
            FfiRatingFilter::Exactly { value } => Self::Exactly(value),
            FfiRatingFilter::AtMost { value } => Self::AtMost(value),
        }
    }
}

#[derive(Debug, Clone, Copy, uniffi::Enum)]
pub enum FfiTagMatch {
    Any,
    All,
}

impl From<filter::TagMatch> for FfiTagMatch {
    fn from(m: filter::TagMatch) -> Self {
        match m {
            filter::TagMatch::Any => Self::Any,
            filter::TagMatch::All => Self::All,
        }
    }
}

impl From<FfiTagMatch> for filter::TagMatch {
    fn from(m: FfiTagMatch) -> Self {
        match m {
            FfiTagMatch::Any => Self::Any,
            FfiTagMatch::All => Self::All,
        }
    }
}

#[derive(Debug, Clone, Copy, uniffi::Enum)]
pub enum FfiKindFilter {
    All,
    WithRaw,
    JpegOnly,
    RawOnly,
}

impl From<filter::KindFilter> for FfiKindFilter {
    fn from(k: filter::KindFilter) -> Self {
        match k {
            filter::KindFilter::All => Self::All,
            filter::KindFilter::WithRaw => Self::WithRaw,
            filter::KindFilter::JpegOnly => Self::JpegOnly,
            filter::KindFilter::RawOnly => Self::RawOnly,
        }
    }
}

impl From<FfiKindFilter> for filter::KindFilter {
    fn from(k: FfiKindFilter) -> Self {
        match k {
            FfiKindFilter::All => Self::All,
            FfiKindFilter::WithRaw => Self::WithRaw,
            FfiKindFilter::JpegOnly => Self::JpegOnly,
            FfiKindFilter::RawOnly => Self::RawOnly,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPhotoFilter {
    pub rating: FfiRatingFilter,
    pub tags: Vec<FfiTag>,
    pub tag_match: FfiTagMatch,
    pub kind: FfiKindFilter,
    pub name: String,
}

impl From<filter::PhotoFilter> for FfiPhotoFilter {
    fn from(f: filter::PhotoFilter) -> Self {
        Self {
            rating: f.rating.into(),
            tags: f.tags.into_iter().map(Into::into).collect(),
            tag_match: f.tag_match.into(),
            kind: f.kind.into(),
            name: f.name,
        }
    }
}

impl From<FfiPhotoFilter> for filter::PhotoFilter {
    fn from(f: FfiPhotoFilter) -> Self {
        Self {
            rating: f.rating.into(),
            tags: f.tags.into_iter().map(Into::into).collect(),
            tag_match: f.tag_match.into(),
            kind: f.kind.into(),
            name: f.name,
        }
    }
}

#[derive(Debug, Clone, Copy, uniffi::Enum)]
pub enum FfiCommandKind {
    Rate,
    GoTo,
    Tag,
    Untag,
    Browse,
    Open,
}

impl From<commands::CommandKind> for FfiCommandKind {
    fn from(k: commands::CommandKind) -> Self {
        match k {
            commands::CommandKind::Rate => Self::Rate,
            commands::CommandKind::GoTo => Self::GoTo,
            commands::CommandKind::Tag => Self::Tag,
            commands::CommandKind::Untag => Self::Untag,
            commands::CommandKind::Browse => Self::Browse,
            commands::CommandKind::Open => Self::Open,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiCommandSpec {
    pub kind: FfiCommandKind,
    pub name: String,
    pub aliases: Vec<String>,
    pub usage: String,
    pub summary: String,
}

impl From<&commands::CommandSpec> for FfiCommandSpec {
    fn from(s: &commands::CommandSpec) -> Self {
        Self {
            kind: s.kind.into(),
            name: s.name.to_string(),
            aliases: s.aliases.iter().map(|a| (*a).to_string()).collect(),
            usage: s.usage.to_string(),
            summary: s.summary.to_string(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiPhotoTarget {
    Number { number: u64 },
    Name { name: String },
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiCommand {
    Rate { rating: i32 },
    GoTo { target: FfiPhotoTarget },
    Tag { change: FfiTagChange },
    Browse { filter: Option<FfiPhotoFilter> },
    Open { path: Option<String> },
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum FfiCommandError {
    #[error("")]
    Empty,
    #[error("Unknown command “{word}”. Try rate, go to, tag, untag, browse or open.")]
    Unknown { word: String },
    #[error("Usage: {usage}")]
    Usage { usage: String, spec: FfiCommandSpec },
}

// ---------------------------------------------------------------------------
// Exported UniFFI functions
// ---------------------------------------------------------------------------

#[uniffi::export]
pub fn xmp_read_rating(path: String) -> Result<Option<i32>, CoreError> {
    Ok(xmp::read_rating(Path::new(&path))?)
}

#[uniffi::export]
pub fn xmp_write_rating(rating: i32, path: String) -> Result<(), CoreError> {
    Ok(xmp::write_rating(rating, Path::new(&path))?)
}

#[uniffi::export]
pub fn xmp_locate_in_bytes(bytes: Vec<u8>) -> Result<FfiRatingField, CoreError> {
    let f = xmp::locate_in_bytes(&bytes)?;
    Ok(FfiRatingField {
        offset: f.offset as u64,
        length: f.length as u64,
        value: f.value,
        is_writable: f.is_writable,
    })
}

#[uniffi::export]
pub fn tags_read(path: String) -> Result<Vec<FfiTag>, CoreError> {
    Ok(tags::read_tags(Path::new(&path))?
        .into_iter()
        .map(Into::into)
        .collect())
}

#[uniffi::export]
pub fn tags_write(tag_list: Vec<FfiTag>, path: String) -> Result<(), CoreError> {
    let native: Vec<tags::PhotoTag> = tag_list.into_iter().map(Into::into).collect();
    Ok(tags::write_tags(&native, Path::new(&path))?)
}

#[uniffi::export]
pub fn tags_update(path: String, change: FfiTagChange) -> Result<(), CoreError> {
    let native: tags::TagChange = change.into();
    Ok(tags::update_tags(Path::new(&path), &native)?)
}

#[uniffi::export]
pub fn tags_apply_change(tag_list: Vec<FfiTag>, change: FfiTagChange) -> Vec<FfiTag> {
    let native_tags: Vec<tags::PhotoTag> = tag_list.into_iter().map(Into::into).collect();
    let native_change: tags::TagChange = change.into();
    native_change
        .applied(&native_tags)
        .into_iter()
        .map(Into::into)
        .collect()
}

#[uniffi::export]
pub fn scanner_scan_folder(root: String) -> Vec<FfiPhoto> {
    scanner::scan_folder(Path::new(&root))
        .into_iter()
        .map(Into::into)
        .collect()
}

#[uniffi::export]
pub fn scanner_mounted_cards() -> Vec<String> {
    scanner::mounted_cards()
        .into_iter()
        .map(|p| p.to_string_lossy().into_owned())
        .collect()
}

#[uniffi::export]
pub fn scanner_is_card(volume: String) -> bool {
    scanner::is_card(Path::new(&volume))
}

#[uniffi::export]
pub fn filter_matches(
    photo_filter: FfiPhotoFilter,
    photo: FfiPhoto,
    metadata: Option<FfiPhotoMetadata>,
) -> bool {
    let f: filter::PhotoFilter = photo_filter.into();
    let p: scanner::Photo = photo.into();
    let m: Option<filter::PhotoMetadata> = metadata.map(Into::into);
    f.matches(&p, m.as_ref())
}

#[uniffi::export]
pub fn filter_summary(photo_filter: FfiPhotoFilter) -> String {
    let f: filter::PhotoFilter = photo_filter.into();
    f.summary()
}

#[uniffi::export]
pub fn filter_parse(words: Vec<String>) -> Option<FfiPhotoFilter> {
    let refs: Vec<&str> = words.iter().map(String::as_str).collect();
    filter::PhotoFilter::parse(&refs).map(Into::into)
}

#[uniffi::export]
pub fn commands_specs() -> Vec<FfiCommandSpec> {
    commands::SPECS.iter().map(Into::into).collect()
}

#[uniffi::export]
pub fn commands_parse(input: String) -> Result<FfiCommand, FfiCommandError> {
    match commands::parse_command(&input) {
        Ok(commands::Command::Rate(rating)) => Ok(FfiCommand::Rate { rating }),
        Ok(commands::Command::GoTo(commands::PhotoTarget::Number(n))) => Ok(FfiCommand::GoTo {
            target: FfiPhotoTarget::Number { number: n as u64 },
        }),
        Ok(commands::Command::GoTo(commands::PhotoTarget::Name(name))) => Ok(FfiCommand::GoTo {
            target: FfiPhotoTarget::Name { name },
        }),
        Ok(commands::Command::Tag(change)) => Ok(FfiCommand::Tag {
            change: change.into(),
        }),
        Ok(commands::Command::Browse(f)) => Ok(FfiCommand::Browse {
            filter: f.map(Into::into),
        }),
        Ok(commands::Command::Open(path)) => Ok(FfiCommand::Open { path }),
        Err(commands::CommandError::Empty) => Err(FfiCommandError::Empty),
        Err(commands::CommandError::Unknown(word)) => Err(FfiCommandError::Unknown { word }),
        Err(commands::CommandError::Usage(spec)) => Err(FfiCommandError::Usage {
            usage: spec.usage.to_string(),
            spec: spec.into(),
        }),
    }
}

#[uniffi::export]
pub fn commands_suggestions(input: String) -> Vec<FfiCommandSpec> {
    commands::suggestions(&input)
        .into_iter()
        .map(Into::into)
        .collect()
}

#[uniffi::export]
pub fn flashpix_extract(head: Vec<u8>) -> Option<Vec<u8>> {
    flashpix::flashpix_jpeg(&head)
}

#[uniffi::export]
pub fn raf_embedded_jpeg(path: String) -> Option<Vec<u8>> {
    flashpix::embedded_jpeg_in_raf(Path::new(&path))
}

#[allow(dead_code)]
fn _keep_systemtime_import(_: SystemTime) {}
