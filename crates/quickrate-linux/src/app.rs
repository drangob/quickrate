use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::process::Command as ProcessCommand;
use std::time::{Duration, Instant};

use egui::{
    Align, Color32, ColorImage, CornerRadius, FontId, Key, Layout, Modifiers, Pos2, Rect,
    RichText, Sense, Stroke, StrokeKind, TextureHandle, TextureOptions, Ui, Vec2,
};

use quickrate_core::commands::{self, Command, CommandError};
use quickrate_core::filter::{KindFilter, PhotoFilter, PhotoMetadata, RatingFilter, TagMatch};
use quickrate_core::scanner::{Photo, mounted_cards};
use quickrate_core::tags::{PhotoTag, TagChange, TagColor};

use crate::decoder::DecodedImage;
use crate::library::{BackendEvent, LibraryBackend};

const MAX_IN_MEMORY_PREVIEWS: usize = 24;
const MAX_IN_MEMORY_THUMBS: usize = 300;
const EMPTY_MESSAGE: &str =
    "Insert a camera card, press Ctrl+O to open a folder, or drop a folder here.";

#[derive(Clone, Copy, PartialEq, Eq)]
enum ViewMode {
    Viewer,
    Browser,
}

struct CachedPreview {
    texture: TextureHandle,
    full_size: Vec2,
    preview_size: Vec2,
}

struct FlashMessage {
    text: String,
    is_error: bool,
    expires_at: Instant,
}

pub struct QuickRateApp {
    backend: LibraryBackend,
    generation: u64,
    mode: ViewMode,

    // Library state
    root: Option<PathBuf>,
    photos: Vec<Photo>,
    newest_first: Vec<Photo>,
    metadata: HashMap<String, PhotoMetadata>,
    inspected: HashSet<String>,
    loading_message: Option<String>,
    scan_progress: Option<(usize, usize)>,
    scan_started: bool,

    // Viewer state
    sequence: Vec<Photo>,
    active_filter: Option<PhotoFilter>,
    index: usize,
    direction: isize,
    displayed_id: Option<String>,
    displayed_full_size: Option<Vec2>,
    zoom_fitted: bool,
    zoom_scale: f32, // logical pixels per full-res image pixel
    pan_offset: Vec2,
    reset_zoom_on_next: bool,
    fullscreen: bool,

    // Texture caches
    previews: HashMap<String, CachedPreview>,
    preview_lru: VecDeque<String>,
    full_image: Option<(String, TextureHandle)>,
    full_image_requested: Option<String>,
    thumbnails: HashMap<String, TextureHandle>,
    thumb_lru: VecDeque<String>,

    // Command bar
    cmd_open: bool,
    cmd_text: String,
    cmd_query: String,
    cmd_selected: usize,
    cmd_error: Option<String>,
    cmd_focus_requested: bool,
    cmd_move_cursor_end: bool,

    // Browser state
    browser_filter: PhotoFilter,
    browser_star_value: i32,
    browser_matches: Vec<Photo>,
    browser_selected: HashSet<String>,
    browser_anchor: Option<usize>,
    thumb_size: f32,
    focus_search_requested: bool,
    last_refilter: Instant,
    refilter_dirty: bool,

    // HUD flash
    flash: Option<FlashMessage>,

    // SD card hot-plug polling (parity with macOS NSWorkspace mount/unmount notifications)
    last_card_poll: Instant,
}

impl QuickRateApp {
    pub fn new(cc: &eframe::CreationContext<'_>, initial_folder: Option<PathBuf>) -> Self {
        let mut visuals = egui::Visuals::dark();
        visuals.panel_fill = Color32::from_rgb(18, 18, 20);
        visuals.window_fill = Color32::from_rgb(24, 24, 28);
        cc.egui_ctx.set_visuals(visuals);

        let backend = LibraryBackend::new();
        backend.set_repaint_ctx(cc.egui_ctx.clone());

        let mut app = Self {
            backend,
            generation: 0,
            mode: ViewMode::Viewer,
            root: None,
            photos: Vec::new(),
            newest_first: Vec::new(),
            metadata: HashMap::new(),
            inspected: HashSet::new(),
            loading_message: Some(EMPTY_MESSAGE.to_string()),
            scan_progress: None,
            scan_started: false,
            sequence: Vec::new(),
            active_filter: None,
            index: 0,
            direction: 1,
            displayed_id: None,
            displayed_full_size: None,
            zoom_fitted: true,
            zoom_scale: 1.0,
            pan_offset: Vec2::ZERO,
            reset_zoom_on_next: true,
            fullscreen: false,
            previews: HashMap::new(),
            preview_lru: VecDeque::new(),
            full_image: None,
            full_image_requested: None,
            thumbnails: HashMap::new(),
            thumb_lru: VecDeque::new(),
            cmd_open: false,
            cmd_text: String::new(),
            cmd_query: String::new(),
            cmd_selected: 0,
            cmd_error: None,
            cmd_focus_requested: false,
            cmd_move_cursor_end: false,
            browser_filter: PhotoFilter::default(),
            browser_star_value: 3,
            browser_matches: Vec::new(),
            browser_selected: HashSet::new(),
            browser_anchor: None,
            thumb_size: 170.0,
            focus_search_requested: false,
            last_refilter: Instant::now(),
            refilter_dirty: false,
            flash: None,
            last_card_poll: Instant::now(),
        };

        if let Some(folder) = initial_folder {
            app.open_folder(folder);
        } else if let Some(card) = mounted_cards().into_iter().next() {
            app.open_folder(card);
        }

        app
    }

    fn open_folder(&mut self, root: PathBuf) {
        self.root = Some(root.clone());
        self.photos.clear();
        self.newest_first.clear();
        self.sequence.clear();
        self.browser_matches.clear();
        self.browser_selected.clear();
        self.metadata.clear();
        self.inspected.clear();
        self.previews.clear();
        self.preview_lru.clear();
        self.full_image = None;
        self.full_image_requested = None;
        self.thumbnails.clear();
        self.thumb_lru.clear();
        self.active_filter = None;
        self.index = 0;
        self.displayed_id = None;
        self.displayed_full_size = None;
        self.reset_zoom_on_next = true;
        self.scan_progress = None;
        self.scan_started = false;
        self.flash = None;
        self.loading_message = Some(format!(
            "Scanning {}…",
            root.file_name()
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_else(|| root.display().to_string())
        ));
        self.generation = self.backend.open_folder(root);
    }

    fn close_folder(&mut self, message: String, ctx: &egui::Context) {
        self.root = None;
        self.photos.clear();
        self.newest_first.clear();
        self.sequence.clear();
        self.browser_matches.clear();
        self.browser_selected.clear();
        self.metadata.clear();
        self.inspected.clear();
        self.previews.clear();
        self.preview_lru.clear();
        self.full_image = None;
        self.full_image_requested = None;
        self.thumbnails.clear();
        self.thumb_lru.clear();
        self.active_filter = None;
        self.index = 0;
        self.displayed_id = None;
        self.displayed_full_size = None;
        self.reset_zoom_on_next = true;
        self.scan_progress = None;
        self.scan_started = false;
        self.cmd_open = false;
        self.flash = None;
        self.loading_message = Some(message);
        self.backend.purge_cache();
        ctx.send_viewport_cmd(egui::ViewportCommand::Title("QuickRate".to_string()));
    }

    fn poll_mounted_cards(&mut self, ctx: &egui::Context) {
        const POLL_INTERVAL: Duration = Duration::from_secs(2);
        let elapsed = self.last_card_poll.elapsed();
        if elapsed < POLL_INTERVAL {
            ctx.request_repaint_after(POLL_INTERVAL - elapsed);
            return;
        }
        self.last_card_poll = Instant::now();
        ctx.request_repaint_after(POLL_INTERVAL);

        if let Some(root) = &self.root {
            if !root.exists() {
                let name = root
                    .file_name()
                    .map(|s| s.to_string_lossy().into_owned())
                    .unwrap_or_else(|| root.display().to_string());
                self.close_folder(
                    format!("{name} was ejected. Insert a card, or press Ctrl+O to open a folder."),
                    ctx,
                );
            }
        } else if let Some(card) = mounted_cards().into_iter().next() {
            self.open_folder(card);
        }
    }

