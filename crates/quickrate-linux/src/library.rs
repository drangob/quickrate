use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;

use crossbeam_channel::{Receiver, Sender, unbounded};

use quickrate_core::filter::PhotoMetadata;
use quickrate_core::scanner::{Photo, scan_folder};
use quickrate_core::tags::{TagChange, update_tags};
use quickrate_core::xmp::{RatingError, write_rating};

use crate::cache::PreviewCache;
use crate::decoder::{DecodedImage, DecodedPreview, decode_file};
use crate::inspector::{EmbeddedThumbnail, inspect_photo};

pub const PREVIEW_MAX_PIXEL_SIZE: u32 = 2560;
pub const THUMBNAIL_MAX_PIXEL_SIZE: u32 = 400;

pub enum BackendEvent {
    FolderScanned {
        generation: u64,
        root: PathBuf,
        photos: Vec<Photo>,
    },
    Inspected {
        generation: u64,
        photo_id: String,
        metadata: PhotoMetadata,
    },
    ScanProgress {
        generation: u64,
        done: usize,
        total: usize,
    },
    ScanFinished {
        generation: u64,
    },
    MetadataWritten {
        generation: u64,
        photo_id: String,
        metadata: PhotoMetadata,
    },
    Error {
        generation: u64,
        message: String,
    },
    PreviewReady {
        generation: u64,
        photo_id: String,
        preview: Option<DecodedPreview>,
    },
    FullImageReady {
        generation: u64,
        photo_id: String,
        image: DecodedImage,
    },
    ThumbnailReady {
        generation: u64,
        photo_id: String,
        image: DecodedImage,
    },
}

enum WriteJob {
    Rate {
        generation: u64,
        photos: Vec<Photo>,
        rating: i32,
        current_metadata: HashMap<String, PhotoMetadata>,
    },
    Tag {
        generation: u64,
        photos: Vec<Photo>,
        change: TagChange,
        current_metadata: HashMap<String, PhotoMetadata>,
    },
}

pub struct LibraryBackend {
    pub events: Receiver<BackendEvent>,
    event_tx: Sender<BackendEvent>,
    write_tx: Sender<WriteJob>,
    generation: Arc<AtomicU64>,
    cache: PreviewCache,
    embedded_thumbs: Arc<Mutex<HashMap<String, EmbeddedThumbnail>>>,
    in_flight_previews: Arc<Mutex<HashSet<String>>>,
    in_flight_thumbs: Arc<Mutex<HashSet<String>>>,
    preview_queue: Arc<Mutex<VecDeque<(u64, Photo)>>>,
    thumb_queue: Arc<Mutex<VecDeque<(u64, Photo)>>>,
    repaint_ctx: Arc<Mutex<Option<egui::Context>>>,
}

