use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

/// Extracts the embedded JPEG from a Fujifilm RAF file.
/// Header magic is `FUJIFILMCCD-RAW`; big-endian u32 offset at bytes 84..88, length at 88..92.
pub fn embedded_jpeg_in_raf(path: &Path) -> Option<Vec<u8>> {
    let mut file = File::open(path).ok()?;
    let mut header = [0u8; 92];
    file.read_exact(&mut header).ok()?;
    if !header.starts_with(b"FUJIFILMCCD-RAW") {
        return None;
    }
    let offset = u32::from_be_bytes(header[84..88].try_into().ok()?) as u64;
    let length = u32::from_be_bytes(header[88..92].try_into().ok()?) as usize;
    if length == 0 || length > 100 * 1024 * 1024 {
        return None;
    }
    file.seek(SeekFrom::Start(offset)).ok()?;
    let mut buf = vec![0u8; length];
    file.read_exact(&mut buf).ok()?;
    Some(buf)
}

/// Extracts the 640×480 FlashPix preview stored by Fujifilm cameras across APP2 `FPXR\0` segments.
pub fn flashpix_jpeg(head: &[u8]) -> Option<Vec<u8>> {
    const FPXR: &[u8] = b"FPXR\0";
    const STREAM_DATA_TYPE: u8 = 2;
    const STREAM_HEADER_LEN: usize = 13;

    if head.len() <= 4 || head[0] != 0xFF || head[1] != 0xD8 {
        return None;
    }
    let mut stream = Vec::new();
    let mut idx = 2;
    while idx + 4 <= head.len() && head[idx] == 0xFF {
        let marker = head[idx + 1];
        if marker == 0xDA || marker == 0xD9 {
            break;
        }
        let len = ((head[idx + 2] as usize) << 8) | (head[idx + 3] as usize);
        if len < 2 || idx + 2 + len > head.len() {
            break;
        }
        let seg = &head[idx + 4..idx + 2 + len];
        if marker == 0xE2
            && seg.len() > STREAM_HEADER_LEN
            && seg.starts_with(FPXR)
            && seg[6] == STREAM_DATA_TYPE
        {
            stream.extend_from_slice(&seg[STREAM_HEADER_LEN..]);
        }
        idx += 2 + len;
    }

    let start = stream.windows(3).position(|w| w == [0xFF, 0xD8, 0xFF])?;
    let end = stream.windows(2).rposition(|w| w == [0xFF, 0xD9])?;
    if end <= start {
        return None;
    }
    Some(stream[start..=end + 1].to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_flashpix_preview_from_app2_segments() {
        let embedded = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x02, 0xFF, 0xD9];
        let mut head = vec![0xFF, 0xD8];
        let mut payload = Vec::new();
        payload.extend_from_slice(b"FPXR\0");
        payload.push(0);
        payload.push(2);
        payload.extend_from_slice(&[0u8; 6]);
        payload.extend_from_slice(&embedded);
        let seg_len = (payload.len() + 2) as u16;
        head.push(0xFF);
        head.push(0xE2);
        head.extend_from_slice(&seg_len.to_be_bytes());
        head.extend_from_slice(&payload);
        head.extend_from_slice(&[0xFF, 0xD9]);

        assert_eq!(flashpix_jpeg(&head), Some(embedded.to_vec()));
    }
}