    fn pick_folder(&mut self) {
        if let Some(folder) = rfd::FileDialog::new().pick_folder() {
            self.open_folder(folder);
        }
    }

    fn current_photo(&self) -> Option<&Photo> {
        self.sequence.get(self.index)
    }

    fn flash(&mut self, text: impl Into<String>, is_error: bool) {
        let secs = if is_error { 5 } else { 2 };
        self.flash = Some(FlashMessage {
            text: text.into(),
            is_error,
            expires_at: Instant::now() + Duration::from_secs(secs),
        });
    }

    fn drain_events(&mut self, ctx: &egui::Context) {
        while let Ok(event) = self.backend.events.try_recv() {
            match event {
                BackendEvent::FolderScanned {
                    generation,
                    root,
                    photos,
                } => {
                    if generation != self.generation {
                        continue;
                    }
                    self.root = Some(root.clone());
                    self.photos = photos;
                    self.newest_first = self.photos.clone();
                    self.newest_first.sort_by(|a, b| {
                        b.date
                            .cmp(&a.date)
                            .then_with(|| natord::compare_ignore_case(&b.id, &a.id))
                    });
                    self.sequence = self.photos.clone();
                    self.index = 0;
                    if self.photos.is_empty() {
                        self.loading_message = Some(format!(
                            "No JPEG or RAF photos found in {}.",
                            root.display()
                        ));
                    } else {
                        self.loading_message = None;
                        self.show_current();
                        self.refilter_browser();
                        if self.mode == ViewMode::Browser {
                            self.ensure_scan_started();
                        }
                    }
                    let title = root
                        .file_name()
                        .map(|s| format!("QuickRate — {}", s.to_string_lossy()))
                        .unwrap_or_else(|| "QuickRate".to_string());
                    ctx.send_viewport_cmd(egui::ViewportCommand::Title(title));
                }
                BackendEvent::Inspected {
                    generation,
                    photo_id,
                    metadata,
                } => {
                    if generation != self.generation {
                        continue;
                    }
                    self.inspected.insert(photo_id.clone());
                    self.metadata.entry(photo_id).or_insert(metadata);
                    self.refilter_dirty = true;
                }
                BackendEvent::ScanProgress {
                    generation,
                    done,
                    total,
                } => {
                    if generation != self.generation {
                        continue;
                    }
                    self.scan_progress = Some((done, total));
                }
                BackendEvent::ScanFinished { generation } => {
                    if generation != self.generation {
                        continue;
                    }
                    self.scan_progress = None;
                    self.refilter_browser();
                }
                BackendEvent::MetadataWritten {
                    generation,
                    photo_id,
                    metadata,
                } => {
                    if generation != self.generation {
                        continue;
                    }
                    self.inspected.insert(photo_id.clone());
                    self.metadata.insert(photo_id, metadata);
                    self.refilter_dirty = true;
                }
                BackendEvent::Error {
                    generation,
                    message,
                } => {
                    if generation != self.generation {
                        continue;
                    }
                    self.flash(message, true);
                }
                BackendEvent::PreviewReady {
                    generation,
                    photo_id,
                    preview,
                } => {
                    if generation != self.generation {
                        continue;
                    }
                    if let Some(decoded) = preview {
                        let preview_size =
                            Vec2::new(decoded.image.width as f32, decoded.image.height as f32);
                        let full_size =
                            Vec2::new(decoded.full_width as f32, decoded.full_height as f32);
                        let tex = upload_texture(ctx, &format!("preview:{photo_id}"), &decoded.image);
                        self.insert_preview(
                            photo_id.clone(),
                            CachedPreview {
                                texture: tex,
                                full_size,
                                preview_size,
                            },
                        );
                        if self.current_photo().is_some_and(|p| p.id == photo_id) {
                            self.on_current_preview_ready(full_size);
                        }
                    } else if self.current_photo().is_some_and(|p| p.id == photo_id) {
                        let fname = self
                            .current_photo()
                            .unwrap()
                            .display_path()
                            .file_name()
                            .unwrap_or_default()
                            .to_string_lossy()
                            .into_owned();
                        self.flash(format!("Couldn't read {fname}"), true);
                    }
                }
                BackendEvent::FullImageReady {
                    generation,
                    photo_id,
                    image,
                } => {
                    if generation != self.generation {
                        continue;
                    }
                    if self.current_photo().is_some_and(|p| p.id == photo_id) {
                        let tex = upload_texture(ctx, &format!("full:{photo_id}"), &image);
                        self.full_image = Some((photo_id, tex));
                    }
                }
                BackendEvent::ThumbnailReady {
                    generation,
                    photo_id,
                    image,
                } => {
                    if generation != self.generation {
                        continue;
                    }
                    let tex = upload_texture(ctx, &format!("thumb:{photo_id}"), &image);
                    self.insert_thumbnail(photo_id, tex);
                }
            }
        }

        // Batch browser refiltering during card scan so the grid stays smooth.
        if self.refilter_dirty && self.last_refilter.elapsed() >= Duration::from_millis(300) {
            self.refilter_browser();
        }
    }

    fn insert_preview(&mut self, id: String, preview: CachedPreview) {
        self.previews.insert(id.clone(), preview);
        self.preview_lru.retain(|k| k != &id);
        self.preview_lru.push_back(id);
        while self.preview_lru.len() > MAX_IN_MEMORY_PREVIEWS {
            if let Some(oldest) = self.preview_lru.pop_front()
                && self.current_photo().is_none_or(|p| p.id != oldest)
            {
                self.previews.remove(&oldest);
            }
        }
    }

    fn insert_thumbnail(&mut self, id: String, tex: TextureHandle) {
        self.thumbnails.insert(id.clone(), tex);
        self.thumb_lru.retain(|k| k != &id);
        self.thumb_lru.push_back(id);
        while self.thumb_lru.len() > MAX_IN_MEMORY_THUMBS {
            if let Some(oldest) = self.thumb_lru.pop_front() {
                self.thumbnails.remove(&oldest);
            }
        }
    }

    fn show_current(&mut self) {
        let Some(photo) = self.current_photo().cloned() else {
            return;
        };
        if self.full_image.as_ref().is_some_and(|(id, _)| id != &photo.id) {
            self.full_image = None;
            self.full_image_requested = None;
        }
        if !self.inspected.contains(&photo.id) {
            self.backend.inspect_single(photo.clone());
        }
        let next_idx = self.wrapped(self.index as isize + self.direction);
        if let Some(next_photo) = self.sequence.get(next_idx).cloned()
            && !self.inspected.contains(&next_photo.id)
        {
            self.backend.inspect_single(next_photo);
        }

        let order = self.prefetch_order();
        let cached: HashSet<String> = self.previews.keys().cloned().collect();
        self.backend.prefetch_previews(order, &cached);

        if let Some(preview) = self.previews.get(&photo.id) {
            let full_size = preview.full_size;
            self.on_current_preview_ready(full_size);
        } else {
            self.displayed_id = None;
        }
    }

    fn on_current_preview_ready(&mut self, full_size: Vec2) {
        let Some(photo_id) = self.current_photo().map(|p| p.id.clone()) else {
            return;
        };
        let same_size = self.displayed_full_size == Some(full_size);
        let keep_zoom = !self.reset_zoom_on_next && same_size && !self.zoom_fitted;
        self.reset_zoom_on_next = false;
        self.displayed_id = Some(photo_id);
        self.displayed_full_size = Some(full_size);
        if !keep_zoom {
            self.zoom_fitted = true;
            self.pan_offset = Vec2::ZERO;
        }
    }

    fn wrapped(&self, pos: isize) -> usize {
        let len = self.sequence.len() as isize;
        if len == 0 {
            return 0;
        }
        ((pos % len + len) % len) as usize
    }

    fn prefetch_order(&self) -> Vec<Photo> {
        let d = self.direction;
        let mut seen = HashSet::new();
        let mut out = Vec::new();
        for step in [0, d, 2 * d, 3 * d, -d, 4 * d, -2 * d] {
            let idx = self.wrapped(self.index as isize + step);
            if seen.insert(idx)
                && let Some(p) = self.sequence.get(idx)
            {
                out.push(p.clone());
            }
        }
        out
    }