impl LibraryBackend {
    pub fn new() -> Self {
        let (event_tx, events) = unbounded();
        let (write_tx, write_rx) = unbounded::<WriteJob>();
        let generation = Arc::new(AtomicU64::new(0));
        let cache = PreviewCache::new(PreviewCache::default_directory());
        cache.purge();

        let embedded_thumbs: Arc<Mutex<HashMap<String, EmbeddedThumbnail>>> =
            Arc::new(Mutex::new(HashMap::new()));
        let in_flight_previews: Arc<Mutex<HashSet<String>>> =
            Arc::new(Mutex::new(HashSet::new()));
        let in_flight_thumbs: Arc<Mutex<HashSet<String>>> =
            Arc::new(Mutex::new(HashSet::new()));
        let preview_queue: Arc<Mutex<VecDeque<(u64, Photo)>>> =
            Arc::new(Mutex::new(VecDeque::new()));
        let thumb_queue: Arc<Mutex<VecDeque<(u64, Photo)>>> =
            Arc::new(Mutex::new(VecDeque::new()));
        let repaint_ctx: Arc<Mutex<Option<egui::Context>>> = Arc::new(Mutex::new(None));

        // Dedicated writer thread (serializes file writes to the SD card).
        {
            let tx = event_tx.clone();
            let gen_ref = generation.clone();
            let ctx_ref = repaint_ctx.clone();
            thread::Builder::new()
                .name("qr-writer".into())
                .spawn(move || {
                    while let Ok(job) = write_rx.recv() {
                        handle_write_job(job, &gen_ref, &tx, &ctx_ref);
                    }
                })
                .expect("spawn writer thread");
        }

        // Preview decode worker pool (2 threads).
        for i in 0..2 {
            let tx = event_tx.clone();
            let gen_ref = generation.clone();
            let cache_clone = cache.clone();
            let queue = preview_queue.clone();
            let in_flight = in_flight_previews.clone();
            let ctx_ref = repaint_ctx.clone();
            thread::Builder::new()
                .name(format!("qr-preview-{i}"))
                .spawn(move || {
                    loop {
                        let next = { queue.lock().unwrap().pop_front() };
                        let Some((job_gen, photo)) = next else {
                            thread::sleep(std::time::Duration::from_millis(12));
                            continue;
                        };
                        if gen_ref.load(Ordering::SeqCst) != job_gen {
                            in_flight.lock().unwrap().remove(&photo.id);
                            continue;
                        }
                        let preview = load_or_decode_preview(&photo, &cache_clone);
                        in_flight.lock().unwrap().remove(&photo.id);
                        if gen_ref.load(Ordering::SeqCst) == job_gen {
                            let _ = tx.send(BackendEvent::PreviewReady {
                                generation: job_gen,
                                photo_id: photo.id,
                                preview,
                            });
                            request_repaint(&ctx_ref);
                        }
                    }
                })
                .expect("spawn preview worker");
        }

        // Thumbnail decode worker pool (3 threads).
        for i in 0..3 {
            let tx = event_tx.clone();
            let gen_ref = generation.clone();
            let queue = thumb_queue.clone();
            let in_flight = in_flight_thumbs.clone();
            let embedded_ref = embedded_thumbs.clone();
            let ctx_ref = repaint_ctx.clone();
            thread::Builder::new()
                .name(format!("qr-thumb-{i}"))
                .spawn(move || {
                    loop {
                        let next = { queue.lock().unwrap().pop_front() };
                        let Some((job_gen, photo)) = next else {
                            thread::sleep(std::time::Duration::from_millis(15));
                            continue;
                        };
                        if gen_ref.load(Ordering::SeqCst) != job_gen {
                            in_flight.lock().unwrap().remove(&photo.id);
                            continue;
                        }
                        let embedded = embedded_ref.lock().unwrap().get(&photo.id).cloned();
                        let decoded = embedded
                            .and_then(|e| e.render(THUMBNAIL_MAX_PIXEL_SIZE))
                            .or_else(|| {
                                decode_file(photo.display_path(), Some(THUMBNAIL_MAX_PIXEL_SIZE))
                                    .map(|p| p.image)
                            });
                        in_flight.lock().unwrap().remove(&photo.id);
                        if let Some(image) = decoded
                            && gen_ref.load(Ordering::SeqCst) == job_gen
                        {
                            let _ = tx.send(BackendEvent::ThumbnailReady {
                                generation: job_gen,
                                photo_id: photo.id,
                                image,
                            });
                            request_repaint(&ctx_ref);
                        }
                    }
                })
                .expect("spawn thumb worker");
        }

        Self {
            events,
            event_tx,
            write_tx,
            generation,
            cache,
            embedded_thumbs,
            in_flight_previews,
            in_flight_thumbs,
            preview_queue,
            thumb_queue,
            repaint_ctx,
        }
    }

    pub fn set_repaint_ctx(&self, ctx: egui::Context) {
        *self.repaint_ctx.lock().unwrap() = Some(ctx);
    }

    pub fn current_generation(&self) -> u64 {
        self.generation.load(Ordering::SeqCst)
    }

    pub fn purge_cache(&self) {
        self.cache.purge();
    }

    pub fn open_folder(&self, root: PathBuf) -> u64 {
        let new_gen = self.generation.fetch_add(1, Ordering::SeqCst) + 1;
        self.embedded_thumbs.lock().unwrap().clear();
        self.preview_queue.lock().unwrap().clear();
        self.thumb_queue.lock().unwrap().clear();
        self.in_flight_previews.lock().unwrap().clear();
        self.in_flight_thumbs.lock().unwrap().clear();

        let tx = self.event_tx.clone();
        let gen_ref = self.generation.clone();
        let ctx_ref = self.repaint_ctx.clone();
        thread::spawn(move || {
            let photos = scan_folder(&root);
            if gen_ref.load(Ordering::SeqCst) == new_gen {
                let _ = tx.send(BackendEvent::FolderScanned {
                    generation: new_gen,
                    root,
                    photos,
                });
                request_repaint(&ctx_ref);
            }
        });
        new_gen
    }

