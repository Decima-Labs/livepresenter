struct Place {
    rect: vec4<f32>,
    // x is how opaque the page is drawn.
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

@fragment
fn fs_main(corner: Corner) -> @location(0) vec4<f32> {
    let colour = textureSample(page, pick, corner.uv);
    return vec4<f32>(colour.rgb, colour.a * place.shade.x);
}