    fn move_by(&mut self, delta: isize) {
        if self.sequence.len() <= 1 {
            return;
        }
        self.direction = if delta > 0 { 1 } else { -1 };
        let target = self.wrapped(self.index as isize + delta);
        if delta > 0 && target < self.index {
            self.flash("Back to the first photo", false);
        } else if delta < 0 && target > self.index {
            self.flash("Round to the last photo", false);
        }
        self.index = target;
        self.show_current();
    }

    fn jump_to(&mut self, target: usize) {
        if target < self.sequence.len() && target != self.index {
            self.direction = if target > self.index { 1 } else { -1 };
            self.index = target;
            self.show_current();
        }
    }

    fn show_all_photos(&mut self) {
        if self.active_filter.is_none() {
            return;
        }
        let current_id = self.current_photo().map(|p| p.id.clone());
        self.active_filter = None;
        self.sequence = self.photos.clone();
        self.index = current_id
            .and_then(|id| self.sequence.iter().position(|p| p.id == id))
            .unwrap_or(0);
        self.flash(format!("Showing all {} photos", self.sequence.len()), false);
        self.show_current();
    }

    fn open_browser(&mut self, filter: Option<PhotoFilter>) {
        self.mode = ViewMode::Browser;
        self.cmd_open = false;
        if let Some(f) = filter {
            self.browser_filter = f;
            match self.browser_filter.rating {
                RatingFilter::AtLeast(v) | RatingFilter::Exactly(v) | RatingFilter::AtMost(v) => {
                    self.browser_star_value = v;
                }
                _ => {}
            }
        }
        self.ensure_scan_started();
        self.refilter_browser();
    }

    fn ensure_scan_started(&mut self) {
        if self.scan_started || self.photos.is_empty() {
            return;
        }
        self.scan_started = true;
        let uninspected: Vec<Photo> = self
            .newest_first
            .iter()
            .filter(|p| !self.inspected.contains(&p.id))
            .cloned()
            .collect();
        if !uninspected.is_empty() {
            self.scan_progress = Some((0, uninspected.len()));
            self.backend.scan_all(uninspected);
        }
    }

    fn refilter_browser(&mut self) {
        self.refilter_dirty = false;
        self.last_refilter = Instant::now();
        self.browser_matches = self
            .newest_first
            .iter()
            .filter(|p| self.browser_filter.matches(p, self.metadata.get(&p.id)))
            .cloned()
            .collect();
        let valid_ids: HashSet<&str> = self.browser_matches.iter().map(|p| p.id.as_str()).collect();
        self.browser_selected
            .retain(|id| valid_ids.contains(id.as_str()));
    }

    fn open_from_browser(&mut self, match_index: usize) {
        let Some(photo) = self.browser_matches.get(match_index).cloned() else {
            return;
        };
        if self.browser_filter.is_empty() {
            self.active_filter = None;
            self.sequence = self.photos.clone();
            self.index = self
                .sequence
                .iter()
                .position(|p| p.id == photo.id)
                .unwrap_or(0);
        } else {
            self.active_filter = Some(self.browser_filter.clone());
            self.sequence = self.browser_matches.clone();
            self.index = match_index;
            self.flash(
                format!(
                    "Showing {} photos: {}. Esc shows all.",
                    self.sequence.len(),
                    self.browser_filter.summary()
                ),
                false,
            );
        }
        self.mode = ViewMode::Viewer;
        self.show_current();
    }

    fn rate_photos(&mut self, rating: i32, targets: Vec<Photo>) {
        if targets.is_empty() {
            return;
        }
        // Optimistic UI update.
        let mut snapshot = HashMap::new();
        for p in &targets {
            let meta = self.metadata.entry(p.id.clone()).or_default();
            snapshot.insert(p.id.clone(), meta.clone());
            meta.rating = Some(rating);
        }
        self.refilter_dirty = true;
        self.backend.set_rating(rating, targets, snapshot);
    }

    fn change_tags_for(&mut self, change: TagChange, targets: Vec<Photo>) {
        if targets.is_empty() {
            return;
        }
        let mut snapshot = HashMap::new();
        for p in &targets {
            let meta = self.metadata.entry(p.id.clone()).or_default();
            snapshot.insert(p.id.clone(), meta.clone());
            meta.tags = change.applied(&meta.tags);
        }
        self.refilter_dirty = true;
        self.backend.change_tags(change, targets, snapshot);
    }

    fn toggle_standard_tag(&mut self, index: usize, targets: Vec<Photo>) {
        let standard = PhotoTag::standard();
        let Some(tag) = standard.get(index).cloned() else {
            return;
        };
        if targets.is_empty() {
            return;
        }
        let all_have = targets.iter().all(|p| {
            self.metadata
                .get(&p.id)
                .is_some_and(|m| m.tags.iter().any(|t| t.matches(&tag)))
        });
        let change = if all_have {
            TagChange::Remove(vec![tag])
        } else {
            TagChange::Add(vec![tag])
        };
        self.change_tags_for(change, targets);
    }

    fn custom_tags(&self) -> Vec<PhotoTag> {
        let mut seen = HashSet::new();
        let mut out = Vec::new();
        for meta in self.metadata.values() {
            for tag in &meta.tags {
                if tag.color == TagColor::None {
                    let key = tag.name.to_lowercase();
                    if seen.insert(key) {
                        out.push(tag.clone());
                    }
                }
            }
        }
        out.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
        out
    }

    fn run_command(&mut self, text: &str) -> Option<String> {
        let cmd = match commands::parse_command(text) {
            Ok(c) => c,
            Err(e) => return Some(e.message()),
        };
        if let Command::Browse(filter) = cmd {
            self.open_browser(filter);
            return None;
        }
        if let Command::Open(path) = cmd {
            if let Some(raw_path) = path {
                let expanded = expand_tilde(&raw_path);
                if !expanded.is_dir() {
                    return Some(format!("Folder not found: {}", expanded.display()));
                }
                self.open_folder(expanded);
            } else {
                self.pick_folder();
            }
            return None;
        }
        let Some(photo) = self.current_photo().cloned() else {
            return Some("No photos are open.".to_string());
        };
        match cmd {
            Command::Rate(rating) => self.rate_photos(rating, vec![photo]),
            Command::Tag(change) => self.change_tags_for(change, vec![photo]),
            Command::GoTo(target) => match target.index_in(&self.sequence) {
                Some(idx) => self.jump_to(idx),
                None => {
                    return Some(match target {
                        commands::PhotoTarget::Number(n) => {
                            format!("There's no photo {n}. There are {} here.", self.sequence.len())
                        }
                        commands::PhotoTarget::Name(name) => format!(
                            "No photo matches “{name}”{}.",
                            if self.active_filter.is_some() {
                                " in this filtered set"
                            } else {
                                ""
                            }
                        ),
                    });
                }
            },
            Command::Browse(_) | Command::Open(_) => {}
        }
        None
    }

    fn handle_global_shortcuts(&mut self, ctx: &egui::Context) {
        // Drag-and-drop folder onto window.
        let dropped: Vec<PathBuf> = ctx.input(|i| {
            i.raw
                .dropped_files
                .iter()
                .filter_map(|f| f.path.clone())
                .collect()
        });
        if let Some(first) = dropped.into_iter().next() {
            let folder = if first.is_dir() {
                first
            } else {
                first.parent().map(PathBuf::from).unwrap_or(first)
            };
            self.open_folder(folder);
        }

        let want_kb = ctx.wants_keyboard_input();

        ctx.input(|i| {
            // Ctrl+O: Open folder
            if i.modifiers.command && i.key_pressed(Key::O) {
                // Handled outside closure
            }
        });

        let open_dialog = ctx.input(|i| i.modifiers.command && i.key_pressed(Key::O));
        if open_dialog {
            self.pick_folder();
            return;
        }

        let toggle_browse = ctx.input(|i| i.modifiers.command && i.key_pressed(Key::B));
        if toggle_browse {
            if self.mode == ViewMode::Viewer {
                self.open_browser(None);
            } else {
                self.mode = ViewMode::Viewer;
            }
            return;
        }

        let toggle_fullscreen = ctx.input(|i| i.key_pressed(Key::F11));
        if toggle_fullscreen {
            self.fullscreen = !self.fullscreen;
            ctx.send_viewport_cmd(egui::ViewportCommand::Fullscreen(self.fullscreen));
            return;
        }

        let open_cmd = ctx.input(|i| i.modifiers.command && i.key_pressed(Key::K));
        if open_cmd {
            self.mode = ViewMode::Viewer;
            self.cmd_open = true;
            self.cmd_text.clear();
            self.cmd_query.clear();
            self.cmd_selected = 0;
            self.cmd_error = None;
            self.cmd_focus_requested = true;
            return;
        }

        let open_goto = ctx.input(|i| i.modifiers.command && i.key_pressed(Key::L));
        if open_goto {
            self.mode = ViewMode::Viewer;
            self.cmd_open = true;
            self.cmd_text = "go to ".to_string();
            self.cmd_query = "go to ".to_string();
            self.cmd_selected = 0;
            self.cmd_error = None;
            self.cmd_focus_requested = true;
            self.cmd_move_cursor_end = true;
            return;
        }

        if self.cmd_open {
            return;
        }

        // Tag shortcuts: Alt+1..Alt+7 toggle colour tags, Alt+0 clears all tags.
        let alt_digit = ctx.input(|i| {
            if i.modifiers.alt && !i.modifiers.command {
                digit_pressed(i)
            } else {
                None
            }
        });
        if let Some(d) = alt_digit {
            let targets = self.active_targets();
            if d == 0 {
                self.change_tags_for(TagChange::Clear, targets);
            } else if (1..=7).contains(&d) {
                self.toggle_standard_tag((d - 1) as usize, targets);
            }
            return;
        }

        match self.mode {
            ViewMode::Viewer => self.handle_viewer_keys(ctx, want_kb),
            ViewMode::Browser => self.handle_browser_keys(ctx, want_kb),
        }
    }

