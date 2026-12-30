//! The 66 books in canon order, with the names references show them by.

use livepresenter_api::library::Book;
use unicode_normalization::UnicodeNormalization;

pub struct BookInfo {
    pub book: Book,
    /// How a reference shows it, such as "1 Corinthians".
    pub name: &'static str,
}

macro_rules! canon {
    ($($book:ident $name:literal;)*) => {
        pub const CANON: &[BookInfo] = &[$(BookInfo {
            book: Book::$book,
            name: $name,
        }),*];
    };
}

canon! {
    Gen "Genesis";
    Exod "Exodus";
    Lev "Leviticus";
    Num "Numbers";
    Deut "Deuteronomy";
    Josh "Joshua";
    Judg "Judges";
    Ruth "Ruth";
    Sam1 "1 Samuel";
    Sam2 "2 Samuel";
    Kgs1 "1 Kings";
    Kgs2 "2 Kings";
    Chr1 "1 Chronicles";
    Chr2 "2 Chronicles";
    Ezra "Ezra";
    Neh "Nehemiah";
    Esth "Esther";
    Job "Job";
    Ps "Psalm";
    Prov "Proverbs";
    Eccl "Ecclesiastes";
    Song "Song of Songs";
    Isa "Isaiah";
    Jer "Jeremiah";
    Lam "Lamentations";
    Ezek "Ezekiel";
    Dan "Daniel";
    Hos "Hosea";
    Joel "Joel";
    Amos "Amos";
    Obad "Obadiah";
    Jonah "Jonah";
    Mic "Micah";
    Nah "Nahum";
    Hab "Habakkuk";
    Zeph "Zephaniah";
    Hag "Haggai";
    Zech "Zechariah";
    Mal "Malachi";
    Matt "Matthew";
    Mark "Mark";
    Luke "Luke";
    John "John";
    Acts "Acts";
    Rom "Romans";
    Cor1 "1 Corinthians";
    Cor2 "2 Corinthians";
    Gal "Galatians";
    Eph "Ephesians";
    Phil "Philippians";
    Col "Colossians";
    Thess1 "1 Thessalonians";
    Thess2 "2 Thessalonians";
    Tim1 "1 Timothy";
    Tim2 "2 Timothy";
    Titus "Titus";
    Phlm "Philemon";
    Heb "Hebrews";
    Jas "James";
    Pet1 "1 Peter";
    Pet2 "2 Peter";
    John1 "1 John";
    John2 "2 John";
    John3 "3 John";
    Jude "Jude";
    Rev "Revelation";
}

/// The book's place in the canon, counting from 0.
pub fn index(book: Book) -> usize {
    CANON
        .iter()
        .position(|info| info.book == book)
        .unwrap_or_default()
}

/// How a reference shows the book, such as "1 Corinthians".
pub fn name(book: Book) -> &'static str {
    CANON
        .iter()
        .find(|info| info.book == book)
        .map_or("", |info| info.name)
}

/// USFM's `\id` codes, in canon order.
const USFM_CODES: [&str; 66] = [
    "GEN", "EXO", "LEV", "NUM", "DEU", "JOS", "JDG", "RUT", "1SA", "2SA", "1KI", "2KI", "1CH",
    "2CH", "EZR", "NEH", "EST", "JOB", "PSA", "PRO", "ECC", "SNG", "ISA", "JER", "LAM", "EZK",
    "DAN", "HOS", "JOL", "AMO", "OBA", "JON", "MIC", "NAM", "HAB", "ZEP", "HAG", "ZEC", "MAL",
    "MAT", "MRK", "LUK", "JHN", "ACT", "ROM", "1CO", "2CO", "GAL", "EPH", "PHP", "COL", "1TH",
    "2TH", "1TI", "2TI", "TIT", "PHM", "HEB", "JAS", "1PE", "2PE", "1JN", "2JN", "3JN", "JUD",
    "REV",
];

pub fn by_usfm(code: &str) -> Option<Book> {
    let at = USFM_CODES
        .iter()
        .position(|usfm| usfm.eq_ignore_ascii_case(code))?;
    CANON.get(at).map(|info| info.book)
}

