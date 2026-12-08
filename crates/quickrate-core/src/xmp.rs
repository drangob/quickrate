use std::fmt;
use std::fs::{File, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::Path;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RatingError {
    NoRatingField,
    MultipleRatingFields,
    ReadOnlyPacket,
    UnpatchableValue,
    OutOfRange(i32),
    VerifyFailed,
    Io(String),
}

impl fmt::Display for RatingError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NoRatingField => write!(f, "no XMP rating field"),
            Self::MultipleRatingFields => write!(f, "more than one XMP rating field"),
            Self::ReadOnlyPacket => write!(f, "XMP packet is marked read-only"),
            Self::UnpatchableValue => write!(f, "existing rating isn't a single digit"),
            Self::OutOfRange(r) => write!(f, "rating {r} is outside 0–5"),
            Self::VerifyFailed => write!(f, "rating didn't read back after writing"),
            Self::Io(e) => write!(f, "{e}"),
        }
    }
}

impl std::error::Error for RatingError {}

impl From<io::Error> for RatingError {
    fn from(e: io::Error) -> Self {
        Self::Io(e.to_string())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RatingField {
    pub offset: usize,
    pub length: usize,
    pub value: Option<i32>,
    pub is_writable: bool,
}

const HEAD_SIZES: [usize; 2] = [128 * 1024, 1024 * 1024];
const PACKET_BEGIN: &[u8] = b"<?xpacket begin=";
const PACKET_END: &[u8] = b"<?xpacket end=";
const ELEMENT_OPEN: &[u8] = b"<xmp:Rating>";
const ATTRIBUTE: &[u8] = b"xmp:Rating=";

/// Reads `xmp:Rating` from the start of a JPEG or RAF file.
pub fn read_rating(path: &Path) -> Result<Option<i32>, RatingError> {
    let mut file = File::open(path)?;
    Ok(locate_in_file(&mut file)?.value)
}

/// Overwrites `xmp:Rating`'s single digit in place, leaving file size unchanged and syncing to disk.
pub fn write_rating(rating: i32, path: &Path) -> Result<(), RatingError> {
    if !(0..=5).contains(&rating) {
        return Err(RatingError::OutOfRange(rating));
    }
    let mut file = OpenOptions::new().read(true).write(true).open(path)?;
    let field = locate_in_file(&mut file)?;
    if !field.is_writable {
        return Err(RatingError::ReadOnlyPacket);
    }
    if field.length != 1 {
        return Err(RatingError::UnpatchableValue);
    }
    if field.value == Some(rating) {
        return Ok(());
    }

    let digit = [b'0' + rating as u8];
    file.seek(SeekFrom::Start(field.offset as u64))?;
    file.write_all(&digit)?;
    file.sync_all()?;

    file.seek(SeekFrom::Start(field.offset as u64))?;
    let mut verify = [0u8; 1];
    file.read_exact(&mut verify)?;
    if verify != digit {
        return Err(RatingError::VerifyFailed);
    }
    Ok(())
}

fn locate_in_file(file: &mut File) -> Result<RatingField, RatingError> {
    for &size in &HEAD_SIZES {
        file.seek(SeekFrom::Start(0))?;
        let mut buf = vec![0u8; size];
        let mut total = 0;
        while total < size {
            let n = file.read(&mut buf[total..])?;
            if n == 0 {
                break;
            }
            total += n;
        }
        buf.truncate(total);
        match locate_in_bytes(&buf) {
            Ok(field) => return Ok(field),
            Err(RatingError::NoRatingField) if buf.len() == size => continue,
            Err(e) => return Err(e),
        }
    }
    Err(RatingError::NoRatingField)
}

pub fn locate_in_bytes(bytes: &[u8]) -> Result<RatingField, RatingError> {
    let mut fields = Vec::new();
    for (range, is_writable) in packets(bytes) {
        for start in occurrences(ELEMENT_OPEN, bytes, range.clone()) {
            let value_start = start + ELEMENT_OPEN.len();
            if let Some(value_end) = first_byte(b'<', bytes, value_start, range.end) {
                fields.push(make_field(bytes, value_start..value_end, is_writable));
            }
        }
        for start in occurrences(ATTRIBUTE, bytes, range.clone()) {
            let quote_idx = start + ATTRIBUTE.len();
            if quote_idx >= range.end {
                continue;
            }
            let quote = bytes[quote_idx];
            if (quote == b'"' || quote == b'\'')
                && let Some(value_end) = first_byte(quote, bytes, quote_idx + 1, range.end)
            {
                fields.push(make_field(bytes, (quote_idx + 1)..value_end, is_writable));
            }
        }
    }
    match fields.len() {
        0 => Err(RatingError::NoRatingField),
        1 => Ok(fields.into_iter().next().unwrap()),
        _ => Err(RatingError::MultipleRatingFields),
    }
}

fn make_field(bytes: &[u8], range: std::ops::Range<usize>, is_writable: bool) -> RatingField {
    let text = String::from_utf8_lossy(&bytes[range.clone()]);
    RatingField {
        offset: range.start,
        length: range.len(),
        value: text.parse::<i32>().ok(),
        is_writable,
    }
}

fn packets(bytes: &[u8]) -> Vec<(std::ops::Range<usize>, bool)> {
    let mut result = Vec::new();
    let mut search_from = 0;
    while let Some(begin) = find_subslice(PACKET_BEGIN, bytes, search_from) {
        let Some(end) = find_subslice(PACKET_END, bytes, begin + PACKET_BEGIN.len()) else {
            break;
        };
        let mode_idx = end + PACKET_END.len() + 1;
        let writable = mode_idx < bytes.len() && bytes[mode_idx] == b'w';
        result.push((begin..end, writable));
        search_from = end + PACKET_END.len();
    }
    result
}

fn occurrences(needle: &[u8], haystack: &[u8], range: std::ops::Range<usize>) -> Vec<usize> {
    let mut found = Vec::new();
    let mut from = range.start;
    while let Some(idx) = find_subslice(needle, haystack, from) {
        if idx + needle.len() > range.end {
            break;
        }
        found.push(idx);
        from = idx + needle.len();
    }
    found
}

fn find_subslice(needle: &[u8], haystack: &[u8], start: usize) -> Option<usize> {
    if needle.is_empty() || start + needle.len() > haystack.len() {
        return None;
    }
    let first = needle[0];
    let last = haystack.len() - needle.len();
    let mut idx = start;
    while idx <= last {
        if haystack[idx] == first && &haystack[idx..idx + needle.len()] == needle {
            return Some(idx);
        }
        idx += 1;
    }
    None
}

fn first_byte(target: u8, bytes: &[u8], start: usize, end: usize) -> Option<usize> {
    let limit = end.min(bytes.len());
    (start..limit).find(|&i| bytes[i] == target)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    fn sample_xmp(body: &str, mode: char) -> Vec<u8> {
        format!(
            "prefix<?xpacket begin=\"\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?><x:xmpmeta>{body}</x:xmpmeta><?xpacket end=\"{mode}\"?>suffix"
        )
        .into_bytes()
    }

    #[test]
    fn locate_element_and_attribute() {
        let el = sample_xmp("<xmp:Rating>3</xmp:Rating>", 'w');
        let f = locate_in_bytes(&el).unwrap();
        assert_eq!(f.value, Some(3));
        assert_eq!(f.length, 1);
        assert!(f.is_writable);

        let attr = sample_xmp("<rdf:Description xmp:Rating='5'/>", 'w');
        let f2 = locate_in_bytes(&attr).unwrap();
        assert_eq!(f2.value, Some(5));
        assert!(f2.is_writable);
    }

    #[test]
    fn write_rating_in_place_preserves_size() {
        let dir = tempdir().unwrap();
        let path = dir.path().join("DSCF0001.JPG");
        let original = sample_xmp("<xmp:Rating>0</xmp:Rating>", 'w');
        std::fs::write(&path, &original).unwrap();

        write_rating(4, &path).unwrap();
        let updated = std::fs::read(&path).unwrap();
        assert_eq!(updated.len(), original.len());
        assert_eq!(read_rating(&path).unwrap(), Some(4));
    }

    #[test]
    fn rejects_read_only_and_out_of_range() {
        let dir = tempdir().unwrap();
        let path = dir.path().join("DSCF0002.JPG");
        std::fs::write(&path, sample_xmp("<xmp:Rating>1</xmp:Rating>", 'r')).unwrap();
        assert_eq!(write_rating(2, &path), Err(RatingError::ReadOnlyPacket));
        assert_eq!(write_rating(6, &path), Err(RatingError::OutOfRange(6)));
    }
}