    fn active_targets(&self) -> Vec<Photo> {
        match self.mode {
            ViewMode::Viewer => self.current_photo().cloned().into_iter().collect(),
            ViewMode::Browser => self
                .browser_matches
                .iter()
                .filter(|p| self.browser_selected.contains(&p.id))
                .cloned()
                .collect(),
        }
    }

    fn handle_viewer_keys(&mut self, ctx: &egui::Context, want_kb: bool) {
        if want_kb || self.sequence.is_empty() {
            return;
        }

        let (cmd_0, cmd_1, cmd_plus, cmd_minus) = ctx.input(|i| {
            let c = i.modifiers.command;
            (
                c && i.key_pressed(Key::Num0),
                c && i.key_pressed(Key::Num1),
                c && (i.key_pressed(Key::Equals) || i.key_pressed(Key::Plus)),
                c && i.key_pressed(Key::Minus),
            )
        });
        if cmd_0 {
            self.zoom_fitted = true;
            self.pan_offset = Vec2::ZERO;
            return;
        }
        if cmd_1 {
            let ppp = ctx.pixels_per_point();
            self.zoom_fitted = false;
            self.zoom_scale = 1.0 / ppp;
            self.pan_offset = Vec2::ZERO;
            return;
        }
        if cmd_plus {
            self.zoom_fitted = false;
            self.zoom_scale = (self.zoom_scale * 1.5).min(8.0);
            return;
        }
        if cmd_minus {
            self.zoom_fitted = false;
            self.zoom_scale = (self.zoom_scale / 1.5).max(0.05);
            return;
        }

        let no_mods = ctx.input(|i| {
            !i.modifiers.command && !i.modifiers.alt && !i.modifiers.ctrl
        });
        if !no_mods {
            return;
        }

        if ctx.input(|i| i.key_pressed(Key::ArrowLeft)) {
            self.move_by(-1);
        } else if ctx.input(|i| i.key_pressed(Key::ArrowRight)) {
            self.move_by(1);
        } else if ctx.input(|i| i.key_pressed(Key::Home)) {
            self.jump_to(0);
        } else if ctx.input(|i| i.key_pressed(Key::End)) {
            let last = self.sequence.len().saturating_sub(1);
            self.jump_to(last);
        } else if ctx.input(|i| i.key_pressed(Key::Escape)) && self.active_filter.is_some() {
            self.show_all_photos();
        } else if let Some(d) = ctx.input(digit_pressed)
            && (0..=5).contains(&d)
            && let Some(photo) = self.current_photo().cloned()
        {
            self.rate_photos(d, vec![photo]);
        }
    }

    fn handle_browser_keys(&mut self, ctx: &egui::Context, want_kb: bool) {
        if ctx.input(|i| i.modifiers.command && i.key_pressed(Key::F)) {
            self.focus_search_requested = true;
            return;
        }
        if ctx.input(|i| i.modifiers.command && (i.key_pressed(Key::Equals) || i.key_pressed(Key::Plus))) {
            self.thumb_size = (self.thumb_size * 1.25).min(340.0);
            return;
        }
        if ctx.input(|i| i.modifiers.command && i.key_pressed(Key::Minus)) {
            self.thumb_size = (self.thumb_size / 1.25).max(96.0);
            return;
        }
        if want_kb {
            return;
        }
        if ctx.input(|i| i.modifiers.command && i.key_pressed(Key::A)) {
            self.browser_selected = self.browser_matches.iter().map(|p| p.id.clone()).collect();
            return;
        }

        let no_mods = ctx.input(|i| !i.modifiers.command && !i.modifiers.alt && !i.modifiers.ctrl);
        if !no_mods {
            return;
        }

        if ctx.input(|i| i.key_pressed(Key::Enter)) {
            if let Some(idx) = self
                .browser_matches
                .iter()
                .position(|p| self.browser_selected.contains(&p.id))
            {
                self.open_from_browser(idx);
            } else if !self.browser_matches.is_empty() {
                self.open_from_browser(0);
            }
        } else if let Some(d) = ctx.input(digit_pressed)
            && (0..=5).contains(&d)
        {
            let targets = self.active_targets();
            if !targets.is_empty() {
                self.rate_photos(d, targets);
            }
        }
    }

