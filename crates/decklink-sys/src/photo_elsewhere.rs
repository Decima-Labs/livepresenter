//! Off a Mac there is no `ImageIO` to decode a phone photo yet, so every photo reads as one this
//! process can't open and the engine refuses it rather than guess.

pub fn load_heif_decoder() {}

/// An opened JPEG or HEIF photo.
#[derive(Debug)]
pub struct Photo {
    /// Its width and height as shown, once its orientation is applied.
    pub width: u32,
    pub height: u32,
}

impl Photo {
    /// None: no decoder reads photos on this system yet.
    #[must_use]
    pub fn read(_bytes: &[u8]) -> Option<Self> {
        None
    }

    /// None: no decoder reads photos on this system yet.
    #[must_use]
    pub fn pixels(&self, _width: u32, _height: u32) -> Option<Vec<u8>> {
        None
    }
}
