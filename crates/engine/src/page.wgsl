// Whether the page's texture and the target hold sRGB, so the shader sees linear light.
override srgb: bool = true;

struct Place {
    rect: vec4<f32>,
    // x is how opaque the page is drawn; y, z and w change its brightness, contrast and
    // saturation by that fraction, and are 0 on every page but a fitted output's.
    shade: vec4<f32>,
    // The part of the page's texture drawn: left, top, right and bottom.
    shown: vec4<f32>,
}

@group(0) @binding(0) var<uniform> place: Place;
@group(0) @binding(1) var page: texture_2d<f32>;
@group(0) @binding(2) var pick: sampler;

struct Corner {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
}

@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> Corner {
    let uv = vec2<f32>(f32(index & 1u), f32(index >> 1u));
    var corner: Corner;
    corner.position = vec4<f32>(
        mix(place.rect.x, place.rect.z, uv.x),
        mix(place.rect.y, place.rect.w, uv.y),
        0.0,
        1.0,
    );
    corner.uv = mix(place.shown.xy, place.shown.zw, uv);
    return corner;
}

fn encoded(linear: vec3<f32>) -> vec3<f32> {
    let c = clamp(linear, vec3<f32>(0.0), vec3<f32>(1.0));
    return select(1.055 * pow(c, vec3<f32>(1.0 / 2.4)) - 0.055, 12.92 * c, c <= vec3<f32>(0.0031308));
}

fn decoded(c: vec3<f32>) -> vec3<f32> {
    return select(pow((c + 0.055) / 1.055, vec3<f32>(2.4)), c / 12.92, c <= vec3<f32>(0.04045));
}

// Changes the colour as a CSS brightness, contrast then saturate filter does, on the colour as the
// screen shows it, so the app's preview of an output matches what the output draws.
fn adjusted(linear: vec3<f32>) -> vec3<f32> {
    var c = linear;
    if srgb {
        c = encoded(c);
    }
    let none = vec3<f32>(0.0);
    let full = vec3<f32>(1.0);
    c = clamp(c * (1.0 + place.shade.y), none, full);
    c = clamp((c - 0.5) * (1.0 + place.shade.z) + 0.5, none, full);
    let grey = dot(c, vec3<f32>(0.2126, 0.7152, 0.0722));
    c = clamp(mix(vec3<f32>(grey), c, 1.0 + place.shade.w), none, full);
    if srgb {
        c = decoded(c);
    }
    return c;
}

@fragment
fn fs_main(corner: Corner) -> @location(0) vec4<f32> {
    // Half a halving finer than the GPU picks, which would soften a picture shown a little smaller.
    let colour = textureSampleBias(page, pick, corner.uv, -0.5);
    var rgb = colour.rgb;
    if any(place.shade.yzw != vec3<f32>(0.0)) {
        rgb = adjusted(rgb);
    }
    return vec4<f32>(rgb, colour.a * place.shade.x);
}

// Premultiplied colour for a dissolve: both slides add into a cleared target so
// from*(1-p)+next*p without the dark mid-frame of stacking two source-over fades.
@fragment
fn fs_mix(corner: Corner) -> @location(0) vec4<f32> {
    let colour = textureSampleBias(page, pick, corner.uv, -0.5);
    var rgb = colour.rgb;
    if any(place.shade.yzw != vec3<f32>(0.0)) {
        rgb = adjusted(rgb);
    }
    let a = colour.a * place.shade.x;
    return vec4<f32>(rgb * a, a);
}
