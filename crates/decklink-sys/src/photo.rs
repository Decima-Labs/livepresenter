//! A phone photo, JPEG or HEIF, read by the Mac's own decoder, `ImageIO`. It reads a HEIF photo's
//! tiles and a photo's orientation itself and scales while it decodes, so a photo needs no
//! FFmpeg run at all. The photo is untrusted, so the engine calls this only in a child process.

use std::ffi::c_void;

use core_foundation::base::{CFType, CFTypeRef, TCFType};
use core_foundation::boolean::CFBoolean;
use core_foundation::data::{CFData, CFDataRef};
use core_foundation::dictionary::{CFDictionary, CFDictionaryRef};
use core_foundation::number::CFNumber;
use core_foundation::string::{CFString, CFStringRef};

/// The types `ImageIO` names a JPEG or HEIF photo by, whatever the file is called.
const PHOTO_TYPES: [&str; 3] = ["public.jpeg", "public.heic", "public.heif"];
const ALPHA_PREMULTIPLIED_LAST: u32 = 1;
const INTERPOLATION_HIGH: i32 = 3;
/// How `VideoToolbox` names HEVC, which a HEIF photo's tiles are stored in.
const HEVC: u32 = u32::from_be_bytes(*b"hvc1");

#[repr(C)]
struct Rect {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

#[allow(unsafe_code)]
#[link(name = "ImageIO", kind = "framework")]
unsafe extern "C" {
    fn CGImageSourceCreateWithData(data: CFDataRef, options: CFDictionaryRef) -> CFTypeRef;
    fn CGImageSourceGetType(source: CFTypeRef) -> CFStringRef;
    fn CGImageSourceCopyPropertiesAtIndex(
        source: CFTypeRef,
        index: usize,
        options: CFDictionaryRef,
    ) -> CFDictionaryRef;
    fn CGImageSourceCreateThumbnailAtIndex(
        source: CFTypeRef,
        index: usize,
        options: CFDictionaryRef,
    ) -> CFTypeRef;
    static kCGImageSourceShouldCache: CFStringRef;
    static kCGImageSourceShouldCacheImmediately: CFStringRef;
    static kCGImageSourceCreateThumbnailFromImageAlways: CFStringRef;
    static kCGImageSourceCreateThumbnailWithTransform: CFStringRef;
    static kCGImageSourceThumbnailMaxPixelSize: CFStringRef;
    static kCGImagePropertyPixelWidth: CFStringRef;
    static kCGImagePropertyPixelHeight: CFStringRef;
    static kCGImagePropertyOrientation: CFStringRef;
}

#[allow(unsafe_code)]
#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGColorSpaceCreateWithName(name: CFStringRef) -> CFTypeRef;
    fn CGBitmapContextCreate(
        data: *mut c_void,
        width: usize,
        height: usize,
        bits_per_component: usize,
        bytes_per_row: usize,
        space: CFTypeRef,
        bitmap_info: u32,
    ) -> CFTypeRef;
    fn CGContextSetInterpolationQuality(context: CFTypeRef, quality: i32);
    fn CGContextDrawImage(context: CFTypeRef, rect: Rect, image: CFTypeRef);
    static kCGColorSpaceSRGB: CFStringRef;
}

#[allow(unsafe_code)]
#[link(name = "VideoToolbox", kind = "framework")]
unsafe extern "C" {
    fn VTIsHardwareDecodeSupported(codec: u32) -> u8;
}

/// Loads the decoder a HEIF photo needs, so a process that then gives up opening files can still
/// read one. Without this its photo comes out blank, and `ImageIO` reports nothing.
pub fn load_heif_decoder() {
    #[allow(unsafe_code)]
    // SAFETY: the call takes a plain number and touches nothing of ours.
    let _ = unsafe { VTIsHardwareDecodeSupported(HEVC) };
}

/// An opened JPEG or HEIF photo.
#[derive(Debug)]
pub struct Photo {
    source: CFType,
    /// Its width and height as shown, once its orientation is applied.
    pub width: u32,
    pub height: u32,
}

impl Photo {
    /// Reads `bytes` if `ImageIO` takes them for a JPEG or HEIF photo, reading only its header;
    /// None for anything else, such as a PNG or a video.
    #[must_use]
    pub fn read(bytes: &[u8]) -> Option<Self> {
        let data = CFData::from_buffer(bytes);
        #[allow(unsafe_code)]
        // SAFETY: an ImageIO constant.
        let should_cache = unsafe { kCGImageSourceShouldCache };
        let options = dictionary(&[(key(should_cache), CFBoolean::false_value().as_CFType())]);
        #[allow(unsafe_code)]
        // SAFETY: `data` and `options` are live, and the source retains `data`; the call returns
        // a source we own, or null.
        let source = unsafe {
            CGImageSourceCreateWithData(data.as_concrete_TypeRef(), options.as_concrete_TypeRef())
        };
        let source = owned(source)?;
        #[allow(unsafe_code)]
        // SAFETY: `source` is a live image source; the type it returns is borrowed from it.
        let kind = unsafe { CGImageSourceGetType(source.as_CFTypeRef()) };
        if kind.is_null() {
            return None;
        }
        #[allow(unsafe_code)]
        // SAFETY: `kind` is a non-null CFString that `source` keeps alive, retained here.
        let kind = unsafe { CFString::wrap_under_get_rule(kind) }.to_string();
        if !PHOTO_TYPES.contains(&kind.as_str()) {
            return None;
        }
        #[allow(unsafe_code)]
        // SAFETY: `source` is live; the call returns a dictionary we own, or null.
        let properties = unsafe {
            CGImageSourceCopyPropertiesAtIndex(source.as_CFTypeRef(), 0, std::ptr::null())
        };
        if properties.is_null() {
            return None;
        }
        #[allow(unsafe_code)]
        // SAFETY: a Copy call returned this dictionary, so we own this one reference to it.
        let properties: CFDictionary<CFString, CFType> =
            unsafe { CFDictionary::wrap_under_create_rule(properties) };
        let number = |name: CFStringRef| {
            properties
                .find(key(name))
                .and_then(|value| value.downcast::<CFNumber>())
                .and_then(|value| value.to_i64())
        };
        #[allow(unsafe_code)]
        // SAFETY: ImageIO constants.
        let (width_key, height_key, orientation_key) = unsafe {
            (
                kCGImagePropertyPixelWidth,
                kCGImagePropertyPixelHeight,
                kCGImagePropertyOrientation,
            )
        };
        let width = u32::try_from(number(width_key)?).ok()?;
        let height = u32::try_from(number(height_key)?).ok()?;
        // Orientations 5 to 8 turn the picture a quarter.
        let turned = (5..=8).contains(&number(orientation_key).unwrap_or(1));
        let (width, height) = if turned {
            (height, width)
        } else {
            (width, height)
        };
        Some(Self {
            source,
            width,
            height,
        })
    }

