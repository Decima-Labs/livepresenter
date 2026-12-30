pub fn load_heif_decoder() {}

#[derive(Debug)]
pub struct Photo {
    pub width: u32,
    pub height: u32,
}

impl Photo {
    #[must_use]
    pub fn read(_bytes: &[u8]) -> Option<Self> {
        None
    }

    #[must_use]
    pub fn pixels(&self, _width: u32, _height: u32) -> Option<Vec<u8>> {
        None
    }
}
