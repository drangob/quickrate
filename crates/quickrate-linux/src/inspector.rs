use std::fs::File;
use std::io::Read;
use std::path::Path;

use quickrate_core::filter::PhotoMetadata;
use quickrate_core::flashpix::flashpix_jpeg;
use quickrate_core::scanner::Photo;
use quickrate_core::tags::read_tags;
use quickrate_core::xmp::{locate_in_bytes, read_rating};

use crate::decoder::{DecodedImage, decode_embedded_thumbnail, exif_orientation, jpeg_dimensions};

pub const HEAD_SIZE: usize = 128 * 1024;

#[derive(Clone)]
pub struct EmbeddedThumbnail {
    pub jpeg: Vec<u8>,
    pub orientation: u32,
    pub aspect_ratio: Option<f64>,
}

impl EmbeddedThumbnail {
    pub fn render(&self, max_pixel_size: u32) -> Option<DecodedImage> {
        decode_embedded_thumbnail(&self.jpeg, self.orientation, self.aspect_ratio, max_pixel_size)
    }
}

pub struct PhotoInspection {
    pub metadata: PhotoMetadata,
    pub thumbnail: Option<EmbeddedThumbnail>,
}

/// Reads the first 128 KB of a photo for its XMP rating, tags, and FlashPix embedded thumbnail
/// so a whole SD card can be indexed quickly without reading full-resolution images.
pub fn inspect_photo(photo: &Photo) -> PhotoInspection {
    let path = photo.display_path();
    let head = read_head(path, HEAD_SIZE);

    let rating = match locate_in_bytes(&head) {
        Ok(field) => field.value,
        Err(_) => read_rating(path).ok().flatten(),
    };

    let tags = read_tags(path).unwrap_or_default();

    let thumbnail = if photo.jpeg.is_some() {
        flashpix_jpeg(&head).map(|jpeg| {
            let orientation = exif_orientation(&head);
            let aspect_ratio = jpeg_dimensions(&head).map(|(w, h)| w as f64 / h as f64);
            EmbeddedThumbnail {
                jpeg,
                orientation,
                aspect_ratio,
            }
        })
    } else {
        None
    };

    PhotoInspection {
        metadata: PhotoMetadata { rating, tags },
        thumbnail,
    }
}

fn read_head(path: &Path, count: usize) -> Vec<u8> {
    let Ok(mut file) = File::open(path) else {
        return Vec::new();
    };
    let mut buf = vec![0u8; count];
    let mut total = 0;
    while total < count {
        match file.read(&mut buf[total..]) {
            Ok(0) | Err(_) => break,
            Ok(n) => total += n,
        }
    }
    buf.truncate(total);
    buf
}
