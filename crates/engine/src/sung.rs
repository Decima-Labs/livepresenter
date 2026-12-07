//! Following the lyrics: which slide of the live song the lead vocal is singing now, from the
//! last few words the speech model heard, so the live slide moves as the singer does.

/// How many of the last words heard are matched against each slide.
const TAIL: usize = 5;
/// How many of those a slide must hold before it goes live.
const NEED: usize = 3;

/// The slide to put up in place of the `live` one, if any. `slides` gives each slide's words, as
/// [`crate::words::folded`] gives them, and whether it is switched off. The slide that holds most
/// of the last words `heard` wins, looking first at the slides after
/// the live one, then those before it, so a chorus sung again goes to its next place. It goes up
/// only when it holds at least [`NEED`] of them and more than the live slide does.
pub fn sung_slide(slides: &[(Vec<String>, bool)], live: usize, heard: &[String]) -> Option<usize> {
    let tail = heard
        .get(heard.len().saturating_sub(TAIL)..)
        .unwrap_or_default();
    let held = |at: usize| slides.get(at).map_or(0, |(words, _)| in_slide(tail, words));
    let here = held(live);
    let mut best: Option<(usize, usize)> = None;
    for at in (live.saturating_add(1)..slides.len()).chain((0..live.min(slides.len())).rev()) {
        if slides.get(at).is_some_and(|(_, off)| *off) {
            continue;
        }
        let count = held(at);
        if best.is_none_or(|(most, _)| count > most) {
            best = Some((count, at));
        }
    }
    best.filter(|(count, _)| *count >= NEED && *count > here)
        .map(|(_, at)| at)
}

/// How many of `sung` appear somewhere in `words`.
fn in_slide(sung: &[String], words: &[String]) -> usize {
    sung.iter().filter(|word| words.contains(word)).count()
}