    pub fn inspect_single(&self, photo: Photo) {
        let job_gen = self.current_generation();
        let tx = self.event_tx.clone();
        let gen_ref = self.generation.clone();
        let embedded_ref = self.embedded_thumbs.clone();
        let ctx_ref = self.repaint_ctx.clone();
        thread::spawn(move || {
            if gen_ref.load(Ordering::SeqCst) != job_gen {
                return;
            }
            let result = inspect_photo(&photo);
            if gen_ref.load(Ordering::SeqCst) != job_gen {
                return;
            }
            if let Some(thumb) = result.thumbnail {
                embedded_ref
                    .lock()
                    .unwrap()
                    .insert(photo.id.clone(), thumb);
            }
            let _ = tx.send(BackendEvent::Inspected {
                generation: job_gen,
                photo_id: photo.id,
                metadata: result.metadata,
            });
            request_repaint(&ctx_ref);
        });
    }

    pub fn scan_all(&self, photos: Vec<Photo>) {
        let job_gen = self.current_generation();
        let tx = self.event_tx.clone();
        let gen_ref = self.generation.clone();
        let embedded_ref = self.embedded_thumbs.clone();
        let ctx_ref = self.repaint_ctx.clone();
        let total = photos.len();
        thread::spawn(move || {
            for (i, photo) in photos.into_iter().enumerate() {
                if gen_ref.load(Ordering::SeqCst) != job_gen {
                    return;
                }
                let result = inspect_photo(&photo);
                if gen_ref.load(Ordering::SeqCst) != job_gen {
                    return;
                }
                if let Some(thumb) = result.thumbnail {
                    embedded_ref
                        .lock()
                        .unwrap()
                        .insert(photo.id.clone(), thumb);
                }
                let _ = tx.send(BackendEvent::Inspected {
                    generation: job_gen,
                    photo_id: photo.id,
                    metadata: result.metadata,
                });
                if (i + 1) % 8 == 0 || i + 1 == total {
                    let _ = tx.send(BackendEvent::ScanProgress {
                        generation: job_gen,
                        done: i + 1,
                        total,
                    });
                    request_repaint(&ctx_ref);
                }
            }
            if gen_ref.load(Ordering::SeqCst) == job_gen {
                let _ = tx.send(BackendEvent::ScanFinished {
                    generation: job_gen,
                });
                request_repaint(&ctx_ref);
            }
        });
    }

    pub fn prefetch_previews(&self, photos: Vec<Photo>, already_cached: &HashSet<String>) {
        let job_gen = self.current_generation();
        let mut queue = self.preview_queue.lock().unwrap();
        let mut in_flight = self.in_flight_previews.lock().unwrap();
        // Replace queued items with the new priority order so current photo decodes first.
        queue.clear();
        for photo in photos {
            if already_cached.contains(&photo.id) || in_flight.contains(&photo.id) {
                continue;
            }
            in_flight.insert(photo.id.clone());
            queue.push_back((job_gen, photo));
        }
    }

    pub fn request_full_image(&self, photo: Photo) {
        let job_gen = self.current_generation();
        let tx = self.event_tx.clone();
        let gen_ref = self.generation.clone();
        let ctx_ref = self.repaint_ctx.clone();
        thread::spawn(move || {
            if gen_ref.load(Ordering::SeqCst) != job_gen {
                return;
            }
            if let Some(decoded) = decode_file(photo.display_path(), None)
                && gen_ref.load(Ordering::SeqCst) == job_gen
            {
                let _ = tx.send(BackendEvent::FullImageReady {
                    generation: job_gen,
                    photo_id: photo.id,
                    image: decoded.image,
                });
                request_repaint(&ctx_ref);
            }
        });
    }

    pub fn request_thumbnail(&self, photo: Photo) {
        let job_gen = self.current_generation();
        let mut in_flight = self.in_flight_thumbs.lock().unwrap();
        if in_flight.contains(&photo.id) {
            return;
        }
        in_flight.insert(photo.id.clone());
        let mut queue = self.thumb_queue.lock().unwrap();
        if queue.len() > 64 {
            // Keep queue bounded to visible items.
            if let Some((_, dropped)) = queue.pop_front() {
                in_flight.remove(&dropped.id);
            }
        }
        queue.push_back((job_gen, photo));
    }

    pub fn set_rating(
        &self,
        rating: i32,
        photos: Vec<Photo>,
        current_metadata: HashMap<String, PhotoMetadata>,
    ) {
        let _ = self.write_tx.send(WriteJob::Rate {
            generation: self.current_generation(),
            photos,
            rating,
            current_metadata,
        });
    }

