use std::io::Cursor;
use std::path::Path;

use image::imageops::FilterType;
use image::{RgbImage, RgbaImage};
use quickrate_core::flashpix::embedded_jpeg_in_raf;
use quickrate_core::scanner::is_raw_ext;
use zune_jpeg::JpegDecoder;
use zune_jpeg::zune_core::colorspace::ColorSpace;
use zune_jpeg::zune_core::options::DecoderOptions;

/// Decoded RGBA image ready to upload as an egui texture.
#[derive(Clone)]
pub struct DecodedImage {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

/// Decoded preview together with the photo's full oriented pixel dimensions.
#[derive(Clone)]
pub struct DecodedPreview {
    pub image: DecodedImage,
    pub full_width: u32,
    pub full_height: u32,
}

/// Reads the JPEG bytes for a photo (either directly for a JPG, or the embedded JPEG for a RAF).
pub fn read_jpeg_bytes(path: &Path) -> Option<Vec<u8>> {
    let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
    if is_raw_ext(ext) {
        embedded_jpeg_in_raf(path)
    } else {
        std::fs::read(path).ok()
    }
}

/// Reads EXIF orientation (1..=8) from JPEG bytes. Defaults to 1 if missing.
pub fn exif_orientation(jpeg_bytes: &[u8]) -> u32 {
    let mut cursor = Cursor::new(jpeg_bytes);
    let Ok(exif) = exif::Reader::new().read_from_container(&mut cursor) else {
        return 1;
    };
    exif.get_field(exif::Tag::Orientation, exif::In::PRIMARY)
        .and_then(|f| f.value.get_uint(0))
        .filter(|&v| (1..=8).contains(&v))
        .unwrap_or(1)
}

/// Reads the stored (pre-orientation) width and height from a JPEG header without decoding pixels.
pub fn jpeg_dimensions(jpeg_bytes: &[u8]) -> Option<(u32, u32)> {
    let mut dec = JpegDecoder::new(jpeg_bytes);
    dec.decode_headers().ok()?;
    let (w, h) = dec.dimensions()?;
    Some((w as u32, h as u32))
}

/// Decodes a JPEG (or RAF embedded JPEG) upright, capped at `max_pixel_size` on the long edge,
/// and also returns the full oriented pixel dimensions.
pub fn decode_file(path: &Path, max_pixel_size: Option<u32>) -> Option<DecodedPreview> {
    let bytes = read_jpeg_bytes(path)?;
    decode_jpeg_bytes(&bytes, max_pixel_size)
}

/// Decodes raw JPEG bytes upright, optionally downscaling so the long edge is <= `max_pixel_size`.
pub fn decode_jpeg_bytes(bytes: &[u8], max_pixel_size: Option<u32>) -> Option<DecodedPreview> {
    let orientation = exif_orientation(bytes);
    let opts = DecoderOptions::default().jpeg_set_out_colorspace(ColorSpace::RGB);
    let mut decoder = JpegDecoder::new_with_options(bytes, opts);
    let pixels = decoder.decode().ok()?;
    let (raw_w, raw_h) = decoder.dimensions()?;
    let raw_w = raw_w as u32;
    let raw_h = raw_h as u32;

    let (full_w, full_h) = if orientation >= 5 {
        (raw_h, raw_w)
    } else {
        (raw_w, raw_h)
    };

    let mut rgb = RgbImage::from_raw(raw_w, raw_h, pixels)?;

    // Downscale BEFORE orientation transform when possible (faster on 40MP Fuji JPEGs).
    if let Some(max_side) = max_pixel_size {
        let long = raw_w.max(raw_h);
        if long > max_side {
            let scale = max_side as f64 / long as f64;
            let nw = ((raw_w as f64 * scale).round() as u32).max(1);
            let nh = ((raw_h as f64 * scale).round() as u32).max(1);
            rgb = image::imageops::resize(&rgb, nw, nh, FilterType::Triangle);
        }
    }

    let oriented = apply_orientation_rgb(rgb, orientation);
    let rgba_img: RgbaImage = image::DynamicImage::ImageRgb8(oriented).to_rgba8();
    let (w, h) = rgba_img.dimensions();
    Some(DecodedPreview {
        image: DecodedImage {
            width: w,
            height: h,
            rgba: rgba_img.into_raw(),
        },
        full_width: full_w,
        full_height: full_h,
    })
}

/// Decodes a FlashPix embedded thumbnail, crops to the main image's aspect ratio (removing Fuji's
/// 4:3 letterboxing on 3:2/16:9 photos), applies EXIF orientation, and caps at `max_pixel_size`.
pub fn decode_embedded_thumbnail(
    jpeg_bytes: &[u8],
    orientation: u32,
    aspect_ratio: Option<f64>,
    max_pixel_size: u32,
) -> Option<DecodedImage> {
    let opts = DecoderOptions::default().jpeg_set_out_colorspace(ColorSpace::RGB);
    let mut decoder = JpegDecoder::new_with_options(jpeg_bytes, opts);
    let pixels = decoder.decode().ok()?;
    let (w, h) = decoder.dimensions()?;
    let mut rgb = RgbImage::from_raw(w as u32, h as u32, pixels)?;

    if let Some(ratio) = aspect_ratio {
        rgb = crop_to_aspect(rgb, ratio);
    }

    let long = rgb.width().max(rgb.height());
    if long > max_pixel_size {
        let scale = max_pixel_size as f64 / long as f64;
        let nw = ((rgb.width() as f64 * scale).round() as u32).max(1);
        let nh = ((rgb.height() as f64 * scale).round() as u32).max(1);
        rgb = image::imageops::resize(&rgb, nw, nh, FilterType::Triangle);
    }

    let oriented = apply_orientation_rgb(rgb, orientation);
    let rgba_img: RgbaImage = image::DynamicImage::ImageRgb8(oriented).to_rgba8();
    let (ow, oh) = rgba_img.dimensions();
    Some(DecodedImage {
        width: ow,
        height: oh,
        rgba: rgba_img.into_raw(),
    })
}

fn crop_to_aspect(img: RgbImage, ratio: f64) -> RgbImage {
    let (w, h) = img.dimensions();
    let current = w as f64 / h as f64;
    if ratio <= 0.0 || (current - ratio).abs() <= 0.01 {
        return img;
    }
    let (x, y, cw, ch) = if current < ratio {
        let new_h = (w as f64 / ratio).round().clamp(1.0, h as f64) as u32;
        (0, (h - new_h) / 2, w, new_h)
    } else {
        let new_w = (h as f64 * ratio).round().clamp(1.0, w as f64) as u32;
        ((w - new_w) / 2, 0, new_w, h)
    };
    image::imageops::crop_imm(&img, x, y, cw, ch).to_image()
}

fn apply_orientation_rgb(img: RgbImage, orientation: u32) -> RgbImage {
    match orientation {
        2 => image::imageops::flip_horizontal(&img),
        3 => image::imageops::rotate180(&img),
        4 => image::imageops::flip_vertical(&img),
        5 => image::imageops::flip_horizontal(&image::imageops::rotate90(&img)),
        6 => image::imageops::rotate90(&img),
        7 => image::imageops::flip_horizontal(&image::imageops::rotate270(&img)),
        8 => image::imageops::rotate270(&img),
        _ => img,
    }
}
