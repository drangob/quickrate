use crate::scanner::Photo;
use crate::tags::PhotoTag;

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct PhotoMetadata {
    /// None when the file has no rating field to read or write.
    pub rating: Option<i32>,
    pub tags: Vec<PhotoTag>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum RatingFilter {
    #[default]
    Any,
    Unrated,
    AtLeast(i32),
    Exactly(i32),
    AtMost(i32),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum TagMatch {
    #[default]
    Any,
    All,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum KindFilter {
    #[default]
    All,
    WithRaw,
    JpegOnly,
    RawOnly,
}

impl KindFilter {
    pub const ALL: [KindFilter; 4] = [
        Self::All,
        Self::WithRaw,
        Self::JpegOnly,
        Self::RawOnly,
    ];

    pub fn label(self) -> &'static str {
        match self {
            Self::All => "All files",
            Self::WithRaw => "With RAF",
            Self::JpegOnly => "JPG only",
            Self::RawOnly => "RAF only",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct PhotoFilter {
    pub rating: RatingFilter,
    pub tags: Vec<PhotoTag>,
    pub tag_match: TagMatch,
    pub kind: KindFilter,
    pub name: String,
}

impl PhotoFilter {
    pub fn is_empty(&self) -> bool {
        *self == Self::default()
    }

    pub fn needs_metadata(&self) -> bool {
        self.rating != RatingFilter::Any || !self.tags.is_empty()
    }

    pub fn matches(&self, photo: &Photo, metadata: Option<&PhotoMetadata>) -> bool {
        match self.kind {
            KindFilter::All => {}
            KindFilter::WithRaw => {
                if photo.raw.is_none() {
                    return false;
                }
            }
            KindFilter::JpegOnly => {
                if photo.jpeg.is_none() || photo.raw.is_some() {
                    return false;
                }
            }
            KindFilter::RawOnly => {
                if photo.raw.is_none() || photo.jpeg.is_some() {
                    return false;
                }
            }
        }

        if !self.name.is_empty()
            && !photo
                .name
                .to_lowercase()
                .contains(&self.name.to_lowercase())
        {
            return false;
        }

        if !self.needs_metadata() {
            return true;
        }
        let Some(meta) = metadata else {
            return false;
        };

        let stars = meta.rating.unwrap_or(0).max(0);
        match self.rating {
            RatingFilter::Any => {}
            RatingFilter::Unrated => {
                if stars != 0 {
                    return false;
                }
            }
            RatingFilter::AtLeast(min) => {
                if stars < min {
                    return false;
                }
            }
            RatingFilter::Exactly(val) => {
                if stars != val {
                    return false;
                }
            }
            RatingFilter::AtMost(max) => {
                if stars > max {
                    return false;
                }
            }
        }

        if self.tags.is_empty() {
            return true;
        }
        let has_tag = |tag: &PhotoTag| meta.tags.iter().any(|t| t.matches(tag));
        match self.tag_match {
            TagMatch::Any => self.tags.iter().any(has_tag),
            TagMatch::All => self.tags.iter().all(has_tag),
        }
    }

    pub fn summary(&self) -> String {
        let mut parts = Vec::new();
        match self.rating {
            RatingFilter::Any => {}
            RatingFilter::Unrated => parts.push("Unrated".to_string()),
            RatingFilter::AtLeast(v) => {
                if v == 5 {
                    parts.push("★5".to_string());
                } else {
                    parts.push(format!("★{v}+"));
                }
            }
            RatingFilter::Exactly(v) => parts.push(format!("★{v}")),
            RatingFilter::AtMost(v) => parts.push(format!("★{v} or less")),
        }
        if !self.tags.is_empty() {
            let sep = match self.tag_match {
                TagMatch::Any => " or ",
                TagMatch::All => " and ",
            };
            parts.push(
                self.tags
                    .iter()
                    .map(|t| t.name.as_str())
                    .collect::<Vec<_>>()
                    .join(sep),
            );
        }
        match self.kind {
            KindFilter::All => {}
            KindFilter::WithRaw => parts.push("with RAF".to_string()),
            KindFilter::JpegOnly => parts.push("JPG only".to_string()),
            KindFilter::RawOnly => parts.push("RAF only".to_string()),
        }
        if !self.name.is_empty() {
            parts.push(format!("“{}”", self.name));
        }
        if parts.is_empty() {
            "All photos".to_string()
        } else {
            parts.join(" · ")
        }
    }

    pub fn parse(words: &[&str]) -> Option<PhotoFilter> {
        let mut filter = PhotoFilter::default();
        for &word in words {
            let lowered = word.to_lowercase();
            match lowered.as_str() {
                "unrated" => filter.rating = RatingFilter::Unrated,
                "any" => filter.tag_match = TagMatch::Any,
                "all" => filter.tag_match = TagMatch::All,
                "jpg" | "jpeg" => filter.kind = KindFilter::JpegOnly,
                "raf" | "raw" => filter.kind = KindFilter::RawOnly,
                "pairs" | "both" => filter.kind = KindFilter::WithRaw,
                _ => {
                    if let Some(r) = parse_rating(&lowered) {
                        filter.rating = r;
                    } else if lowered.starts_with(|c: char| c.is_ascii_digit() || matches!(c, '>' | '<' | '=')) {
                        return None;
                    } else {
                        filter.tags.push(PhotoTag::named(word));
                    }
                }
            }
        }
        Some(filter)
    }
}

fn parse_rating(word: &str) -> Option<RatingFilter> {
    enum Mode {
        Exactly,
        AtLeast,
        AtMost,
    }
    let (mut mode, mut rest) = if let Some(s) = word.strip_prefix(">=") {
        (Mode::AtLeast, s)
    } else if let Some(s) = word.strip_prefix("<=") {
        (Mode::AtMost, s)
    } else if let Some(s) = word.strip_prefix('=') {
        (Mode::Exactly, s)
    } else {
        (Mode::Exactly, word)
    };

    let cleaned: String = rest.chars().filter(|&c| c != '*').collect();
    rest = cleaned.as_str();
    if let Some(s) = rest.strip_suffix('+') {
        mode = Mode::AtLeast;
        rest = s;
    } else if let Some(s) = rest.strip_suffix('-') {
        mode = Mode::AtMost;
        rest = s;
    }
    let value = rest.parse::<i32>().ok()?;
    if !(0..=5).contains(&value) {
        return None;
    }
    if value == 0 {
        return Some(RatingFilter::Unrated);
    }
    Some(match mode {
        Mode::Exactly => RatingFilter::Exactly(value),
        Mode::AtLeast => RatingFilter::AtLeast(value),
        Mode::AtMost => RatingFilter::AtMost(value),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tags::TagColor;

    #[test]
    fn parses_filter_words() {
        let f = PhotoFilter::parse(&["3+", "red", "green", "all", "pairs"]).unwrap();
        assert_eq!(f.rating, RatingFilter::AtLeast(3));
        assert_eq!(f.tag_match, TagMatch::All);
        assert_eq!(f.kind, KindFilter::WithRaw);
        assert_eq!(
            f.tags,
            vec![
                PhotoTag::new("Red", TagColor::Red),
                PhotoTag::new("Green", TagColor::Green),
            ]
        );
        assert_eq!(f.summary(), "★3+ · Red and Green · with RAF");
    }

    #[test]
    fn rejects_invalid_rating_word() {
        assert!(PhotoFilter::parse(&["9+"]).is_none());
    }
}
