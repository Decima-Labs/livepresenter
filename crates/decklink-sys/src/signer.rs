//! Library validation is off in a release so Blackmagic's framework loads, which would let any
//! library beside the engine load too. This checks code the engine is about to run is signed the
//! way the engine itself is.

use std::path::Path;

use core_foundation::base::{CFType, CFTypeRef, TCFType};
use core_foundation::dictionary::{CFDictionary, CFDictionaryRef};
use core_foundation::string::{CFString, CFStringRef};
use core_foundation::url::{CFURL, CFURLRef};

type OsStatus = i32;
const NO_ERR: OsStatus = 0;
const SIGNING_INFORMATION: u32 = 1 << 1;
const CHECK_ALL_ARCHITECTURES: u32 = 1;
const STRICT_VALIDATE: u32 = 1 << 4;

/// Verify-only seam: when set to a 10-character Apple team id, this process pretends it is
/// Developer ID / team-signed as a release is, and reads each other file's claimed team from a
/// sidecar `<path>.livepresenter-simulate-team` (this process's own binary claims the same team).
/// Real Gatekeeper / Developer ID checks still need Mac `pre-pr` with the signing certs for the
/// full green.
const SIMULATE_TEAM_SIGN_POLICY: &str = "LIVEPRESENTER_DECKLINK_SIMULATE_TEAM_SIGN_POLICY";
const SIMULATE_TEAM_SIDECAR: &str = "livepresenter-simulate-team";

#[allow(unsafe_code)]
#[link(name = "Security", kind = "framework")]
unsafe extern "C" {
    fn SecCodeCopySelf(flags: u32, code: *mut CFTypeRef) -> OsStatus;
    fn SecStaticCodeCreateWithPath(path: CFURLRef, flags: u32, code: *mut CFTypeRef) -> OsStatus;
    fn SecCodeCopySigningInformation(
        code: CFTypeRef,
        flags: u32,
        information: *mut CFDictionaryRef,
    ) -> OsStatus;
    fn SecRequirementCreateWithString(
        text: CFStringRef,
        flags: u32,
        requirement: *mut CFTypeRef,
    ) -> OsStatus;
    fn SecStaticCodeCheckValidity(code: CFTypeRef, flags: u32, requirement: CFTypeRef) -> OsStatus;
    static kSecCodeInfoTeamIdentifier: CFStringRef;
}

/// Refuses `path` unless its signature is intact and comes from the team that signed this
/// process, anchored at Apple. A build signed ad hoc has no team to match, so it accepts only
/// code that is also intact and has no team: a self-built copy runs, a tampered or other-team
/// library doesn't. With `LIVEPRESENTER_DECKLINK_SIMULATE_TEAM_SIGN_POLICY` set, the release
/// team-match policy runs against planted team ids instead of a Developer ID certificate.
pub fn signed_like_this_process(path: &Path) -> Result<(), &'static str> {
    let simulated = simulate_team_sign_policy();
    let mine = match &simulated {
        Some(team) => Some(team.clone()),
        None => team(&own_code().ok_or("this engine's own signature can't be read")?)
            .map_err(|()| "this engine's own signature can't be read")?,
    };
    let theirs = static_code(path).ok_or("its signature can't be read")?;
    // Simulated policy still needs an intact signature, but not a real Developer ID leaf: the
    // plant only has an ad-hoc signature. The team match below is what stands in for the cert.
    let requirement = match (&mine, simulated.is_some()) {
        (Some(team), false) => {
            Some(team_requirement(team).ok_or("this engine's team isn't a team id")?)
        }
        _ => None,
    };
    if !valid(&theirs, requirement.as_ref()) {
        return Err(if mine.is_some() {
            "it isn't signed by the team that signed this engine, or was changed after it was signed"
        } else {
            "it isn't signed, or was changed after it was signed"
        });
    }
    let claimed = match &simulated {
        Some(engine_team) => simulated_path_team(path, engine_team),
        None => team(&theirs).map_err(|()| "its signature can't be read")?,
    };
    if claimed != mine {
        return Err("it isn't signed by the team that signed this engine");
    }
    Ok(())
}

/// A team id planted for verify loops; None when the seam is unset or malformed.
fn simulate_team_sign_policy() -> Option<String> {
    let team = std::env::var(SIMULATE_TEAM_SIGN_POLICY).ok()?;
    parse_team_id(&team).then_some(team)
}

fn parse_team_id(team: &str) -> bool {
    team.len() == 10
        && team
            .bytes()
            .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit())
}

