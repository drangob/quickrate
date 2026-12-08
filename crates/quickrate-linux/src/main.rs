mod app;
mod cache;
mod decoder;
mod inspector;
mod library;

use std::path::PathBuf;

use app::QuickRateApp;

fn main() -> eframe::Result<()> {
    let initial_folder = std::env::args_os().nth(1).map(PathBuf::from);

    let mut viewport = egui::ViewportBuilder::default()
        .with_title("QuickRate")
        .with_inner_size([1280.0, 860.0])
        .with_min_inner_size([480.0, 320.0])
        .with_drag_and_drop(true);

    if let Some(icon) = load_app_icon() {
        viewport = viewport.with_icon(icon);
    }

    let options = eframe::NativeOptions {
        viewport,
        ..Default::default()
    };

    eframe::run_native(
        "QuickRate",
        options,
        Box::new(move |cc| Ok(Box::new(QuickRateApp::new(cc, initial_folder)))),
    )
}

fn load_app_icon() -> Option<egui::IconData> {
    let bytes = include_bytes!("../../../assets/icon.png");
    let img = image::load_from_memory(bytes).ok()?.to_rgba8();
    let (width, height) = img.dimensions();
    Some(egui::IconData {
        rgba: img.into_raw(),
        width,
        height,
    })
}
