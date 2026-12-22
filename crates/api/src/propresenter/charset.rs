//! What the bytes in a slide's RTF stand for: each font in its table names a character set, and
//! `\ansicpg` names the one for the rest.

use std::collections::HashMap;

use encoding_rs::Encoding;

use crate::songselect::windows_1252;

/// The words one RTF document shows, as far as it's been read.
#[derive(Default)]
pub(super) struct Words {
    out: String,
    /// The bytes last shown and the font they're in, kept together as a character can take two.
    run: Vec<u8>,
    font: Option<i64>,
    /// The document's own character set, for a font that names none.
    page: Option<&'static Encoding>,
    fonts: HashMap<i64, &'static Encoding>,
    /// The font words are in until the document picks one.
    first_font: Option<i64>,
}

impl Words {
    /// Takes in a control word that picks a font or names a character set.
    pub fn control(&mut self, word: &str, number: Option<i64>, font: &mut Option<i64>) {
        match word {
            "f" => *font = number,
            "plain" => *font = None,
            "deff" => self.first_font = number,
            "ansicpg" => self.page = number.and_then(code_page),
            "fcharset" => {
                if let (Some(font), Some(set)) = (*font, number.and_then(charset)) {
                    self.fonts.insert(font, set);
                }
            }
            _ => {}
        }
    }

    pub fn byte(&mut self, font: Option<i64>, byte: u8) {
        if self.font != font {
            self.read_run();
            self.font = font;
        }
        self.run.push(byte);
    }

    pub fn shown(&mut self, c: char) {
        self.read_run();
        super::push(&mut self.out, c);
    }

    pub fn len(&self) -> usize {
        self.out.len() + self.run.len()
    }

    pub fn finish(mut self) -> String {
        self.read_run();
        self.out
    }

    /// Reads the run in its font's character set, or in Windows-1252 when it's none of that
    /// set's, so one stray byte loses no words.
    fn read_run(&mut self) {
        let run = std::mem::take(&mut self.run);
        let words = self
            .font
            .or(self.first_font)
            .and_then(|font| self.fonts.get(&font).copied())
            .or(self.page)
            .and_then(|set| set.decode_without_bom_handling_and_without_replacement(&run))
            .map_or_else(
                || run.iter().copied().map(windows_1252).collect(),
                std::borrow::Cow::into_owned,
            );
        words.chars().for_each(|c| super::push(&mut self.out, c));
    }
}

/// The encoding a font's `\fcharset` names.
fn charset(number: i64) -> Option<&'static Encoding> {
    Some(match number {
        0 => encoding_rs::WINDOWS_1252,
        77 => encoding_rs::MACINTOSH,
        128 => encoding_rs::SHIFT_JIS,
        129 => encoding_rs::EUC_KR,
        134 => encoding_rs::GBK,
        136 => encoding_rs::BIG5,
        161 => encoding_rs::WINDOWS_1253,
        162 => encoding_rs::WINDOWS_1254,
        163 => encoding_rs::WINDOWS_1258,
        177 => encoding_rs::WINDOWS_1255,
        178 => encoding_rs::WINDOWS_1256,
        186 => encoding_rs::WINDOWS_1257,
        204 => encoding_rs::WINDOWS_1251,
        222 => encoding_rs::WINDOWS_874,
        238 => encoding_rs::WINDOWS_1250,
        _ => return None,
    })
}

/// The encoding a document's `\ansicpg` names.
fn code_page(number: i64) -> Option<&'static Encoding> {
    Some(match number {
        932 => encoding_rs::SHIFT_JIS,
        936 => encoding_rs::GBK,
        949 => encoding_rs::EUC_KR,
        950 => encoding_rs::BIG5,
        10000 => encoding_rs::MACINTOSH,
        65001 => encoding_rs::UTF_8,
        number => return Encoding::for_label(format!("windows-{number}").as_bytes()),
    })
}
