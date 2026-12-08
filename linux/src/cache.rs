use std::fs;
use std::path::{Path, PathBuf};

use image::codecs::jpeg::JpegEncoder;
use image::{ColorType, RgbImage};
use sha2::{Digest, Sha256};

use crate::decoder::{DecodedImage, decode_jpeg_bytes};

/// Screen-sized preview cache on local disk (`$XDG_CACHE_HOME/quickrate/previews`),
/// wiped on launch and quit so revisiting a photo doesn't re-read from the SD card.
#[derive(Clone)]
pub struct PreviewCache {
    pub directory: PathBuf,
}

impl PreviewCache {
    pub fn new(directory: PathBuf) -> Self {
        Self { directory }
    }

    pub fn default_directory() -> PathBuf {
        dirs::cache_dir()
            .unwrap_or_else(std::env::temp_dir)
            .join("quickrate")
            .join("previews")
    }

    pub fn purge(&self) {
        let _ = fs::remove_dir_all(&self.directory);
    }

    pub fn load(&self, source: &Path, max_pixel_size: u32) -> Option<DecodedImage> {
        let path = self.file_path(source, max_pixel_size);
        let bytes = fs::read(path).ok()?;
        let decoded = decode_jpeg_bytes(&bytes, None)?;
        Some(decoded.image)
    }

    pub fn store(&self, image: &DecodedImage, source: &Path, max_pixel_size: u32) {
        if fs::create_dir_all(&self.directory).is_err() {
            return;
        }
        let target = self.file_path(source, max_pixel_size);
        let tmp = target.with_extension("tmp");

        // Convert RGBA -> RGB for JPEG encoding.
        let mut rgb = Vec::with_capacity((image.width * image.height * 3) as usize);
        for chunk in image.rgba.chunks_exact(4) {
            rgb.push(chunk[0]);
            rgb.push(chunk[1]);
            rgb.push(chunk[2]);
        }
        let Some(rgb_img) = RgbImage::from_raw(image.width, image.height, rgb) else {
            return;
        };

        let mut encoded = Vec::new();
        let mut enc = JpegEncoder::new_with_quality(&mut encoded, 85);
        if enc
            .encode(
                rgb_img.as_raw(),
                image.width,
                image.height,
                ColorType::Rgb8.into(),
            )
            .is_err()
        {
            return;
        }
        if fs::write(&tmp, &encoded).is_ok() {
            if fs::rename(&tmp, &target).is_err() {
                let _ = fs::remove_file(&tmp);
            }
        }
    }

    fn file_path(&self, source: &Path, max_pixel_size: u32) -> PathBuf {
        let size = fs::metadata(source).map(|m| m.len()).unwrap_or(0);
        let key = format!("{}|{}|{}", source.display(), size, max_pixel_size);
        let digest = Sha256::digest(key.as_bytes());
        let hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
        self.directory.join(format!("{hex}.jpg"))
    }
}