    fn draw_viewer(&mut self, ctx: &egui::Context) {
        egui::CentralPanel::default()
            .frame(egui::Frame::NONE.fill(Color32::BLACK))
            .show(ctx, |ui| {
                let rect = ui.available_rect_before_wrap();

                if let Some(msg) = self.loading_message.clone() {
                    ui.centered_and_justified(|ui| {
                        ui.vertical_centered(|ui| {
                            ui.add_space(rect.height() * 0.42);
                            ui.label(
                                RichText::new(msg)
                                    .size(15.0)
                                    .color(Color32::from_gray(170)),
                            );
                            ui.add_space(12.0);
                            if ui.button("Open Folder…").clicked() {
                                self.pick_folder();
                            }
                        });
                    });
                    return;
                }

                let response = ui.allocate_rect(rect, Sense::click_and_drag());
                let ppp = ctx.pixels_per_point();

                if let Some(photo) = self.current_photo().cloned()
                    && let Some(preview) = self.previews.get(&photo.id)
                {
                    let full_size = preview.full_size;
                    let fit_scale = (rect.width() / full_size.x)
                        .min(rect.height() / full_size.y)
                        .min(1.0 / ppp);

                    if self.zoom_fitted {
                        self.zoom_scale = fit_scale;
                        self.pan_offset = Vec2::ZERO;
                    }

                    // Double-click toggles Fit <-> Actual Size (100%).
                    if response.double_clicked() {
                        if self.zoom_fitted {
                            let actual = 1.0 / ppp;
                            if let Some(pointer) = response.interact_pointer_pos() {
                                let rel = (pointer - rect.center() - self.pan_offset) / self.zoom_scale;
                                self.zoom_scale = actual;
                                self.pan_offset = (pointer - rect.center()) - rel * self.zoom_scale;
                            } else {
                                self.zoom_scale = actual;
                                self.pan_offset = Vec2::ZERO;
                            }
                            self.zoom_fitted = false;
                        } else {
                            self.zoom_fitted = true;
                            self.zoom_scale = fit_scale;
                            self.pan_offset = Vec2::ZERO;
                        }
                    }

                    // Scroll wheel / pinch zoom around pointer.
                    if response.hovered() {
                        let (scroll_y, zoom_delta, pointer) = ctx.input(|i| {
                            (
                                i.smooth_scroll_delta.y,
                                i.zoom_delta(),
                                i.pointer.hover_pos(),
                            )
                        });
                        let factor = if (zoom_delta - 1.0).abs() > 0.001 {
                            zoom_delta
                        } else if scroll_y.abs() > 0.5 {
                            (1.0 + scroll_y * 0.0025).clamp(0.7, 1.4)
                        } else {
                            1.0
                        };
                        if (factor - 1.0).abs() > 0.001 {
                            let new_scale = (self.zoom_scale * factor).clamp(fit_scale * 0.5, 8.0);
                            if new_scale <= fit_scale * 1.01 && factor < 1.0 {
                                self.zoom_fitted = true;
                                self.zoom_scale = fit_scale;
                                self.pan_offset = Vec2::ZERO;
                            } else {
                                if let Some(ptr) = pointer {
                                    let rel = (ptr - rect.center() - self.pan_offset) / self.zoom_scale;
                                    self.zoom_scale = new_scale;
                                    self.pan_offset = (ptr - rect.center()) - rel * self.zoom_scale;
                                } else {
                                    self.zoom_scale = new_scale;
                                }
                                self.zoom_fitted = false;
                            }
                        }
                    }

                    // Drag to pan when zoomed in.
                    if response.dragged() && !self.zoom_fitted {
                        self.pan_offset += response.drag_delta();
                    }

                    // Clamp pan so image stays reachable.
                    let drawn_size = full_size * self.zoom_scale;
                    let max_pan_x = ((drawn_size.x - rect.width()) * 0.5).max(0.0);
                    let max_pan_y = ((drawn_size.y - rect.height()) * 0.5).max(0.0);
                    self.pan_offset.x = self.pan_offset.x.clamp(-max_pan_x, max_pan_x);
                    self.pan_offset.y = self.pan_offset.y.clamp(-max_pan_y, max_pan_y);

                    // Request full-res decode if zoomed past preview resolution.
                    let preview_scale = preview.preview_size.x / full_size.x.max(1.0);
                    if self.zoom_scale * ppp > preview_scale * 1.05
                        && self.full_image.as_ref().is_none_or(|(id, _)| id != &photo.id)
                        && self.full_image_requested.as_deref() != Some(photo.id.as_str())
                    {
                        self.full_image_requested = Some(photo.id.clone());
                        self.backend.request_full_image(photo.clone());
                    }

                    let tex_id = self
                        .full_image
                        .as_ref()
                        .filter(|(id, _)| id == &photo.id)
                        .map(|(_, t)| t.id())
                        .unwrap_or_else(|| preview.texture.id());

                    let img_rect = Rect::from_center_size(rect.center() + self.pan_offset, drawn_size);
                    ui.painter().image(
                        tex_id,
                        img_rect,
                        Rect::from_min_max(Pos2::ZERO, Pos2::new(1.0, 1.0)),
                        Color32::WHITE,
                    );
                }

                // Floating HUD at bottom-center.
                self.draw_hud(ctx, rect);
            });

        if self.cmd_open {
            self.draw_command_bar(ctx);
        }
    }

    fn draw_hud(&mut self, ctx: &egui::Context, viewport: Rect) {
        let Some(photo) = self.current_photo().cloned() else {
            return;
        };
        let meta = self.metadata.get(&photo.id);
        let is_inspected = self.inspected.contains(&photo.id);
        let ppp = ctx.pixels_per_point();
        let zoom_text = if self.zoom_fitted {
            "Fit".to_string()
        } else {
            format!("{}%", (self.zoom_scale * ppp * 100.0).round() as i32)
        };
        let pos_text = match &self.active_filter {
            Some(f) => format!("{} / {} in {}", self.index + 1, self.sequence.len(), f.summary()),
            None => format!("{} / {}", self.index + 1, self.sequence.len()),
        };
        let detail = format!("{}  ·  {}  ·  {}", pos_text, photo.kinds_label(), zoom_text);

        if let Some(f) = &self.flash
            && Instant::now() >= f.expires_at
        {
            self.flash = None;
        }

        egui::Area::new(egui::Id::new("hud_overlay"))
            .anchor(egui::Align2::CENTER_BOTTOM, Vec2::new(0.0, -16.0))
            .order(egui::Order::Foreground)
            .interactable(false)
            .show(ctx, |ui| {
                egui::Frame::NONE
                    .fill(Color32::from_rgba_unmultiplied(24, 24, 28, 220))
                    .corner_radius(CornerRadius::same(10))
                    .stroke(Stroke::new(1.0, Color32::from_rgba_unmultiplied(255, 255, 255, 28)))
                    .inner_margin(egui::Margin::symmetric(16, 8))
                    .show(ui, |ui| {
                        let _ = viewport;
                        ui.style_mut().wrap_mode = Some(egui::TextWrapMode::Extend);
                        ui.horizontal(|ui| {
                            ui.spacing_mut().item_spacing.x = 12.0;
                            ui.label(
                                RichText::new(&photo.name)
                                    .size(13.0)
                                    .strong()
                                    .color(Color32::WHITE),
                            );

                            // Stars
                            match meta.and_then(|m| m.rating) {
                                Some(v) if v < 0 => {
                                    ui.label(
                                        RichText::new("Rejected")
                                            .size(13.0)
                                            .color(Color32::from_rgb(255, 69, 58)),
                                    );
                                }
                                Some(v) => {
                                    let stars = v.clamp(0, 5) as usize;
                                    ui.horizontal(|ui| {
                                        ui.spacing_mut().item_spacing.x = 0.0;
                                        if stars > 0 {
                                            ui.label(
                                                RichText::new("★".repeat(stars))
                                                    .size(16.0)
                                                    .color(Color32::from_rgb(255, 214, 10)),
                                            );
                                        }
                                        if stars < 5 {
                                            ui.label(
                                                RichText::new("☆".repeat(5 - stars))
                                                    .size(16.0)
                                                    .color(Color32::from_gray(95)),
                                            );
                                        }
                                    });
                                }
                                None if is_inspected => {
                                    ui.label(
                                        RichText::new("Can't rate")
                                            .size(13.0)
                                            .color(Color32::from_gray(150)),
                                    );
                                }
                                None => {
                                    ui.label(
                                        RichText::new("☆☆☆☆☆")
                                            .size(16.0)
                                            .color(Color32::from_gray(65)),
                                    );
                                }
                            }

                            // Tags
                            if let Some(m) = meta
                                && !m.tags.is_empty()
                            {
                                ui.horizontal(|ui| {
                                    ui.spacing_mut().item_spacing.x = 4.0;
                                    for tag in &m.tags {
                                        if tag.color == TagColor::None {
                                            ui.label(
                                                RichText::new(&tag.name)
                                                    .size(12.0)
                                                    .color(Color32::from_gray(180)),
                                            );
                                        } else {
                                            let [r, g, b] = tag.color.rgb();
                                            ui.label(
                                                RichText::new("●")
                                                    .size(14.0)
                                                    .color(Color32::from_rgb(r, g, b)),
                                            );
                                        }
                                    }
                                });
                            }

                            ui.label(
                                RichText::new(detail)
                                    .size(12.0)
                                    .color(Color32::from_gray(170)),
                            );
                        });
                    });
            });

        if let Some(flash) = &self.flash {
            let color = if flash.is_error {
                Color32::from_rgb(255, 69, 58)
            } else {
                Color32::from_gray(235)
            };
            egui::Area::new(egui::Id::new("hud_flash_toast"))
                .anchor(egui::Align2::CENTER_BOTTOM, Vec2::new(0.0, -58.0))
                .order(egui::Order::Foreground)
                .interactable(false)
                .show(ctx, |ui| {
                    egui::Frame::NONE
                        .fill(Color32::from_rgba_unmultiplied(24, 24, 28, 220))
                        .corner_radius(CornerRadius::same(8))
                        .stroke(Stroke::new(1.0, Color32::from_rgba_unmultiplied(255, 255, 255, 28)))
                        .inner_margin(egui::Margin::symmetric(12, 6))
                        .show(ui, |ui| {
                            ui.style_mut().wrap_mode = Some(egui::TextWrapMode::Extend);
                            ui.label(RichText::new(&flash.text).size(12.0).color(color));
                        });
                });
        }
    }

