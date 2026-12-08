use std::fs::{self, File};
use std::io::{self, Cursor, Write};
use std::path::{Path, PathBuf};

/// Finder's label colour numbers, as stored in both `_kMDItemUserTags` and `FinderInfo`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum TagColor {
    None = 0,
    Gray = 1,
    Green = 2,
    Purple = 3,
    Blue = 4,
    Yellow = 5,
    Red = 6,
    Orange = 7,
}

impl TagColor {
    pub fn from_raw(raw: u8) -> Option<Self> {
        match raw {
            0 => Some(Self::None),
            1 => Some(Self::Gray),
            2 => Some(Self::Green),
            3 => Some(Self::Purple),
            4 => Some(Self::Blue),
            5 => Some(Self::Yellow),
            6 => Some(Self::Red),
            7 => Some(Self::Orange),
            _ => None,
        }
    }

    pub fn rgb(self) -> [u8; 3] {
        match self {
            Self::None => [142, 142, 147],
            Self::Gray => [142, 142, 147],
            Self::Green => [48, 209, 88],
            Self::Purple => [191, 90, 242],
            Self::Blue => [10, 132, 255],
            Self::Yellow => [255, 214, 10],
            Self::Red => [255, 69, 58],
            Self::Orange => [255, 159, 10],
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct PhotoTag {
    pub name: String,
    pub color: TagColor,
}

impl PhotoTag {
    pub fn new(name: impl Into<String>, color: TagColor) -> Self {
        Self {
            name: name.into(),
            color,
        }
    }

    /// Finder's seven colour tags in standard menu order.
    pub fn standard() -> Vec<PhotoTag> {
        let grey = if is_us_english_locale() { "Gray" } else { "Grey" };
        vec![
            PhotoTag::new("Red", TagColor::Red),
            PhotoTag::new("Orange", TagColor::Orange),
            PhotoTag::new("Yellow", TagColor::Yellow),
            PhotoTag::new("Green", TagColor::Green),
            PhotoTag::new("Blue", TagColor::Blue),
            PhotoTag::new("Purple", TagColor::Purple),
            PhotoTag::new(grey, TagColor::Gray),
        ]
    }

    /// Colour names map to standard tags; anything else becomes an uncoloured custom tag.
    pub fn named(name: &str) -> PhotoTag {
        let probe = PhotoTag::new(name, TagColor::None);
        Self::standard()
            .into_iter()
            .find(|t| t.matches(&probe))
            .unwrap_or(probe)
    }

    pub fn matches(&self, other: &PhotoTag) -> bool {
        self.match_key() == other.match_key()
    }

    fn match_key(&self) -> String {
        let lowered = self.name.to_lowercase();
        if lowered == "grey" {
            "gray".to_string()
        } else {
            lowered
        }
    }
}

fn is_us_english_locale() -> bool {
    for var in ["LC_ALL", "LC_MESSAGES", "LANG"] {
        if let Ok(val) = std::env::var(var) {
            if !val.is_empty() {
                return val.starts_with("en_US");
            }
        }
    }
    false
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TagChange {
    Add(Vec<PhotoTag>),
    Remove(Vec<PhotoTag>),
    Clear,
}

impl TagChange {
    pub fn applied(&self, tags: &[PhotoTag]) -> Vec<PhotoTag> {
        match self {
            Self::Add(added) => {
                let mut result = tags.to_vec();
                for new_tag in added {
                    if !result.iter().any(|t| t.matches(new_tag)) {
                        result.push(new_tag.clone());
                    }
                }
                result
            }
            Self::Remove(removed) => tags
                .iter()
                .filter(|tag| !removed.iter().any(|r| tag.matches(r)))
                .cloned()
                .collect(),
            Self::Clear => Vec::new(),
        }
    }
}

const FINDER_TAGS_ATTR: &str = "com.apple.metadata:_kMDItemUserTags";
#[cfg(target_os = "linux")]
const XDG_TAGS_ATTR: &str = "user.xdg.tags";

const APPLEDOUBLE_MAGIC: u32 = 0x0005_1607;
const APPLEDOUBLE_VERSION: u32 = 0x0002_0000;
const ENTRY_RESOURCE_FORK: u32 = 2;
const ENTRY_FINDER_INFO: u32 = 9;
const ATTR_MAGIC: u32 = 0x4154_5452; // "ATTR"
const FINDER_INFO_LEN: usize = 32;
const LABEL_BYTE: usize = 9;
const LABEL_MASK: u8 = 0x0E;

/// Path to the macOS AppleDouble sidecar (`._<filename>`) for a given file.
pub fn appledouble_path(path: &Path) -> Option<PathBuf> {
    let file_name = path.file_name()?.to_string_lossy();
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    Some(parent.join(format!("._{file_name}")))
}

/// Reads tags for `path`.
///
/// Checks macOS AppleDouble (`._<file>`) first (so SD cards tagged in Finder work seamlessly on
/// Linux with full colour fidelity), then falls back to Linux `user.xdg.tags` xattr (and on macOS,
/// native `com.apple.metadata:_kMDItemUserTags`).
pub fn read_tags(path: &Path) -> io::Result<Vec<PhotoTag>> {
    if let Some(ad_path) = appledouble_path(path)
        && ad_path.exists()
        && let Ok(tags) = read_appledouble_tags(&ad_path)
        && !tags.is_empty()
    {
        return Ok(tags);
    }

    #[cfg(target_os = "macos")]
    {
        if let Ok(Some(data)) = xattr::get(path, FINDER_TAGS_ATTR) {
            return decode_finder_plist(&data);
        }
    }

    #[cfg(target_os = "linux")]
    {
        if let Ok(Some(data)) = xattr::get(path, XDG_TAGS_ATTR) {
            return Ok(decode_xdg_tags(&data));
        }
    }

    Ok(Vec::new())
}

pub fn update_tags(path: &Path, change: &TagChange) -> io::Result<()> {
    let current = read_tags(path)?;
    let updated = change.applied(&current);
    if updated == current {
        return Ok(());
    }
    write_tags(&updated, path)
}

/// Writes tags to `path`.
///
/// On Linux:
/// - Writes `user.xdg.tags` on filesystems that support xattrs (ext4, btrfs, xfs, etc.).
/// - If xattrs are unsupported (FAT/exFAT SD cards -> `EOPNOTSUPP`) OR an AppleDouble `._` sidecar
///   already exists, writes macOS-compatible AppleDouble (`._<file>`) with both
///   `com.apple.metadata:_kMDItemUserTags` and `FinderInfo` colour label.
///
/// On macOS:
/// - Writes native Finder xattrs directly (macOS kernel handles `._` automatically on exFAT).
pub fn write_tags(tags: &[PhotoTag], path: &Path) -> io::Result<()> {
    #[cfg(target_os = "macos")]
    {
        write_macos_native_xattrs(tags, path)
    }

    #[cfg(target_os = "linux")]
    {
        let ad_path = appledouble_path(path);
        let ad_exists = ad_path.as_ref().is_some_and(|p| p.exists());

        let xattr_result = write_linux_xdg_tags(tags, path);
        match xattr_result {
            Ok(()) => {
                // Keep existing AppleDouble sidecar in sync if present.
                if ad_exists && let Some(ad) = ad_path {
                    write_appledouble_tags(tags, &ad)?;
                }
                Ok(())
            }
            Err(e) if is_xattr_unsupported(&e) => {
                if let Some(ad) = ad_path {
                    write_appledouble_tags(tags, &ad)
                } else {
                    Err(e)
                }
            }
            Err(e) => Err(e),
        }
    }

    #[cfg(not(any(target_os = "linux", target_os = "macos")))]
    {
        if let Some(ad) = appledouble_path(path) {
            write_appledouble_tags(tags, &ad)
        } else {
            Ok(())
        }
    }
}

#[cfg(target_os = "linux")]
fn is_xattr_unsupported(err: &io::Error) -> bool {
    matches!(
        err.raw_os_error(),
        Some(libc_eopnotsupp) if libc_eopnotsupp == 95 || libc_eopnotsupp == 38 || libc_eopnotsupp == 1
    ) || err.kind() == io::ErrorKind::Unsupported
}

#[cfg(target_os = "linux")]
fn write_linux_xdg_tags(tags: &[PhotoTag], path: &Path) -> io::Result<()> {
    if tags.is_empty() {
        match xattr::remove(path, XDG_TAGS_ATTR) {
            Ok(()) => Ok(()),
            Err(e) if e.raw_os_error() == Some(61) => Ok(()), // ENODATA
            Err(e) => Err(e),
        }
    } else {
        let encoded = encode_xdg_tags(tags);
        xattr::set(path, XDG_TAGS_ATTR, encoded.as_bytes())
    }
}

#[cfg(target_os = "macos")]
fn write_macos_native_xattrs(tags: &[PhotoTag], path: &Path) -> io::Result<()> {
    if tags.is_empty() {
        let _ = xattr::remove(path, FINDER_TAGS_ATTR);
    } else {
        let data = encode_finder_plist(tags)?;
        xattr::set(path, FINDER_TAGS_ATTR, &data)?;
    }

    let color = primary_color(tags);
    let mut info = xattr::get(path, "com.apple.FinderInfo")?.unwrap_or_default();
    if info.len() < FINDER_INFO_LEN {
        info.resize(FINDER_INFO_LEN, 0);
    }
    info[LABEL_BYTE] = (info[LABEL_BYTE] & !LABEL_MASK) | ((color as u8) << 1);
    if info.iter().all(|&b| b == 0) {
        let _ = xattr::remove(path, "com.apple.FinderInfo");
    } else {
        xattr::set(path, "com.apple.FinderInfo", &info)?;
    }
    Ok(())
}

fn primary_color(tags: &[PhotoTag]) -> TagColor {
    tags.iter()
        .find(|t| t.color != TagColor::None)
        .map(|t| t.color)
        .unwrap_or(TagColor::None)
}

pub fn encode_xdg_tags(tags: &[PhotoTag]) -> String {
    tags.iter()
        .map(|t| t.name.as_str())
        .collect::<Vec<_>>()
        .join(",")
}

pub fn decode_xdg_tags(data: &[u8]) -> Vec<PhotoTag> {
    let text = String::from_utf8_lossy(data);
    text.split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(PhotoTag::named)
        .collect()
}

pub fn encode_finder_plist(tags: &[PhotoTag]) -> io::Result<Vec<u8>> {
    let entries: Vec<plist::Value> = tags
        .iter()
        .map(|t| plist::Value::String(format!("{}\n{}", t.name, t.color as u8)))
        .collect();
    let mut buf = Vec::new();
    plist::to_writer_binary(&mut buf, &plist::Value::Array(entries))
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
    Ok(buf)
}

pub fn decode_finder_plist(data: &[u8]) -> io::Result<Vec<PhotoTag>> {
    let value = plist::Value::from_reader(Cursor::new(data))
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
    let Some(arr) = value.as_array() else {
        return Ok(Vec::new());
    };
    let mut tags = Vec::new();
    for item in arr {
        let Some(entry) = item.as_string() else {
            continue;
        };
        let mut parts = entry.splitn(2, '\n');
        let name = parts.next().unwrap_or_default().to_string();
        let color = parts
            .next()
            .and_then(|s| s.parse::<u8>().ok())
            .and_then(TagColor::from_raw)
            .unwrap_or(TagColor::None);
        if !name.is_empty() {
            tags.push(PhotoTag::new(name, color));
        }
    }
    Ok(tags)
}

// ---------------------------------------------------------------------------
// AppleDouble v2 (`._<filename>`) reader and writer
// ---------------------------------------------------------------------------

#[derive(Debug, Clone)]
struct AppleDoubleEntry {
    id: u32,
    data: Vec<u8>,
}

#[derive(Debug, Clone)]
struct AppleDoubleAttr {
    name: String,
    value: Vec<u8>,
}

#[derive(Debug, Clone)]
struct ParsedAppleDouble {
    finder_info: [u8; FINDER_INFO_LEN],
    attrs: Vec<AppleDoubleAttr>,
    other_entries: Vec<AppleDoubleEntry>,
}

impl Default for ParsedAppleDouble {
    fn default() -> Self {
        Self {
            finder_info: [0u8; FINDER_INFO_LEN],
            attrs: Vec::new(),
            other_entries: Vec::new(),
        }
    }
}

fn read_be_u16(b: &[u8], off: usize) -> Option<u16> {
    Some(u16::from_be_bytes(b.get(off..off + 2)?.try_into().ok()?))
}

fn read_be_u32(b: &[u8], off: usize) -> Option<u32> {
    Some(u32::from_be_bytes(b.get(off..off + 4)?.try_into().ok()?))
}

fn parse_appledouble(bytes: &[u8]) -> Option<ParsedAppleDouble> {
    if bytes.len() < 26 {
        return None;
    }
    let magic = read_be_u32(bytes, 0)?;
    let version = read_be_u32(bytes, 4)?;
    if magic != APPLEDOUBLE_MAGIC || version != APPLEDOUBLE_VERSION {
        return None;
    }
    let entry_count = read_be_u16(bytes, 24)? as usize;
    if bytes.len() < 26 + entry_count * 12 {
        return None;
    }

    let mut parsed = ParsedAppleDouble::default();

    for i in 0..entry_count {
        let desc = 26 + i * 12;
        let id = read_be_u32(bytes, desc)?;
        let offset = read_be_u32(bytes, desc + 4)? as usize;
        let length = read_be_u32(bytes, desc + 8)? as usize;
        let end = offset.checked_add(length)?;
        if end > bytes.len() {
            continue;
        }
        if id == ENTRY_FINDER_INFO {
            let fi_len = length.min(FINDER_INFO_LEN);
            parsed.finder_info[..fi_len].copy_from_slice(&bytes[offset..offset + fi_len]);

            // Extended attributes follow FinderInfo + 2 bytes padding (at offset + 34).
            let attr_hdr_off = offset + FINDER_INFO_LEN + 2;
            if attr_hdr_off + 36 <= bytes.len() && read_be_u32(bytes, attr_hdr_off) == Some(ATTR_MAGIC) {
                let num_attrs = read_be_u16(bytes, attr_hdr_off + 34).unwrap_or(0) as usize;
                let mut cursor = attr_hdr_off + 36;
                for _ in 0..num_attrs {
                    if cursor + 11 > bytes.len() {
                        break;
                    }
                    let val_off = read_be_u32(bytes, cursor)? as usize;
                    let val_len = read_be_u32(bytes, cursor + 4)? as usize;
                    let namelen = bytes[cursor + 10] as usize;
                    let name_start = cursor + 11;
                    let name_end = name_start + namelen;
                    if name_end > bytes.len() {
                        break;
                    }
                    let raw_name = &bytes[name_start..name_end];
                    let trimmed = raw_name.strip_suffix(&[0]).unwrap_or(raw_name);
                    let name = String::from_utf8_lossy(trimmed).into_owned();
                    if let Some(val_end) = val_off.checked_add(val_len)
                        && val_end <= bytes.len()
                    {
                        parsed.attrs.push(AppleDoubleAttr {
                            name,
                            value: bytes[val_off..val_end].to_vec(),
                        });
                    }
                    // Each attr_entry is padded to a 4-byte boundary.
                    cursor = (name_end + 3) & !3;
                }
            }
        } else if id == ENTRY_RESOURCE_FORK && length == 0 {
            // Skip empty placeholder resource fork; we emit a minimal one on write.
        } else {
            parsed.other_entries.push(AppleDoubleEntry {
                id,
                data: bytes[offset..end].to_vec(),
            });
        }
    }

    Some(parsed)
}

fn serialize_appledouble(doc: &ParsedAppleDouble) -> Vec<u8> {
    // Entries: Entry 9 (FinderInfo + optional ATTR) + any other preserved entries + Entry 2 (ResourceFork if not already in other_entries).
    let has_rsrc = doc.other_entries.iter().any(|e| e.id == ENTRY_RESOURCE_FORK);
    let entry_count = 1 + doc.other_entries.len() + usize::from(!has_rsrc);

    // Header (26 bytes) + entry descriptors (12 * entry_count).
    let finder_info_offset = 26 + entry_count * 12;

    // Build Entry 9 (FinderInfo + ATTR block if attrs non-empty).
    let mut entry9 = Vec::new();
    entry9.extend_from_slice(&doc.finder_info);

    if !doc.attrs.is_empty() {
        // 2-byte pad so ATTR header starts at finder_info_offset + 34 (4-byte aligned when entry_count == 2 -> 50 + 34 = 84).
        let pad_len = (4 - ((finder_info_offset + FINDER_INFO_LEN) % 4)) % 4;
        // Standard macOS always has at least 2 bytes between FinderInfo (32) and ATTR when entry_count=2 (50+32=82 -> +2 = 84).
        let pad_len = if pad_len == 0 { 0 } else { pad_len };
        entry9.resize(FINDER_INFO_LEN + pad_len, 0);

        let attr_hdr_off = finder_info_offset + entry9.len();
        // Calculate total size of attr_entry headers.
        let mut entries_header_len = 0usize;
        for attr in &doc.attrs {
            let namelen = attr.name.len() + 1; // NUL-terminated
            let rec_len = (11 + namelen + 3) & !3;
            entries_header_len += rec_len;
        }

        let data_start = attr_hdr_off + 36 + entries_header_len;
        let data_length: usize = doc.attrs.iter().map(|a| a.value.len()).sum();
        let total_size = data_start + data_length;

        // Write ATTR header (36 bytes).
        entry9.extend_from_slice(&ATTR_MAGIC.to_be_bytes());
        entry9.extend_from_slice(&0u32.to_be_bytes()); // debug_tag
        entry9.extend_from_slice(&(total_size as u32).to_be_bytes());
        entry9.extend_from_slice(&(data_start as u32).to_be_bytes());
        entry9.extend_from_slice(&(data_length as u32).to_be_bytes());
        entry9.extend_from_slice(&[0u8; 12]); // reserved
        entry9.extend_from_slice(&0u16.to_be_bytes()); // flags
        entry9.extend_from_slice(&(doc.attrs.len() as u16).to_be_bytes());

        // Write attr_entry descriptors.
        let mut val_cursor = data_start;
        for attr in &doc.attrs {
            let name_bytes = attr.name.as_bytes();
            let namelen = (name_bytes.len() + 1) as u8;
            entry9.extend_from_slice(&(val_cursor as u32).to_be_bytes());
            entry9.extend_from_slice(&(attr.value.len() as u32).to_be_bytes());
            entry9.extend_from_slice(&0u16.to_be_bytes()); // flags
            entry9.push(namelen);
            entry9.extend_from_slice(name_bytes);
            entry9.push(0); // NUL terminator
            while (finder_info_offset + entry9.len()) % 4 != 0 {
                entry9.push(0);
            }
            val_cursor += attr.value.len();
        }

        // Write attr values.
        for attr in &doc.attrs {
            entry9.extend_from_slice(&attr.value);
        }
    }

    // Assemble final buffer.
    let mut out = Vec::new();
    out.extend_from_slice(&APPLEDOUBLE_MAGIC.to_be_bytes());
    out.extend_from_slice(&APPLEDOUBLE_VERSION.to_be_bytes());
    out.extend_from_slice(b"Mac OS X        ");
    out.extend_from_slice(&(entry_count as u16).to_be_bytes());

    let mut next_offset = finder_info_offset;
    // Descriptor for Entry 9.
    out.extend_from_slice(&ENTRY_FINDER_INFO.to_be_bytes());
    out.extend_from_slice(&(next_offset as u32).to_be_bytes());
    out.extend_from_slice(&(entry9.len() as u32).to_be_bytes());
    next_offset += entry9.len();

    // Descriptors for preserved other entries.
    for entry in &doc.other_entries {
        out.extend_from_slice(&entry.id.to_be_bytes());
        out.extend_from_slice(&(next_offset as u32).to_be_bytes());
        out.extend_from_slice(&(entry.data.len() as u32).to_be_bytes());
        next_offset += entry.data.len();
    }

    // Empty Resource Fork entry (macOS expects Entry 2 to exist in AppleDouble files).
    if !has_rsrc {
        out.extend_from_slice(&ENTRY_RESOURCE_FORK.to_be_bytes());
        out.extend_from_slice(&(next_offset as u32).to_be_bytes());
        out.extend_from_slice(&0u32.to_be_bytes());
    }

    // Payload.
    out.extend_from_slice(&entry9);
    for entry in &doc.other_entries {
        out.extend_from_slice(&entry.data);
    }

    out
}

pub fn read_appledouble_tags(ad_path: &Path) -> io::Result<Vec<PhotoTag>> {
    let bytes = fs::read(ad_path)?;
    let Some(doc) = parse_appledouble(&bytes) else {
        return Ok(Vec::new());
    };
    if let Some(attr) = doc.attrs.iter().find(|a| a.name == FINDER_TAGS_ATTR) {
        return decode_finder_plist(&attr.value);
    }
    // Fallback to legacy FinderInfo colour label if no _kMDItemUserTags attribute exists.
    let label_raw = (doc.finder_info[LABEL_BYTE] & LABEL_MASK) >> 1;
    if let Some(color) = TagColor::from_raw(label_raw)
        && color != TagColor::None
        && let Some(tag) = PhotoTag::standard().into_iter().find(|t| t.color == color)
    {
        return Ok(vec![tag]);
    }
    Ok(Vec::new())
}

pub fn write_appledouble_tags(tags: &[PhotoTag], ad_path: &Path) -> io::Result<()> {
    let mut doc = if ad_path.exists() {
        fs::read(ad_path)
            .ok()
            .and_then(|b| parse_appledouble(&b))
            .unwrap_or_default()
    } else {
        ParsedAppleDouble::default()
    };

    doc.attrs.retain(|a| a.name != FINDER_TAGS_ATTR);
    if !tags.is_empty() {
        let encoded = encode_finder_plist(tags)?;
        doc.attrs.push(AppleDoubleAttr {
            name: FINDER_TAGS_ATTR.to_string(),
            value: encoded,
        });
    }

    let color = primary_color(tags);
    doc.finder_info[LABEL_BYTE] = (doc.finder_info[LABEL_BYTE] & !LABEL_MASK) | ((color as u8) << 1);

    let is_empty = doc.attrs.is_empty()
        && doc.other_entries.is_empty()
        && doc.finder_info.iter().all(|&b| b == 0);

    if is_empty {
        if ad_path.exists() {
            fs::remove_file(ad_path)?;
        }
        return Ok(());
    }

    let data = serialize_appledouble(&doc);
    let mut file = File::create(ad_path)?;
    file.write_all(&data)?;
    file.sync_all()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn appledouble_round_trip() {
        let dir = tempdir().unwrap();
        let photo = dir.path().join("DSCF1234.JPG");
        fs::write(&photo, b"fake").unwrap();
        let ad = appledouble_path(&photo).unwrap();

        let tags = vec![
            PhotoTag::new("Red", TagColor::Red),
            PhotoTag::new("keeper", TagColor::None),
        ];
        write_appledouble_tags(&tags, &ad).unwrap();
        assert!(ad.exists());

        let read_back = read_appledouble_tags(&ad).unwrap();
        assert_eq!(read_back, tags);

        // Clearing removes the sidecar when nothing else is in it.
        write_appledouble_tags(&[], &ad).unwrap();
        assert!(!ad.exists());
    }

    #[test]
    fn tag_change_matches_grey_and_gray() {
        let gray = PhotoTag::new("Gray", TagColor::Gray);
        let grey = PhotoTag::new("Grey", TagColor::Gray);
        assert!(gray.matches(&grey));

        let added = TagChange::Add(vec![gray.clone()]).applied(&[grey.clone()]);
        assert_eq!(added.len(), 1);

        let removed = TagChange::Remove(vec![gray]).applied(&[grey]);
        assert!(removed.is_empty());
    }

    #[test]
    fn xdg_tags_round_trip() {
        let tags = vec![
            PhotoTag::new("Green", TagColor::Green),
            PhotoTag::new("selects", TagColor::None),
        ];
        let encoded = encode_xdg_tags(&tags);
        assert_eq!(encoded, "Green,selects");
        let decoded = decode_xdg_tags(encoded.as_bytes());
        assert_eq!(decoded, tags);
    }
}