    pub fn change_tags(
        &self,
        change: TagChange,
        photos: Vec<Photo>,
        current_metadata: HashMap<String, PhotoMetadata>,
    ) {
        let _ = self.write_tx.send(WriteJob::Tag {
            generation: self.current_generation(),
            photos,
            change,
            current_metadata,
        });
    }
}

fn load_or_decode_preview(photo: &Photo, cache: &PreviewCache) -> Option<DecodedPreview> {
    let path = photo.display_path();
    // Try full decode once, caching screen-sized preview on disk for instant revisit.
    if let Some(cached) = cache.load(path, PREVIEW_MAX_PIXEL_SIZE) {
        // Read full dimensions quickly from header if possible, else use cached size.
        let (fw, fh) = crate::decoder::read_jpeg_bytes(path)
            .and_then(|bytes| {
                let orient = crate::decoder::exif_orientation(&bytes);
                let (w, h) = crate::decoder::jpeg_dimensions(&bytes)?;
                Some(if orient >= 5 { (h, w) } else { (w, h) })
            })
            .unwrap_or((cached.width, cached.height));
        return Some(DecodedPreview {
            image: cached,
            full_width: fw,
            full_height: fh,
        });
    }
    let decoded = decode_file(path, Some(PREVIEW_MAX_PIXEL_SIZE))?;
    cache.store(&decoded.image, path, PREVIEW_MAX_PIXEL_SIZE);
    Some(decoded)
}

fn handle_write_job(
    job: WriteJob,
    gen_ref: &Arc<AtomicU64>,
    tx: &Sender<BackendEvent>,
    ctx_ref: &Arc<Mutex<Option<egui::Context>>>,
) {
    match job {
        WriteJob::Rate {
            generation,
            photos,
            rating,
            current_metadata,
        } => {
            let mut errors = Vec::new();
            for photo in photos {
                if gen_ref.load(Ordering::SeqCst) != generation {
                    return;
                }
                let mut wrote_any = false;
                for file in photo.files() {
                    match write_rating(rating, file) {
                        Ok(()) => wrote_any = true,
                        Err(RatingError::NoRatingField) => {
                            errors.push(format!("{}: no XMP rating field", file.file_name().unwrap_or_default().to_string_lossy()));
                        }
                        Err(e) => {
                            errors.push(format!("{}: {e}", file.file_name().unwrap_or_default().to_string_lossy()));
                        }
                    }
                }
                if wrote_any {
                    let mut meta = current_metadata
                        .get(&photo.id)
                        .cloned()
                        .unwrap_or_default();
                    meta.rating = Some(rating);
                    let _ = tx.send(BackendEvent::MetadataWritten {
                        generation,
                        photo_id: photo.id,
                        metadata: meta,
                    });
                }
            }
            if !errors.is_empty() {
                let msg = if errors.len() == 1 {
                    errors.remove(0)
                } else {
                    format!("{} (and {} more)", errors[0], errors.len() - 1)
                };
                let _ = tx.send(BackendEvent::Error {
                    generation,
                    message: msg,
                });
            }
            request_repaint(ctx_ref);
        }
        WriteJob::Tag {
            generation,
            photos,
            change,
            current_metadata,
        } => {
            let mut errors = Vec::new();
            for photo in photos {
                if gen_ref.load(Ordering::SeqCst) != generation {
                    return;
                }
                let mut ok = true;
                for file in photo.files() {
                    if let Err(e) = update_tags(file, &change) {
                        ok = false;
                        errors.push(format!(
                            "{}: {e}",
                            file.file_name().unwrap_or_default().to_string_lossy()
                        ));
                    }
                }
                if ok {
                    let mut meta = current_metadata
                        .get(&photo.id)
                        .cloned()
                        .unwrap_or_default();
                    meta.tags = change.applied(&meta.tags);
                    let _ = tx.send(BackendEvent::MetadataWritten {
                        generation,
                        photo_id: photo.id,
                        metadata: meta,
                    });
                }
            }
            if !errors.is_empty() {
                let msg = if errors.len() == 1 {
                    errors.remove(0)
                } else {
                    format!("{} (and {} more)", errors[0], errors.len() - 1)
                };
                let _ = tx.send(BackendEvent::Error {
                    generation,
                    message: msg,
                });
            }
            request_repaint(ctx_ref);
        }
    }
}

fn request_repaint(ctx_ref: &Arc<Mutex<Option<egui::Context>>>) {
    if let Some(ctx) = ctx_ref.lock().unwrap().as_ref() {
        ctx.request_repaint();
    }
}