    fn draw_command_bar(&mut self, ctx: &egui::Context) {
        let mut close_now = false;
        let mut submit_now = false;
        let mut tab_complete = false;
        let mut arrow_moved = false;

        let specs = commands::suggestions(&self.cmd_query);

        ctx.input(|i| {
            if i.key_pressed(Key::Escape) {
                close_now = true;
            } else if i.key_pressed(Key::Enter) {
                submit_now = true;
            } else if i.key_pressed(Key::Tab) {
                tab_complete = true;
            } else if i.key_pressed(Key::ArrowUp) && !specs.is_empty() {
                self.cmd_selected = if self.cmd_selected == 0 {
                    specs.len() - 1
                } else {
                    self.cmd_selected - 1
                };
                arrow_moved = true;
            } else if i.key_pressed(Key::ArrowDown) && !specs.is_empty() {
                self.cmd_selected = (self.cmd_selected + 1) % specs.len();
                arrow_moved = true;
            }
        });

        if !specs.is_empty() {
            self.cmd_selected = self.cmd_selected.min(specs.len() - 1);
        } else {
            self.cmd_selected = 0;
        }

        if arrow_moved && let Some(spec) = specs.get(self.cmd_selected) {
            self.cmd_text = format!("{} ", spec.name);
            self.cmd_error = None;
            self.cmd_focus_requested = true;
            self.cmd_move_cursor_end = true;
        }

        if tab_complete && let Some(spec) = specs.get(self.cmd_selected) {
            self.cmd_text = format!("{} ", spec.name);
            self.cmd_query = self.cmd_text.clone();
            self.cmd_error = None;
            self.cmd_focus_requested = true;
            self.cmd_move_cursor_end = true;
        }

        if submit_now {
            match commands::parse_command(&self.cmd_text) {
                Err(CommandError::Empty) => {
                    if let Some(spec) = specs.get(self.cmd_selected) {
                        self.cmd_text = format!("{} ", spec.name);
                        self.cmd_query = self.cmd_text.clone();
                        self.cmd_focus_requested = true;
                        self.cmd_move_cursor_end = true;
                    } else {
                        close_now = true;
                    }
                }
                Err(CommandError::Unknown(_))
                    if !self.cmd_text.trim().contains(' ') && !specs.is_empty() =>
                {
                    if let Some(spec) = specs.get(self.cmd_selected) {
                        self.cmd_text = format!("{} ", spec.name);
                        self.cmd_query = self.cmd_text.clone();
                        self.cmd_focus_requested = true;
                        self.cmd_move_cursor_end = true;
                    }
                }
                _ => {
                    let input = self.cmd_text.clone();
                    if let Some(err) = self.run_command(&input) {
                        self.cmd_error = Some(err);
                    } else {
                        close_now = true;
                    }
                }
            }
        }

        if close_now {
            self.cmd_open = false;
            self.cmd_error = None;
            return;
        }

        let panel_w = (ctx.screen_rect().width() - 64.0).clamp(400.0, 720.0);

        egui::Area::new(egui::Id::new("command_bar"))
            .anchor(egui::Align2::CENTER_TOP, Vec2::new(0.0, 24.0))
            .order(egui::Order::Foreground)
            .show(ctx, |ui| {
                egui::Frame::NONE
                    .fill(Color32::from_rgba_unmultiplied(28, 28, 34, 245))
                    .corner_radius(CornerRadius::same(12))
                    .stroke(Stroke::new(1.0, Color32::from_rgba_unmultiplied(255, 255, 255, 40)))
                    .inner_margin(egui::Margin::same(14))
                    .show(ui, |ui| {
                        ui.set_width(panel_w);
                        let mut output = egui::TextEdit::singleline(&mut self.cmd_text)
                            .hint_text("rate 4, go to 120, tag red, browse 3+…")
                            .font(FontId::proportional(17.0))
                            .frame(false)
                            .desired_width(panel_w)
                            .show(ui);
                        if self.cmd_focus_requested {
                            output.response.request_focus();
                            self.cmd_focus_requested = false;
                        }
                        if self.cmd_move_cursor_end {
                            let ccursor = egui::text::CCursor::new(self.cmd_text.chars().count());
                            output
                                .state
                                .cursor
                                .set_char_range(Some(egui::text::CCursorRange::one(ccursor)));
                            output.state.store(ctx, output.response.id);
                            self.cmd_move_cursor_end = false;
                        }
                        if output.response.changed() {
                            self.cmd_query = self.cmd_text.clone();
                            self.cmd_error = None;
                            self.cmd_selected = 0;
                        }

                        if !specs.is_empty() {
                            ui.separator();
                            for (i, spec) in specs.iter().enumerate() {
                                let selected = i == self.cmd_selected;
                                let bg = if selected {
                                    Color32::from_rgba_unmultiplied(10, 132, 255, 90)
                                } else {
                                    Color32::TRANSPARENT
                                };
                                egui::Frame::NONE
                                    .fill(bg)
                                    .corner_radius(CornerRadius::same(6))
                                    .inner_margin(egui::Margin::symmetric(8, 4))
                                    .show(ui, |ui| {
                                        ui.set_width(panel_w - 16.0);
                                        ui.horizontal(|ui| {
                                            ui.label(
                                                RichText::new(spec.usage)
                                                    .monospace()
                                                    .size(13.0)
                                                    .color(Color32::WHITE),
                                            );
                                            ui.label(
                                                RichText::new(spec.summary)
                                                    .size(12.5)
                                                    .color(Color32::from_gray(170)),
                                            );
                                        });
                                    });
                            }
                        }

                        if let Some(err) = &self.cmd_error {
                            ui.add_space(4.0);
                            ui.label(
                                RichText::new(err)
                                    .size(12.0)
                                    .color(Color32::from_rgb(255, 69, 58)),
                            );
                        }
                    });
            });
    }

    fn draw_browser(&mut self, ctx: &egui::Context) {
        // Top filter bar.
        egui::TopBottomPanel::top("browser_filter_bar")
            .frame(
                egui::Frame::NONE
                    .fill(Color32::from_rgb(26, 26, 30))
                    .inner_margin(egui::Margin::symmetric(14, 8)),
            )
            .show(ctx, |ui| {
                self.draw_filter_bar(ui);
            });

        // Bottom status bar.
        egui::TopBottomPanel::bottom("browser_status_bar")
            .frame(
                egui::Frame::NONE
                    .fill(Color32::from_rgb(26, 26, 30))
                    .inner_margin(egui::Margin::symmetric(14, 6)),
            )
            .show(ctx, |ui| {
                self.draw_browser_status_bar(ui);
            });

        // Thumbnail grid.
        egui::CentralPanel::default()
            .frame(egui::Frame::NONE.fill(Color32::from_rgb(18, 18, 20)))
            .show(ctx, |ui| {
                self.draw_thumbnail_grid(ui);
            });
    }

