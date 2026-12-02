use unicode_normalization::UnicodeNormalization;
use unicode_properties::{GeneralCategory, GeneralCategoryGroup, UnicodeGeneralCategory};

/// The UTS #39 skeleton of a name, after folding width, font style, case and marks, so a name
/// that only looks like another, such as one with a Cyrillic a, compares equal to it.
#[must_use]
pub fn looks(name: &str) -> String {
    let fold = |text: &str| -> String {
        text.nfkd()
            .flat_map(char::to_lowercase)
            .filter(|c| {
                c.general_category_group() != GeneralCategoryGroup::Mark
                    && c.general_category() != GeneralCategory::ModifierLetter
            })
            .collect()
    };
    fold(&unicode_security::skeleton(&fold(name)).collect::<String>())
}
