#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Device {
    Camera,
    Microphone,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Answer {
    Undecided,
    Blocked,
    Allowed,
}

impl Device {
    #[must_use]
    pub fn answer(self) -> Answer {
        Answer::Allowed
    }

    pub fn ask(self) {}
}