    fn draw_filter_bar(&mut self, ui: &mut Ui) {
        let mut changed = false;
        let custom_tags = self.custom_tags();

        ui.horizontal_wrapped(|ui| {
            ui.spacing_mut().item_spacing = Vec2::new(8.0, 6.0);

            // Rating mode combo.
            ui.label(RichText::new("Rating").size(12.0).color(Color32::from_gray(160)));
            let current_mode_label = match self.browser_filter.rating {
                RatingFilter::Any => "Any rating",
                RatingFilter::Unrated => "Unrated",
                RatingFilter::AtLeast(_) => "At least",
                RatingFilter::Exactly(_) => "Exactly",
                RatingFilter::AtMost(_) => "At most",
            };
            egui::ComboBox::from_id_salt("rating_mode")
                .selected_text(current_mode_label)
                .width(95.0)
                .show_ui(ui, |ui| {
                    let v = self.browser_star_value.clamp(1, 5);
                    if ui
                        .selectable_label(self.browser_filter.rating == RatingFilter::Any, "Any rating")
                        .clicked()
                    {
                        self.browser_filter.rating = RatingFilter::Any;
                        changed = true;
                    }
                    if ui
                        .selectable_label(self.browser_filter.rating == RatingFilter::Unrated, "Unrated")
                        .clicked()
                    {
                        self.browser_filter.rating = RatingFilter::Unrated;
                        changed = true;
                    }
                    if ui
                        .selectable_label(
                            matches!(self.browser_filter.rating, RatingFilter::AtLeast(_)),
                            "At least",
                        )
                        .clicked()
                    {
                        self.browser_filter.rating = RatingFilter::AtLeast(v);
                        changed = true;
                    }
                    if ui
                        .selectable_label(
                            matches!(self.browser_filter.rating, RatingFilter::Exactly(_)),
                            "Exactly",
                        )
                        .clicked()
                    {
                        self.browser_filter.rating = RatingFilter::Exactly(v);
                        changed = true;
                    }
                    if ui
                        .selectable_label(
                            matches!(self.browser_filter.rating, RatingFilter::AtMost(_)),
                            "At most",
                        )
                        .clicked()
                    {
                        self.browser_filter.rating = RatingFilter::AtMost(v);
                        changed = true;
                    }
                });

            // Interactive 1..5 star selector when a numeric rating mode is active.
            if matches!(
                self.browser_filter.rating,
                RatingFilter::AtLeast(_) | RatingFilter::Exactly(_) | RatingFilter::AtMost(_)
            ) {
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 1.0;
                    for s in 1..=5 {
                        let filled = s <= self.browser_star_value;
                        let glyph = if filled { "★" } else { "☆" };
                        let color = if filled {
                            Color32::from_rgb(255, 214, 10)
                        } else {
                            Color32::from_gray(110)
                        };
                        if ui
                            .add(
                                egui::Button::new(RichText::new(glyph).size(15.0).color(color))
                                    .frame(false),
                            )
                            .clicked()
                        {
                            self.browser_star_value = s;
                            self.browser_filter.rating = match self.browser_filter.rating {
                                RatingFilter::AtLeast(_) => RatingFilter::AtLeast(s),
                                RatingFilter::Exactly(_) => RatingFilter::Exactly(s),
                                RatingFilter::AtMost(_) => RatingFilter::AtMost(s),
                                other => other,
                            };
                            changed = true;
                        }
                    }
                });
            }

            ui.separator();

            // Tag toggles (7 standard colours + custom tags).
            ui.label(RichText::new("Tags").size(12.0).color(Color32::from_gray(160)));
            for tag in PhotoTag::standard() {
                let selected = self.browser_filter.tags.iter().any(|t| t.matches(&tag));
                let [r, g, b] = tag.color.rgb();
                let color = Color32::from_rgb(r, g, b);
                let glyph = if selected { "◉" } else { "○" };
                let resp = ui
                    .add(
                        egui::Button::new(RichText::new(glyph).size(16.0).color(color))
                            .frame(false),
                    )
                    .on_hover_text(&tag.name);
                if resp.clicked() {
                    if selected {
                        self.browser_filter.tags.retain(|t| !t.matches(&tag));
                    } else {
                        self.browser_filter.tags.push(tag);
                    }
                    changed = true;
                }
            }
            for tag in custom_tags {
                let selected = self.browser_filter.tags.iter().any(|t| t.matches(&tag));
                if ui.selectable_label(selected, &tag.name).clicked() {
                    if selected {
                        self.browser_filter.tags.retain(|t| !t.matches(&tag));
                    } else {
                        self.browser_filter.tags.push(tag);
                    }
                    changed = true;
                }
            }

            if self.browser_filter.tags.len() >= 2 {
                let label = match self.browser_filter.tag_match {
                    TagMatch::Any => "Any of these",
                    TagMatch::All => "All of these",
                };
                egui::ComboBox::from_id_salt("tag_match")
                    .selected_text(label)
                    .width(95.0)
                    .show_ui(ui, |ui| {
                        if ui
                            .selectable_label(
                                self.browser_filter.tag_match == TagMatch::Any,
                                "Any of these",
                            )
                            .clicked()
                        {
                            self.browser_filter.tag_match = TagMatch::Any;
                            changed = true;
                        }
                        if ui
                            .selectable_label(
                                self.browser_filter.tag_match == TagMatch::All,
                                "All of these",
                            )
                            .clicked()
                        {
                            self.browser_filter.tag_match = TagMatch::All;
                            changed = true;
                        }
                    });
            }

            ui.separator();

            // File kind combo.
            egui::ComboBox::from_id_salt("kind_filter")
                .selected_text(self.browser_filter.kind.label())
                .width(85.0)
                .show_ui(ui, |ui| {
                    for kind in KindFilter::ALL {
                        if ui
                            .selectable_label(self.browser_filter.kind == kind, kind.label())
                            .clicked()
                        {
                            self.browser_filter.kind = kind;
                            changed = true;
                        }
                    }
                });

            // Name search.
            let search_resp = ui.add(
                egui::TextEdit::singleline(&mut self.browser_filter.name)
                    .hint_text("Name (Ctrl+F)")
                    .desired_width(140.0),
            );
            if self.focus_search_requested {
                search_resp.request_focus();
                self.focus_search_requested = false;
            }
            if search_resp.changed() {
                changed = true;
            }

            if !self.browser_filter.is_empty() && ui.button("Reset").clicked() {
                self.browser_filter = PhotoFilter::default();
                changed = true;
            }

            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if ui.button("Viewer").on_hover_text("Ctrl+B").clicked() {
                    self.mode = ViewMode::Viewer;
                }
                if ui.button("Open Folder…").on_hover_text("Ctrl+O").clicked() {
                    self.pick_folder();
                }
            });
        });

        if changed {
            self.refilter_browser();
        }
    }

    fn draw_browser_status_bar(&mut self, ui: &mut Ui) {
        ui.horizontal(|ui| {
            let total = self.photos.len();
            let mut count_text = if self.browser_filter.is_empty() {
                format!("{total} photos")
            } else {
                format!("{} of {total} photos", self.browser_matches.len())
            };
            if !self.browser_selected.is_empty() {
                count_text.push_str(&format!(", {} selected", self.browser_selected.len()));
            }
            if self.browser_filter.needs_metadata() && self.scan_progress.is_some() {
                count_text.push_str(" so far");
            }
            ui.label(RichText::new(count_text).size(12.0));

            if let Some((done, total_scan)) = self.scan_progress {
                ui.spinner();
                ui.label(
                    RichText::new(format!(
                        "Reading ratings and tags… {done} of {total_scan}"
                    ))
                    .size(12.0)
                    .color(Color32::from_gray(160)),
                );
            }

            if let Some(flash) = &self.flash
                && Instant::now() < flash.expires_at
            {
                let color = if flash.is_error {
                    Color32::from_rgb(255, 69, 58)
                } else {
                    Color32::from_gray(200)
                };
                ui.label(RichText::new(&flash.text).size(12.0).color(color));
            }

            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                ui.add(
                    egui::Slider::new(&mut self.thumb_size, 96.0..=340.0)
                        .show_value(false),
                );
                if ui
                    .add_enabled(!self.browser_matches.is_empty(), egui::Button::new("Open"))
                    .clicked()
                {
                    let idx = self
                        .browser_matches
                        .iter()
                        .position(|p| self.browser_selected.contains(&p.id))
                        .unwrap_or(0);
                    self.open_from_browser(idx);
                }
                if ui
                    .add_enabled(
                        !self.browser_matches.is_empty(),
                        egui::Button::new("Show in Files"),
                    )
                    .clicked()
                {
                    let targets = if self.browser_selected.is_empty() {
                        self.browser_matches.clone()
                    } else {
                        self.active_targets()
                    };
                    reveal_in_file_manager(&targets);
                }
            });
        });
    }

    fn draw_thumbnail_grid(&mut self, ui: &mut Ui) {
        let avail_w = ui.available_width();
        let spacing = 12.0;
        let side = self.thumb_size.round();
        let card_h = side + 44.0;
        let cols = (((avail_w - 28.0 + spacing) / (side + spacing)).floor() as usize).max(1);
        let total = self.browser_matches.len();
        let total_rows = total.div_ceil(cols);

        if total == 0 {
            ui.centered_and_justified(|ui| {
                let text = if self.photos.is_empty() {
                    EMPTY_MESSAGE
                } else {
                    "No photos match this filter."
                };
                ui.label(RichText::new(text).size(14.0).color(Color32::from_gray(150)));
            });
            return;
        }

        let mut open_idx: Option<usize> = None;
        let mut click_action: Option<(usize, Modifiers)> = None;
        let mut reveal_targets: Option<Vec<Photo>> = None;

        egui::ScrollArea::vertical()
            .auto_shrink([false, false])
            .show_rows(ui, card_h + spacing, total_rows, |ui, row_range| {
                ui.add_space(10.0);
                for row in row_range {
                    ui.horizontal(|ui| {
                        ui.add_space(14.0);
                        ui.spacing_mut().item_spacing.x = spacing;
                        for col in 0..cols {
                            let idx = row * cols + col;
                            if idx >= total {
                                break;
                            }
                            let photo = &self.browser_matches[idx];
                            let is_selected = self.browser_selected.contains(&photo.id);
                            let meta = self.metadata.get(&photo.id);

                            // Request thumbnail decode on demand for visible cards.
                            if !self.thumbnails.contains_key(&photo.id)
                                && self.inspected.contains(&photo.id)
                            {
                                self.backend.request_thumbnail(photo.clone());
                            }

                            let (card_rect, resp) =
                                ui.allocate_exact_size(Vec2::new(side, card_h), Sense::click());

                            if resp.double_clicked() {
                                open_idx = Some(idx);
                            } else if resp.clicked() {
                                let mods = ui.input(|i| i.modifiers);
                                click_action = Some((idx, mods));
                            }

                            let photo_clone = photo.clone();
                            resp.context_menu(|ui| {
                                if ui.button("Open in Viewer").clicked() {
                                    open_idx = Some(idx);
                                    ui.close_menu();
                                }
                                if ui.button("Show in Files").clicked() {
                                    reveal_targets = Some(vec![photo_clone.clone()]);
                                    ui.close_menu();
                                }
                            });

                            // Card background & selection border.
                            let bg = if is_selected {
                                Color32::from_rgba_unmultiplied(10, 132, 255, 48)
                            } else if resp.hovered() {
                                Color32::from_rgb(34, 34, 40)
                            } else {
                                Color32::from_rgb(26, 26, 30)
                            };
                            ui.painter()
                                .rect_filled(card_rect, CornerRadius::same(8), bg);
                            if is_selected {
                                ui.painter().rect_stroke(
                                    card_rect,
                                    CornerRadius::same(8),
                                    Stroke::new(2.0, Color32::from_rgb(10, 132, 255)),
                                    StrokeKind::Inside,
                                );
                            }

                            // Image box.
                            let img_box = Rect::from_min_size(
                                card_rect.min + Vec2::new(6.0, 6.0),
                                Vec2::new(side - 12.0, side - 12.0),
                            );
                            if let Some(tex) = self.thumbnails.get(&photo.id) {
                                let ts = tex.size_vec2();
                                let scale =
                                    (img_box.width() / ts.x).min(img_box.height() / ts.y);
                                let draw_rect =
                                    Rect::from_center_size(img_box.center(), ts * scale);
                                ui.painter().image(
                                    tex.id(),
                                    draw_rect,
                                    Rect::from_min_max(Pos2::ZERO, Pos2::new(1.0, 1.0)),
                                    Color32::WHITE,
                                );
                            } else {
                                ui.painter().rect_filled(
                                    img_box,
                                    CornerRadius::same(4),
                                    Color32::from_rgb(36, 36, 42),
                                );
                            }

                            // Filename row.
                            let name_pos =
                                Pos2::new(card_rect.min.x + 8.0, card_rect.min.y + side + 4.0);
                            ui.painter().text(
                                name_pos,
                                egui::Align2::LEFT_TOP,
                                &photo.name,
                                FontId::proportional(11.5),
                                Color32::from_gray(230),
                            );

                            // Stars + tag dots row.
                            let meta_y = card_rect.min.y + side + 22.0;
                            let stars = meta.and_then(|m| m.rating).unwrap_or(0).clamp(0, 5);
                            if stars > 0 {
                                ui.painter().text(
                                    Pos2::new(card_rect.min.x + 8.0, meta_y),
                                    egui::Align2::LEFT_TOP,
                                    "★".repeat(stars as usize),
                                    FontId::proportional(12.0),
                                    Color32::from_rgb(255, 214, 10),
                                );
                            }

                            if let Some(m) = meta {
                                let mut dot_x = card_rect.max.x - 10.0;
                                for tag in m.tags.iter().rev() {
                                    if tag.color != TagColor::None {
                                        let [r, g, b] = tag.color.rgb();
                                        ui.painter().circle_filled(
                                            Pos2::new(dot_x, meta_y + 7.0),
                                            4.5,
                                            Color32::from_rgb(r, g, b),
                                        );
                                        dot_x -= 11.0;
                                    }
                                }
                            }
                        }
                    });
                    ui.add_space(spacing);
                }
            });

        if let Some((idx, mods)) = click_action {
            let id = self.browser_matches[idx].id.clone();
            if mods.shift
                && let Some(anchor) = self.browser_anchor
            {
                let (lo, hi) = if anchor <= idx {
                    (anchor, idx)
                } else {
                    (idx, anchor)
                };
                if !mods.command {
                    self.browser_selected.clear();
                }
                for p in &self.browser_matches[lo..=hi] {
                    self.browser_selected.insert(p.id.clone());
                }
            } else if mods.command {
                if !self.browser_selected.remove(&id) {
                    self.browser_selected.insert(id);
                }
                self.browser_anchor = Some(idx);
            } else {
                self.browser_selected.clear();
                self.browser_selected.insert(id);
                self.browser_anchor = Some(idx);
            }
        }

        if let Some(idx) = open_idx {
            self.open_from_browser(idx);
        }
        if let Some(targets) = reveal_targets {
            reveal_in_file_manager(&targets);
        }
    }
}

