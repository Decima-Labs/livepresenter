use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use livepresenter_api::{NdiRuntime, NdiStatus};
use livepresenter_decklink_sys::ndi as sys;

pub const LIBRARY_ENV: &str = "LIVEPRESENTER_NDI_LIBRARY";
const LOADING: &str = "the NDI runtime is still loading";

/// NDI output. The runtime loads on its own thread, so one that hangs while starting holds only
/// that thread and the status says it is still loading.
#[derive(Debug)]
pub struct Ndi {
    runtime: Arc<Mutex<NdiRuntime>>,
}

impl Ndi {
    pub fn start() -> Self {
        let runtime = Arc::new(Mutex::new(NdiRuntime {
            available: false,
            version: None,
            problem: Some(LOADING.into()),
            install_url: sys::RUNTIME_DOWNLOAD.into(),
        }));
        let shared = Arc::clone(&runtime);
        let started = std::thread::Builder::new()
            .name("ndi".into())
            .spawn(move || {
                let described = describe(load());
                *lock(&shared) = described;
            });
        if let Err(error) = started {
            tracing::warn!(%error, "NDI output is off: no thread to load the runtime on");
            lock(&runtime).problem = Some("NDI output is off; see the engine log".into());
        }
        Self { runtime }
    }

    pub fn status(&self) -> NdiStatus {
        NdiStatus {
            runtime: lock(&self.runtime).clone(),
            notice: sys::TRADEMARK.into(),
            about_url: sys::ABOUT_LINK.into(),
        }
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

/// The runtime the operator named, else the first where NDI's installers put it.
fn load() -> Result<sys::Ndi, sys::NdiError> {
    let loaded = match std::env::var_os(LIBRARY_ENV).filter(|path| !path.is_empty()) {
        Some(path) => sys::Ndi::load(&PathBuf::from(path)),
        None => sys::Ndi::find(&sys::Ndi::installed_paths()),
    };
    match &loaded {
        Ok(ndi) => tracing::info!(
            runtime = %ndi.path().display(),
            version = ndi.version(),
            "NDI runtime loaded"
        ),
        Err(sys::NdiError::Missing) => {
            tracing::info!("NDI output is off: {}", sys::NdiError::Missing);
        }
        Err(error) => tracing::warn!(%error, "NDI output is off"),
    }
    loaded
}

fn describe(loaded: Result<sys::Ndi, sys::NdiError>) -> NdiRuntime {
    let (version, problem) = match loaded {
        Ok(ndi) => (Some(ndi.version().to_owned()), None),
        Err(error) => (None, Some(error.to_string())),
    };
    NdiRuntime {
        available: problem.is_none(),
        version,
        problem,
        install_url: sys::RUNTIME_DOWNLOAD.into(),
    }
}
