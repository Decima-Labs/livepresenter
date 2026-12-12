#[cfg(target_os = "macos")]
pub const THIS_COMPUTER: &str = "this Mac";
#[cfg(not(target_os = "macos"))]
pub const THIS_COMPUTER: &str = "this computer";

#[cfg(target_os = "macos")]
pub const FILES_APP: &str = "Finder";
#[cfg(not(target_os = "macos"))]
pub const FILES_APP: &str = "your files";