/// Under the simulate seam: this process's own binary claims the engine team; any other path
/// claims the team written beside it in `<path>.livepresenter-simulate-team`, or none (ad hoc).
fn simulated_path_team(path: &Path, engine_team: &str) -> Option<String> {
    if is_own_executable(path) {
        return Some(engine_team.to_owned());
    }
    let sidecar = {
        let mut name = path.as_os_str().to_owned();
        name.push(".");
        name.push(SIMULATE_TEAM_SIDECAR);
        Path::new(&name).to_path_buf()
    };
    let planted = std::fs::read_to_string(&sidecar).ok()?;
    let planted = planted.trim();
    parse_team_id(planted).then(|| planted.to_owned())
}

fn is_own_executable(path: &Path) -> bool {
    let Ok(mine) = std::env::current_exe() else {
        return false;
    };
    if path == mine {
        return true;
    }
    let Ok(path) = path.canonicalize() else {
        return false;
    };
    mine.canonicalize().is_ok_and(|mine| mine == path)
}

fn team_requirement(team: &str) -> Option<CFType> {
    if !parse_team_id(team) {
        return None;
    }
    let text = CFString::new(&format!(
        "anchor apple generic and certificate leaf[subject.OU] = \"{team}\""
    ));
    let mut requirement: CFTypeRef = std::ptr::null();
    #[allow(unsafe_code)]
    // SAFETY: `text` is a live CFString and `requirement` a writable pointer the call fills on
    // success with an object we then own.
    let status = unsafe {
        SecRequirementCreateWithString(text.as_concrete_TypeRef(), 0, &raw mut requirement)
    };
    owned(status, requirement)
}

fn own_code() -> Option<CFType> {
    let mut code: CFTypeRef = std::ptr::null();
    #[allow(unsafe_code)]
    // SAFETY: `code` is a writable pointer the call fills on success with an object we then own.
    let status = unsafe { SecCodeCopySelf(0, &raw mut code) };
    owned(status, code)
}

fn static_code(path: &Path) -> Option<CFType> {
    let url = CFURL::from_path(path, false)?;
    let mut code: CFTypeRef = std::ptr::null();
    #[allow(unsafe_code)]
    // SAFETY: `url` is a live CFURL and `code` a writable pointer the call fills on success with
    // an object we then own.
    let status =
        unsafe { SecStaticCodeCreateWithPath(url.as_concrete_TypeRef(), 0, &raw mut code) };
    owned(status, code)
}

fn valid(code: &CFType, requirement: Option<&CFType>) -> bool {
    let requirement = requirement.map_or(std::ptr::null(), TCFType::as_CFTypeRef);
    #[allow(unsafe_code)]
    // SAFETY: `code` is a live SecStaticCode and `requirement` a live SecRequirement or null.
    let status = unsafe {
        SecStaticCodeCheckValidity(
            code.as_CFTypeRef(),
            CHECK_ALL_ARCHITECTURES | STRICT_VALIDATE,
            requirement,
        )
    };
    status == NO_ERR
}

/// The team that signed `code`; None when it is signed ad hoc.
fn team(code: &CFType) -> Result<Option<String>, ()> {
    let mut information: CFDictionaryRef = std::ptr::null();
    #[allow(unsafe_code)]
    // SAFETY: `code` is a live SecCode or SecStaticCode, and `information` a writable pointer the
    // call fills on success with a dictionary we then own.
    let status = unsafe {
        SecCodeCopySigningInformation(
            code.as_CFTypeRef(),
            SIGNING_INFORMATION,
            &raw mut information,
        )
    };
    if status != NO_ERR || information.is_null() {
        return Err(());
    }
    #[allow(unsafe_code)]
    // SAFETY: the call above succeeded, so `information` is a dictionary we own exactly once.
    let information: CFDictionary<CFString, CFType> =
        unsafe { CFDictionary::wrap_under_create_rule(information) };
    #[allow(unsafe_code)]
    // SAFETY: kSecCodeInfoTeamIdentifier is a constant CFString Security exports.
    let key = unsafe { CFString::wrap_under_get_rule(kSecCodeInfoTeamIdentifier) };
    Ok(information
        .find(&key)
        .and_then(|value| value.downcast::<CFString>())
        .map(|team| team.to_string()))
}

fn owned(status: OsStatus, object: CFTypeRef) -> Option<CFType> {
    if status != NO_ERR || object.is_null() {
        return None;
    }
    #[allow(unsafe_code)]
    // SAFETY: a Create or Copy call succeeded, so we own this one reference to `object`.
    Some(unsafe { CFType::wrap_under_create_rule(object) })
}
