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

/// Refuses a DeckLink shim unless this hardened engine is team-signed (Developer ID) and `path`
/// is signed by that same team, anchored at Apple. Ad-hoc is not a signing identity: anyone can
/// `codesign -s -`, so a hardened engine signed ad hoc refuses every shim rather than treating
/// ad-hoc as a match.
pub fn shim_signed_for_this_process(path: &Path) -> Result<(), &'static str> {
    let mine = team(&own_code().ok_or("this engine's own signature can't be read")?)
        .map_err(|()| "this engine's own signature can't be read")?;
    let Some(my_team) = mine else {
        return Err("this engine isn't signed by a team");
    };
    let theirs = static_code(path).ok_or("its signature can't be read")?;
    let requirement =
        team_requirement(&my_team).ok_or("this engine's team isn't a team id")?;
    if !valid(&theirs, Some(&requirement)) {
        return Err(
            "it isn't signed by the team that signed this engine, or was changed after it was signed",
        );
    }
    if team(&theirs).map_err(|()| "its signature can't be read")? != Some(my_team) {
        return Err("it isn't signed by the team that signed this engine");
    }
    Ok(())
}

/// Refuses `path` unless its signature is intact and comes from the team that signed this
/// process, anchored at Apple. A build signed ad hoc has no team to match, so it accepts only
/// code that is also intact and has no team. Used for the DeckLink host program beside the
/// engine; shims use [`shim_signed_for_this_process`], which never treats ad-hoc as a match.
pub fn signed_like_this_process(path: &Path) -> Result<(), &'static str> {
    let mine = team(&own_code().ok_or("this engine's own signature can't be read")?)
        .map_err(|()| "this engine's own signature can't be read")?;
    let theirs = static_code(path).ok_or("its signature can't be read")?;
    let requirement = match &mine {
        Some(team) => Some(team_requirement(team).ok_or("this engine's team isn't a team id")?),
        None => None,
    };
    if !valid(&theirs, requirement.as_ref()) {
        return Err(if mine.is_some() {
            "it isn't signed by the team that signed this engine, or was changed after it was signed"
        } else {
            "it isn't signed, or was changed after it was signed"
        });
    }
    if team(&theirs).map_err(|()| "its signature can't be read")? != mine {
        return Err("it isn't signed by the team that signed this engine");
    }
    Ok(())
}

fn team_requirement(team: &str) -> Option<CFType> {
    if team.len() != 10
        || !team
            .bytes()
            .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit())
    {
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
