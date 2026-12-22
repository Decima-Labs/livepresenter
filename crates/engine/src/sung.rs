//! Following the lyrics: which slide of the live song the lead vocal is singing now, from the
//! last few words the speech model heard, so the live slide moves as the singer does.

/// How many of the last words heard are matched against each slide.
const TAIL: usize = 5;
/// How many of those must be sung in a row as the next slide has them before it goes live.
pub const NEED: usize = 3;
/// How many any other slide needs, since a move there is more often a mistake.
const NEED_ELSEWHERE: usize = 4;
/// How many words in a row must be other than [`SMALL`] ones.
const TELLING: usize = 2;

/// Small words that appear in too many songs to tell them apart.
pub const SMALL: &[&str] = &[
    "a", "an", "the", "and", "or", "but", "of", "to", "in", "on", "at", "for", "is", "am", "are",
    "was", "were", "be", "been", "being", "i", "you", "he", "she", "we", "they", "it", "my",
    "your", "our", "me", "him", "her", "us", "them", "this", "that", "with", "from", "as", "by",
    "not", "so", "if", "oh", "o", "do", "does", "did", "have", "has", "had", "will", "would",
    "can", "could", "shall", "should", "may", "might", "all", "no", "yes", "how", "like", "when",
    "then", "than", "there", "here", "what", "which", "who", "whom", "whose", "these", "those",
    "into", "over", "upon", "unto", "very", "just", "only", "also", "even", "much", "such", "each",
    "more", "most", "some", "any", "own", "same", "other", "too", "out", "off", "down", "about",
    "after", "before", "through", "between", "under", "again", "once", "lord", "god", "jesus",
    "christ",
];

/// The slide to put up in place of the `live` one, if any. `slides` gives each slide's words, as
/// [`crate::words::folded`] gives them, and whether it is switched off. The slide that holds the
/// most of the last words `heard` in a row wins, looking first at the slides after the live one,
/// then those before it, so a chorus sung again goes to its next place. It goes up only when it
/// holds enough of them, and more than the live slide does. The next slide also goes up once all of
/// it is sung, as "Lord, I need You" has too few telling words to pass otherwise.
pub fn sung_slide(slides: &[(Vec<String>, bool)], live: usize, heard: &[String]) -> Option<usize> {
    let tail = heard
        .get(heard.len().saturating_sub(TAIL)..)
        .unwrap_or_default();
    let held = |at: usize| {
        slides.get(at).map_or(0, |(words, _)| {
            (NEED..=TAIL)
                .rev()
                .find(|&count| in_a_row(tail, words, count))
                .unwrap_or(0)
        })
    };
    let whole = |at: usize| {
        slides
            .get(at)
            .map(|(words, _)| words)
            .filter(|words| words.len() >= NEED && has(tail, words))
            .filter(|words| !slides.get(live).is_some_and(|(up, _)| has(up, words)))
            .map_or(0, Vec::len)
    };
    let on = |at: &usize| slides.get(*at).is_some_and(|(_, off)| !off);
    let after = live.saturating_add(1)..slides.len();
    let next = after.clone().find(on);
    let mut most = held(live);
    let mut best = None;
    for at in after.chain((0..live.min(slides.len())).rev()).filter(on) {
        let (count, need) = if Some(at) == next {
            (held(at).max(whole(at)), NEED)
        } else {
            (held(at), NEED_ELSEWHERE)
        };
        if count >= need && count > most {
            most = count;
            best = Some(at);
        }
    }
    best
}

/// Whether `line` is in `words`, one word after another.
fn has(words: &[String], line: &[String]) -> bool {
    words.windows(line.len()).any(|run| run == line)
}

/// Whether `count` of the words `heard`, one after another, are in `words` just so, or are `words`
/// over and over when they are fewer than [`NEED`], as in "Hallelujah". Prayer and talk share a
/// song's words but not its lines, so at least [`TELLING`] must be more than small words, unless
/// there are as many as [`TAIL`].
pub fn in_a_row(heard: &[String], words: &[String], count: usize) -> bool {
    let telling = |run: &[String]| {
        run.iter()
            .filter(|word| !SMALL.contains(&word.as_str()))
            .count()
    };
    let over_and_over =
        |run: &[String]| words.len() < NEED && words.iter().cycle().take(count).eq(run);
    heard.windows(count).any(|run| {
        (count >= TAIL || telling(run) >= TELLING) && (has(words, run) || over_and_over(run))
    })
}