    /// The photo as shown, scaled to `width` x `height` and turned the way it was taken, in
    /// sRGB as 8-bit RGBA rows; None if it can't be decoded.
    #[must_use]
    pub fn pixels(&self, width: u32, height: u32) -> Option<Vec<u8>> {
        let longest = CFNumber::from(i64::from(width.max(height)));
        let yes = CFBoolean::true_value().as_CFType();
        #[allow(unsafe_code)]
        // SAFETY: ImageIO constants.
        let (always, transform, most, immediately) = unsafe {
            (
                kCGImageSourceCreateThumbnailFromImageAlways,
                kCGImageSourceCreateThumbnailWithTransform,
                kCGImageSourceThumbnailMaxPixelSize,
                kCGImageSourceShouldCacheImmediately,
            )
        };
        let options = dictionary(&[
            (key(always), yes.clone()),
            (key(transform), yes.clone()),
            (key(most), longest.as_CFType()),
            (key(immediately), yes),
        ]);
        #[allow(unsafe_code)]
        // SAFETY: `self.source` and `options` are live; the call returns an image we own, or null.
        let image = unsafe {
            CGImageSourceCreateThumbnailAtIndex(
                self.source.as_CFTypeRef(),
                0,
                options.as_concrete_TypeRef(),
            )
        };
        let image = owned(image)?;
        draw(&image, width, height)
    }
}

/// `image` drawn over clear pixels at `width` x `height` in sRGB, as 8-bit RGBA rows; None when
/// nothing is drawn, which is all that shows its decoding failed.
fn draw(image: &CFType, width: u32, height: u32) -> Option<Vec<u8>> {
    let (w, h) = (usize::try_from(width).ok()?, usize::try_from(height).ok()?);
    let mut pixels = vec![0_u8; w.checked_mul(h)?.checked_mul(4)?];
    #[allow(unsafe_code)]
    // SAFETY: kCGColorSpaceSRGB is a constant CoreGraphics exports; the call returns a colour
    // space we own, or null.
    let space = owned(unsafe { CGColorSpaceCreateWithName(kCGColorSpaceSRGB) })?;
    #[allow(unsafe_code)]
    // SAFETY: `pixels` holds exactly `h` rows of `w * 4` bytes and outlives `context`, which is
    // dropped below before `pixels` is returned; `space` is live.
    let context = unsafe {
        CGBitmapContextCreate(
            pixels.as_mut_ptr().cast(),
            w,
            h,
            8,
            w * 4,
            space.as_CFTypeRef(),
            ALPHA_PREMULTIPLIED_LAST,
        )
    };
    let context = owned(context)?;
    #[allow(unsafe_code)]
    // SAFETY: `context` is a live bitmap context.
    unsafe {
        CGContextSetInterpolationQuality(context.as_CFTypeRef(), INTERPOLATION_HIGH);
    }
    let rect = Rect {
        x: 0.0,
        y: 0.0,
        width: f64::from(width),
        height: f64::from(height),
    };
    #[allow(unsafe_code)]
    // SAFETY: `context` and `image` are live, and the context draws only into `pixels`.
    unsafe {
        CGContextDrawImage(context.as_CFTypeRef(), rect, image.as_CFTypeRef());
    }
    drop(context);
    pixels.iter().any(|byte| *byte != 0).then_some(pixels)
}

fn key(name: CFStringRef) -> CFString {
    #[allow(unsafe_code)]
    // SAFETY: `name` is one of the framework's constant CFStrings, which live for the process.
    unsafe {
        CFString::wrap_under_get_rule(name)
    }
}

fn dictionary(pairs: &[(CFString, CFType)]) -> CFDictionary<CFString, CFType> {
    CFDictionary::from_CFType_pairs(pairs)
}

fn owned(object: CFTypeRef) -> Option<CFType> {
    if object.is_null() {
        return None;
    }
    #[allow(unsafe_code)]
    // SAFETY: a Create or Copy call returned `object`, so we own this one reference to it.
    Some(unsafe { CFType::wrap_under_create_rule(object) })
}
