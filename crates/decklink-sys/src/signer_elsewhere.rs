use std::path::Path;

pub fn signed_like_this_process(_path: &Path) -> Result<(), &'static str> {
    Err("code signatures aren't checked on this system yet, so it isn't loaded")
}

pub fn team_signed() -> bool {
    false
}