/// OSIS's book names, as in `osisID="Gen.1.1"`, in canon order.
const OSIS_CODES: [&str; 66] = [
    "Gen", "Exod", "Lev", "Num", "Deut", "Josh", "Judg", "Ruth", "1Sam", "2Sam", "1Kgs", "2Kgs",
    "1Chr", "2Chr", "Ezra", "Neh", "Esth", "Job", "Ps", "Prov", "Eccl", "Song", "Isa", "Jer",
    "Lam", "Ezek", "Dan", "Hos", "Joel", "Amos", "Obad", "Jonah", "Mic", "Nah", "Hab", "Zeph",
    "Hag", "Zech", "Mal", "Matt", "Mark", "Luke", "John", "Acts", "Rom", "1Cor", "2Cor", "Gal",
    "Eph", "Phil", "Col", "1Thess", "2Thess", "1Tim", "2Tim", "Titus", "Phlm", "Heb", "Jas",
    "1Pet", "2Pet", "1John", "2John", "3John", "Jude", "Rev",
];

pub fn by_osis(code: &str) -> Option<Book> {
    let at = OSIS_CODES.iter().position(|osis| *osis == code)?;
    CANON.get(at).map(|info| info.book)
}

/// Zefania numbers the books from 1 in canon order; it numbers others from 67.
pub fn by_number(number: u16) -> Option<Book> {
    let at = usize::from(number).checked_sub(1)?;
    CANON.get(at).map(|info| info.book)
}

/// Other ways people write each book, in canon order: lowercase, without spaces or full stops.
const ALIASES: [&[&str]; 66] = [
    &["ge", "gn"],
    &["ex", "exo"],
    &["le", "lv"],
    &["nu", "nm", "nb"],
    &["dt", "de"],
    &["jsh"],
    &["jg", "jdgs"],
    &["ru", "rth"],
    &["1sm", "1s", "isamuel", "firstsamuel"],
    &["2sm", "2s", "iisamuel", "secondsamuel"],
    &["1k", "1kin", "ikings", "firstkings"],
    &["2k", "2kin", "iikings", "secondkings"],
    &["1chron", "ichronicles", "firstchronicles"],
    &["2chron", "iichronicles", "secondchronicles"],
    &["ezr"],
    &["ne"],
    &["es"],
    &["jb"],
    &["psalms", "psa", "pss", "psm", "pslm"],
    &["pr", "prv"],
    &["ec", "eccles", "qoh", "qoheleth"],
    &["songofsolomon", "songofsol", "sos", "so", "canticles", "sg"],
    &["is"],
    &["je", "jr"],
    &["la"],
    &["eze", "ezk"],
    &["da", "dn"],
    &["ho"],
    &["jl", "jol"],
    &["am"],
    &["ob", "oba"],
    &["jnh", "jon"],
    &["mi"],
    &["na", "nam"],
    &["hb"],
    &["zep", "zp"],
    &["hg"],
    &["zec", "zc"],
    &["ml"],
    &["mt", "mat"],
    &["mk", "mr", "mrk"],
    &["lk", "luk"],
    &["jn", "jhn", "joh"],
    &["ac", "act"],
    &["ro", "rm"],
    &["1co", "icorinthians", "firstcorinthians"],
    &["2co", "iicorinthians", "secondcorinthians"],
    &["ga"],
    &["ephes"],
    &["php", "pp", "philip"],
    &["co"],
    &["1th", "1thes", "ithessalonians", "firstthessalonians"],
    &["2th", "2thes", "iithessalonians", "secondthessalonians"],
    &["1ti", "itimothy", "firsttimothy"],
    &["2ti", "iitimothy", "secondtimothy"],
    &["tit", "ti"],
    &["phm", "philem"],
    &["he"],
    &["jm", "jam"],
    &["1pe", "1pt", "1p", "ipeter", "firstpeter"],
    &["2pe", "2pt", "2p", "iipeter", "secondpeter"],
    &["1jn", "1jo", "1j", "ijohn", "firstjohn"],
    &["2jn", "2jo", "2j", "iijohn", "secondjohn"],
    &["3jn", "3jo", "3j", "iiijohn", "thirdjohn"],
    &["jud", "jd"],
    &["re", "rv", "revelations", "apocalypse"],
];

/// The short names Korean churches write the books by, as in 요 3:16, in canon order.
const KOREAN_SHORT: [&str; 66] = [
    "창", "출", "레", "민", "신", "수", "삿", "룻", "삼상", "삼하", "왕상", "왕하", "대상", "대하",
    "스", "느", "에", "욥", "시", "잠", "전", "아", "사", "렘", "애", "겔", "단", "호", "욜", "암",
    "옵", "욘", "미", "나", "합", "습", "학", "슥", "말", "마", "막", "눅", "요", "행", "롬",
    "고전", "고후", "갈", "엡", "빌", "골", "살전", "살후", "딤전", "딤후", "딛", "몬", "히", "약",
    "벧전", "벧후", "요일", "요이", "요삼", "유", "계",
];

