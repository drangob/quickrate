use crate::filter::PhotoFilter;
use crate::scanner::Photo;
use crate::tags::{PhotoTag, TagChange};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Command {
    Rate(i32),
    GoTo(PhotoTarget),
    Tag(TagChange),
    /// None opens the browser without changing its current filter.
    Browse(Option<PhotoFilter>),
    /// None opens the folder picker; Some(path) opens that folder directly.
    Open(Option<String>),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PhotoTarget {
    /// 1-based position matching the HUD.
    Number(usize),
    Name(String),
}

impl PhotoTarget {
    pub fn index_in(&self, photos: &[Photo]) -> Option<usize> {
        match self {
            Self::Number(n) => {
                if *n >= 1 && *n <= photos.len() {
                    Some(*n - 1)
                } else {
                    None
                }
            }
            Self::Name(query) => {
                let q = query.to_lowercase();
                photos
                    .iter()
                    .position(|p| p.name.to_lowercase() == q)
                    .or_else(|| photos.iter().position(|p| p.name.to_lowercase().contains(&q)))
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CommandKind {
    Rate,
    GoTo,
    Tag,
    Untag,
    Browse,
    Open,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CommandSpec {
    pub kind: CommandKind,
    pub name: &'static str,
    pub aliases: &'static [&'static str],
    pub usage: &'static str,
    pub summary: &'static str,
}

impl CommandSpec {
    pub fn keywords(&self) -> Vec<&'static str> {
        let mut out = vec![self.name];
        out.extend_from_slice(self.aliases);
        out
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CommandError {
    Empty,
    Unknown(String),
    Usage(&'static CommandSpec),
}

impl CommandError {
    pub fn message(&self) -> String {
        match self {
            Self::Empty => String::new(),
            Self::Unknown(word) => {
                format!("Unknown command “{word}”. Try rate, go to, tag, untag, browse or open.")
            }
            Self::Usage(spec) => format!("Usage: {}", spec.usage),
        }
    }
}

pub static SPECS: &[CommandSpec] = &[
    CommandSpec {
        kind: CommandKind::Rate,
        name: "rate",
        aliases: &["r"],
        usage: "rate <0–5>",
        summary: "Set the rating on this photo",
    },
    CommandSpec {
        kind: CommandKind::GoTo,
        name: "go to",
        aliases: &["goto", "go", "g"],
        usage: "go to <number or name>",
        summary: "Jump to a photo",
    },
    CommandSpec {
        kind: CommandKind::Tag,
        name: "tag",
        aliases: &["t"],
        usage: "tag <colour or name>…",
        summary: "Add tags to this photo",
    },
    CommandSpec {
        kind: CommandKind::Untag,
        name: "untag",
        aliases: &["ut"],
        usage: "untag [<colour or name>… | all]",
        summary: "Remove tags",
    },
    CommandSpec {
        kind: CommandKind::Browse,
        name: "browse",
        aliases: &["b", "filter", "f"],
        usage: "browse [3 | 3+ | 3-] [tags…] [any | all] [jpg | raf | pairs]",
        summary: "Show matching photos in the browser",
    },
    CommandSpec {
        kind: CommandKind::Open,
        name: "open",
        aliases: &["o"],
        usage: "open [path]",
        summary: "Open a folder or camera card",
    },
];

pub fn parse_command(input: &str) -> Result<Command, CommandError> {
    let text = normalise(input);
    if text.is_empty() {
        return Err(CommandError::Empty);
    }
    if let Ok(number) = text.parse::<usize>() {
        return Ok(Command::GoTo(PhotoTarget::Number(number)));
    }

    let Some((spec, argument)) = match_spec(&text) else {
        let first = text.split_whitespace().next().unwrap_or("").to_lowercase();
        return Err(CommandError::Unknown(first));
    };

    let words: Vec<&str> = argument.split_whitespace().collect();
    match spec.kind {
        CommandKind::Rate => {
            let Ok(rating) = argument.parse::<i32>() else {
                return Err(CommandError::Usage(spec));
            };
            if !(0..=5).contains(&rating) {
                return Err(CommandError::Usage(spec));
            }
            Ok(Command::Rate(rating))
        }
        CommandKind::GoTo => {
            if argument.is_empty() {
                return Err(CommandError::Usage(spec));
            }
            if let Ok(number) = argument.parse::<usize>() {
                Ok(Command::GoTo(PhotoTarget::Number(number)))
            } else {
                Ok(Command::GoTo(PhotoTarget::Name(argument)))
            }
        }
        CommandKind::Tag => {
            if words.is_empty() {
                return Err(CommandError::Usage(spec));
            }
            Ok(Command::Tag(TagChange::Add(
                words.into_iter().map(PhotoTag::named).collect(),
            )))
        }
        CommandKind::Untag => {
            if words.is_empty()
                || (words.len() == 1 && words[0].eq_ignore_ascii_case("all"))
            {
                return Ok(Command::Tag(TagChange::Clear));
            }
            Ok(Command::Tag(TagChange::Remove(
                words.into_iter().map(PhotoTag::named).collect(),
            )))
        }
        CommandKind::Browse => {
            if words.is_empty() {
                return Ok(Command::Browse(None));
            }
            if words.len() == 1 && words[0].eq_ignore_ascii_case("reset") {
                return Ok(Command::Browse(Some(PhotoFilter::default())));
            }
            PhotoFilter::parse(&words)
                .map(|f| Command::Browse(Some(f)))
                .ok_or(CommandError::Usage(spec))
        }
        CommandKind::Open => {
            if argument.is_empty() {
                Ok(Command::Open(None))
            } else {
                Ok(Command::Open(Some(argument)))
            }
        }
    }
}

pub fn suggestions(input: &str) -> Vec<&'static CommandSpec> {
    let text = normalise(input).to_lowercase();
    if text.is_empty() {
        return SPECS.iter().collect();
    }
    if text.parse::<usize>().is_ok() {
        return SPECS
            .iter()
            .filter(|s| s.kind == CommandKind::GoTo)
            .collect();
    }
    SPECS
        .iter()
        .filter(|spec| {
            spec.keywords().iter().any(|kw| {
                kw.starts_with(&text)
                    || text
                        .strip_prefix(kw)
                        .is_some_and(|rest| rest.starts_with(' '))
            })
        })
        .collect()
}

fn normalise(input: &str) -> String {
    input.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn match_spec(text: &str) -> Option<(&'static CommandSpec, String)> {
    let lowered = text.to_lowercase();
    let mut best: Option<(&'static CommandSpec, &'static str)> = None;
    for spec in SPECS {
        for kw in spec.keywords() {
            let matches = lowered == kw
                || lowered
                    .strip_prefix(kw)
                    .is_some_and(|rest| rest.starts_with(' '));
            if matches && best.map_or(true, |(_, prev)| kw.len() > prev.len()) {
                best = Some((spec, kw));
            }
        }
    }
    let (spec, kw) = best?;
    let arg = text[kw.len()..].trim().to_string();
    Some((spec, arg))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::filter::RatingFilter;
    use crate::tags::TagColor;

    #[test]
    fn parses_core_commands() {
        assert_eq!(parse_command("r 4"), Ok(Command::Rate(4)));
        assert_eq!(
            parse_command("120"),
            Ok(Command::GoTo(PhotoTarget::Number(120)))
        );
        assert_eq!(
            parse_command("go to DSCF1401"),
            Ok(Command::GoTo(PhotoTarget::Name("DSCF1401".into())))
        );
        assert_eq!(
            parse_command("t green keeper"),
            Ok(Command::Tag(TagChange::Add(vec![
                PhotoTag::new("Green", TagColor::Green),
                PhotoTag::new("keeper", TagColor::None),
            ])))
        );
        assert_eq!(parse_command("ut"), Ok(Command::Tag(TagChange::Clear)));
        assert_eq!(
            parse_command("f 3+ red"),
            Ok(Command::Browse(Some(PhotoFilter {
                rating: RatingFilter::AtLeast(3),
                tags: vec![PhotoTag::new("Red", TagColor::Red)],
                ..PhotoFilter::default()
            })))
        );
        assert_eq!(parse_command("open"), Ok(Command::Open(None)));
        assert_eq!(
            parse_command("o /tmp/photos"),
            Ok(Command::Open(Some("/tmp/photos".into())))
        );
    }
}
