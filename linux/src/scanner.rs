use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::SystemTime;
use walkdir::WalkDir;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Photo {
    pub id: String,
    pub name: String,
    pub jpeg: Option<PathBuf>,
    pub raw: Option<PathBuf>,
    pub date: Option<SystemTime>,
}

impl Photo {
    pub fn display_path(&self) -> &Path {
        self.jpeg
            .as_deref()
            .or(self.raw.as_deref())
            .expect("Photo always has jpeg or raw")
    }

    pub fn files(&self) -> Vec<&Path> {
        let mut out = Vec::with_capacity(2);
        if let Some(j) = &self.jpeg {
            out.push(j.as_path());
        }
        if let Some(r) = &self.raw {
            out.push(r.as_path());
        }
        out
    }

    pub fn kinds_label(&self) -> String {
        self.files()
            .into_iter()
            .filter_map(|p| p.extension().and_then(|e| e.to_str()))
            .map(|e| e.to_uppercase())
            .collect::<Vec<_>>()
            .join("+")
    }
}

pub fn is_jpeg_ext(ext: &str) -> bool {
    matches!(ext.to_ascii_lowercase().as_str(), "jpg" | "jpeg")
}

pub fn is_raw_ext(ext: &str) -> bool {
    ext.eq_ignore_ascii_case("raf")
}

/// Scans `root` (or `root/DCIM` if present), pairing JPEGs and RAFs by stem, skipping hidden files
/// (including `._` AppleDouble sidecars), and sorting in natural order.
pub fn scan_folder(root: &Path) -> Vec<Photo> {
    let dcim = root.join("DCIM");
    let base = if dcim.is_dir() { dcim } else { root.to_path_buf() };

    struct Entry {
        name: String,
        jpeg: Option<PathBuf>,
        raw: Option<PathBuf>,
        date: Option<SystemTime>,
    }

    let mut groups: HashMap<String, Entry> = HashMap::new();

    for entry in WalkDir::new(&base)
        .follow_links(false)
        .into_iter()
        .filter_entry(|e| {
            // Skip hidden files and directories (except the root itself).
            if e.depth() == 0 {
                return true;
            }
            !e.file_name().to_string_lossy().starts_with('.')
        })
        .flatten()
    {
        if !entry.file_type().is_file() {
            continue;
        }
        let path = entry.path();
        let Some(ext) = path.extension().and_then(|e| e.to_str()) else {
            continue;
        };
        let is_jpeg = is_jpeg_ext(ext);
        if !is_jpeg && !is_raw_ext(ext) {
            continue;
        }
        let stem_path = path.with_extension("");
        let key = stem_path.to_string_lossy().to_lowercase();
        let name = path
            .file_stem()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default();

        let created = entry
            .metadata()
            .ok()
            .and_then(|m| m.created().ok().or_else(|| m.modified().ok()));

        let group = groups.entry(key).or_insert_with(|| Entry {
            name,
            jpeg: None,
            raw: None,
            date: None,
        });
        if is_jpeg {
            group.jpeg = Some(path.to_path_buf());
        } else {
            group.raw = Some(path.to_path_buf());
        }
        if let Some(c) = created {
            if group.date.map_or(true, |existing| c < existing) {
                group.date = Some(c);
            }
        }
    }

    let mut photos: Vec<Photo> = groups
        .into_iter()
        .filter(|(_, v)| v.jpeg.is_some() || v.raw.is_some())
        .map(|(id, v)| Photo {
            id,
            name: v.name,
            jpeg: v.jpeg,
            raw: v.raw,
            date: v.date,
        })
        .collect();

    photos.sort_by(|a, b| natord::compare_ignore_case(&a.id, &b.id));
    photos
}

pub fn is_card(volume: &Path) -> bool {
    volume.join("DCIM").is_dir()
}

/// Finds mounted removable volumes containing a `DCIM` directory.
pub fn mounted_cards() -> Vec<PathBuf> {
    let mut search_roots = Vec::new();
    let user = std::env::var("USER").unwrap_or_default();

    #[cfg(target_os = "linux")]
    {
        if !user.is_empty() {
            search_roots.push(PathBuf::from(format!("/run/media/{user}")));
            search_roots.push(PathBuf::from(format!("/media/{user}")));
        }
        search_roots.push(PathBuf::from("/media"));
        search_roots.push(PathBuf::from("/mnt"));
    }

    #[cfg(target_os = "macos")]
    {
        let _ = user;
        search_roots.push(PathBuf::from("/Volumes"));
    }

    let mut cards = Vec::new();
    for root in search_roots {
        let Ok(entries) = std::fs::read_dir(&root) else {
            continue;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_dir() && is_card(&path) && !cards.contains(&path) {
                cards.push(path);
            }
        }
    }
    cards
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tempfile::tempdir;

    #[test]
    fn scans_dcim_pairs_and_skips_appledouble() {
        let dir = tempdir().unwrap();
        let sub = dir.path().join("DCIM/100_FUJI");
        fs::create_dir_all(&sub).unwrap();
        fs::write(sub.join("DSCF0002.JPG"), b"").unwrap();
        fs::write(sub.join("DSCF0002.RAF"), b"").unwrap();
        fs::write(sub.join("._DSCF0002.JPG"), b"").unwrap();
        fs::write(sub.join("DSCF0010.JPG"), b"").unwrap();
        fs::write(sub.join("DSCF0001.RAF"), b"").unwrap();

        let photos = scan_folder(dir.path());
        assert_eq!(photos.len(), 3);
        assert_eq!(photos[0].name, "DSCF0001");
        assert!(photos[0].raw.is_some() && photos[0].jpeg.is_none());
        assert_eq!(photos[1].name, "DSCF0002");
        assert!(photos[1].jpeg.is_some() && photos[1].raw.is_some());
        assert_eq!(photos[2].name, "DSCF0010");
    }
}