/// A name lowercased, without spaces, full stops or accents, so "1 Corintios", "1corintios" and
/// "Génesis", "genesis" match.
fn squash(text: &str) -> String {
    text.nfkd()
        .filter(|&c| {
            !c.is_whitespace() && c != '.' && !unicode_normalization::char::is_combining_mark(c)
        })
        .flat_map(char::to_lowercase)
        .nfc()
        .collect()
}

/// Finds a book by any name people write it with: "1 Cor", "Jn", "Song of Solomon", "psalms",
/// "1st John", "I Jn", "요", or one of the names `local` holds for each book in canon order, such as
/// a translation's own "Juan". Of names that only start a book's, one that starts just one book
/// finds it.
pub fn by_name(name: &str, local: &[&[Box<str>]]) -> Option<Book> {
    let wanted = squash(name);
    // Read before the English names, so "I Sa" is 1 Samuel and not Isaiah, but after the
    // translation's own, such as an Italian "I Re".
    CANON
        .iter()
        .zip(local)
        .find(|(_, names)| names.iter().any(|local| squash(local) == wanted))
        .map(|(info, _)| info.book)
        .or_else(|| find(&counted(name)?, local))
        .or_else(|| find(name, local))
}

/// The name with a first word that counts, such as the "I" of "I Cor" or "Second", as a digit.
fn counted(name: &str) -> Option<String> {
    let (count, rest) = name.trim().split_once([' ', '.'])?;
    let digit = match count.to_lowercase().as_str() {
        "i" | "first" => '1',
        "ii" | "second" => '2',
        "iii" | "third" => '3',
        _ => return None,
    };
    Some(format!("{digit}{rest}"))
}

/// Whether the name is one people write the book by in English, letter for letter, as "Psalms" and
/// "1 Samuel" are and the Spanish "Génesis" and "Rut" aren't.
pub fn is_english(book: Book, written: &str) -> bool {
    let written: String = written
        .nfc()
        .filter(|&c| !c.is_whitespace() && c != '.')
        .flat_map(char::to_lowercase)
        .collect();
    let at = index(book);
    squash(name(book)) == written
        || OSIS_CODES
            .get(at)
            .is_some_and(|code| code.eq_ignore_ascii_case(&written))
        || ALIASES
            .get(at)
            .is_some_and(|aliases| aliases.contains(&written.as_str()))
}

fn find(name: &str, local: &[&[Box<str>]]) -> Option<Book> {
    let local_names = |at: usize| local.get(at).copied().unwrap_or_default().iter();
    let mut wanted = squash(name);
    for (ordinal, digit) in [("1st", "1"), ("2nd", "2"), ("3rd", "3")] {
        if let Some(rest) = wanted.strip_prefix(ordinal) {
            wanted = format!("{digit}{rest}");
        }
    }
    if wanted.is_empty() {
        return None;
    }
    let exact = (0..CANON.len())
        .find(|&at| local_names(at).any(|local| squash(local) == wanted))
        .or_else(|| {
            (0..CANON.len()).find(|&at| {
                CANON
                    .get(at)
                    .is_some_and(|info| squash(info.name) == wanted)
                    || USFM_CODES
                        .get(at)
                        .is_some_and(|code| code.eq_ignore_ascii_case(&wanted))
                    || OSIS_CODES
                        .get(at)
                        .is_some_and(|code| code.eq_ignore_ascii_case(&wanted))
                    || ALIASES
                        .get(at)
                        .is_some_and(|aliases| aliases.contains(&wanted.as_str()))
                    || KOREAN_SHORT.get(at).is_some_and(|short| *short == wanted)
            })
        });
    let at = exact.or_else(|| {
        let mut starts = (0..CANON.len()).filter(|&at| {
            wanted.chars().count() >= 3
                && (CANON
                    .get(at)
                    .is_some_and(|info| squash(info.name).starts_with(&wanted))
                    || local_names(at).any(|local| squash(local).starts_with(&wanted)))
        });
        match (starts.next(), starts.next()) {
            (Some(only), None) => Some(only),
            _ => None,
        }
    })?;
    CANON.get(at).map(|info| info.book)
}

/// Whether the book has one chapter, so "Jude 3" means its third verse.
pub fn has_one_chapter(book: Book) -> bool {
    matches!(
        book,
        Book::Obad | Book::Phlm | Book::John2 | Book::John3 | Book::Jude
    )
}
