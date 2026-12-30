//! macOS's own answer to whether this app may use the camera or the microphone. macOS ends a
//! program that asks without saying why it wants them, and keeps an answer it has given a
//! process, so the engine calls this only in a child process.

use std::sync::mpsc;

use block2::RcBlock;
use objc2::runtime::{AnyObject, Bool};
use objc2::{class, msg_send};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Device {
    Camera,
    Microphone,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Answer {
    Undecided,
    /// Turned off by whoever uses this Mac, or by whoever manages it.
    Blocked,
    Allowed,
}

#[allow(unsafe_code)]
#[link(name = "AVFoundation", kind = "framework")]
unsafe extern "C" {
    static AVMediaTypeVideo: *const AnyObject;
    static AVMediaTypeAudio: *const AnyObject;
}

impl Device {
    #[allow(unsafe_code)]
    fn media(self) -> *const AnyObject {
        match self {
            // SAFETY: a constant string AVFoundation sets before main and never changes.
            Self::Camera => unsafe { AVMediaTypeVideo },
            // SAFETY: as for the camera's.
            Self::Microphone => unsafe { AVMediaTypeAudio },
        }
    }

    #[must_use]
    #[allow(unsafe_code)]
    pub fn answer(self) -> Answer {
        let (capture, media) = (class!(AVCaptureDevice), self.media());
        // SAFETY: AVCaptureDevice has this class method, which takes a media type and returns an
        // NSInteger, and `media` is one of the two media types it takes.
        let status: isize = unsafe { msg_send![capture, authorizationStatusForMediaType: media] };
        match status {
            0 => Answer::Undecided,
            3 => Answer::Allowed,
            _ => Answer::Blocked,
        }
    }

    /// Has macOS ask whoever is at the Mac, if it hasn't yet, and waits for the answer.
    #[allow(unsafe_code)]
    pub fn ask(self) {
        let (answered, answer) = mpsc::channel();
        let block = RcBlock::new(move |_: Bool| {
            let _ = answered.send(());
        });
        let (capture, media) = (class!(AVCaptureDevice), self.media());
        // SAFETY: AVCaptureDevice has this class method, which takes a media type and a block
        // taking one BOOL. It copies the block, which owns all it uses, to call from any thread.
        unsafe {
            let () =
                msg_send![capture, requestAccessForMediaType: media, completionHandler: &*block];
        }
        let _ = answer.recv();
    }
}