impl eframe::App for QuickRateApp {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.drain_events(ctx);
        self.poll_mounted_cards(ctx);
        self.handle_global_shortcuts(ctx);

        match self.mode {
            ViewMode::Viewer => self.draw_viewer(ctx),
            ViewMode::Browser => self.draw_browser(ctx),
        }

        // Schedule repaint for active flash message expiration.
        if let Some(flash) = &self.flash {
            let now = Instant::now();
            if flash.expires_at > now {
                ctx.request_repaint_after(flash.expires_at - now);
            }
        }
    }

    fn on_exit(&mut self, _gl: Option<&eframe::glow::Context>) {
        self.backend.purge_cache();
    }
}

fn upload_texture(ctx: &egui::Context, name: &str, image: &DecodedImage) -> TextureHandle {
    let color_image = ColorImage::from_rgba_unmultiplied(
        [image.width as usize, image.height as usize],
        &image.rgba,
    );
    ctx.load_texture(name, color_image, TextureOptions::LINEAR)
}

fn digit_pressed(i: &egui::InputState) -> Option<i32> {
    if i.key_pressed(Key::Num0) {
        Some(0)
    } else if i.key_pressed(Key::Num1) {
        Some(1)
    } else if i.key_pressed(Key::Num2) {
        Some(2)
    } else if i.key_pressed(Key::Num3) {
        Some(3)
    } else if i.key_pressed(Key::Num4) {
        Some(4)
    } else if i.key_pressed(Key::Num5) {
        Some(5)
    } else if i.key_pressed(Key::Num6) {
        Some(6)
    } else if i.key_pressed(Key::Num7) {
        Some(7)
    } else {
        None
    }
}

fn expand_tilde(raw: &str) -> PathBuf {
    if let Some(rest) = raw.strip_prefix("~/")
        && let Some(home) = dirs::home_dir()
    {
        return home.join(rest);
    }
    if raw == "~"
        && let Some(home) = dirs::home_dir()
    {
        return home;
    }
    PathBuf::from(raw)
}

fn reveal_in_file_manager(photos: &[Photo]) {
    let Some(first) = photos.first() else {
        return;
    };
    #[cfg(target_os = "linux")]
    {
        let uris: Vec<String> = photos
            .iter()
            .flat_map(|p| p.files())
            .map(|p| format!("file://{}", p.display()))
            .collect();
        // Try FreeDesktop FileManager1 ShowItems via dbus-send (highlights exact files in Dolphin/Nautilus).
        let uri_arg = format!("array:string:{}", uris.join(","));
        let dbus_ok = ProcessCommand::new("dbus-send")
            .args([
                "--session",
                "--dest=org.freedesktop.FileManager1",
                "--type=method_call",
                "/org/freedesktop/FileManager1",
                "org.freedesktop.FileManager1.ShowItems",
                &uri_arg,
                "string:",
            ])
            .status()
            .is_ok_and(|s| s.success());
        if !dbus_ok && let Some(parent) = first.display_path().parent() {
            let _ = ProcessCommand::new("xdg-open").arg(parent).spawn();
        }
    }
    #[cfg(target_os = "macos")]
    {
        let _ = ProcessCommand::new("open")
            .arg("-R")
            .arg(first.display_path())
            .spawn();
    }
}
