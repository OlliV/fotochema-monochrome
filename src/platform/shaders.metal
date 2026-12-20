#include <metal_stdlib>
using namespace metal;

// ---- picture ----------------------------------------------------------------

struct ImageView {
    float4 view, to_source_x, to_source_y, crop, background, lens_center, lens_k, film_center, film_k, film_r;
    float outside, nearest, undistort, overlay;
    float2 mask_scale;
    float mask_count, split;
};
struct Screen { float2 size; float scale; float pad; };
struct ImageOut { float4 position [[position]]; float2 point; };

vertex ImageOut image_vertex(uint id [[vertex_id]], constant ImageView &v [[buffer(0)]], constant Screen &s [[buffer(1)]]) {
    float2 corner = float2(id & 1, id >> 1);
    ImageOut o;
    o.point = mix(v.view.xy, v.view.zw, corner);
    o.position = float4(o.point / s.size * float2(2, -2) + float2(-1, 1), 0, 1);
    return o;
}

// Must match geometry.Warp.
static float2 undistort(constant ImageView &v, float2 uv) {
    float2 size = v.lens_center.zw, center = v.lens_center.xy;
    if (v.film_r.z > 0.5) {
        float2 p = (uv * size - v.film_center.zw) * v.film_k.w + v.film_center.zw - v.film_center.xy;
        float s2 = min(dot(p, p) * v.film_r.x, v.film_r.y);
        uv = (v.film_center.xy + p * (1 + s2 * (v.film_k.x + s2 * (v.film_k.y + s2 * v.film_k.z)))) / size;
    }
    if (v.undistort < 0.5) return uv;
    float2 q = (uv - 0.5) * size * v.lens_k.w + size * 0.5 - center;
    float r2 = dot(q, q) * 4 / dot(size, size);
    return (center + q * (1 + r2 * (v.lens_k.x + r2 * (v.lens_k.y + r2 * v.lens_k.z)))) / size;
}

// Must match tone.Lut in tone.zig.
constant float lut_min = -20, lut_max = 2;
constant int lut_size = 4096;

// Must match masks.Curves in masks.zig.
static float tone(constant float *lut, float transmittance, texture2d_array<float> masks, float2 at, int count) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float f = (log2(max(transmittance, 1e-7)) - lut_min) / (lut_max - lut_min);
    f = clamp(f, 0.0f, 1.0f) * (lut_size - 1);
    int i = min(int(f), lut_size - 2);
    float plain = mix(lut[i], lut[i + 1], f - i), v = plain;
    for (int m = 0; m < count; m++) {
        lut += lut_size;
        v += masks.sample(smooth, at, m, level(0)).r * (mix(lut[i], lut[i + 1], f - i) - plain);
    }
    return saturate(v);
}

fragment float4 image_fragment(ImageOut in [[stage_in]], constant ImageView &v [[buffer(0)]],
                               constant float *lut [[buffer(2)]], constant float *before_lut [[buffer(3)]],
                               texture2d<float> image [[texture(0)]], texture2d<float> before [[texture(2)]],
                               texture2d_array<float> masks [[texture(1)]]) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    constexpr sampler sharp(min_filter::linear, mag_filter::nearest, mip_filter::linear, address::clamp_to_edge);
    float3 p = float3(in.point, 1);
    float2 uv = float2(dot(v.to_source_x.xyz, p), dot(v.to_source_y.xyz, p));
    bool missing = any(uv < 0) || any(uv > 1);
    uv = undistort(v, uv);
    // Sample before any branch so the mip level derivatives stay valid.
    float t = v.nearest > 0.5 ? image.sample(sharp, uv).r : image.sample(smooth, uv).r;
    float t0 = v.nearest > 0.5 ? before.sample(sharp, uv).r : before.sample(smooth, uv).r;
    if (missing) return v.background;
    bool inside = all(in.point >= v.crop.xy) && all(in.point < v.crop.zw);
    if (!inside && v.outside <= 0) return v.background;
    bool edited = in.point.x >= v.split;
    float3 value = edited ? tone(lut, t, masks, uv * v.mask_scale, int(v.mask_count)) : tone(before_lut, t0, masks, uv, 0);
    if (edited && v.overlay > 0.5) value = mix(value, float3(0.93, 0.2, 0.12), 0.55 * masks.sample(smooth, uv * v.mask_scale, int(v.overlay) - 1, level(0)).r);
    return float4(inside ? value : mix(v.background.rgb, value, v.outside), 1);
}

// ---- interface ----------------------------------------------------------------

struct Instance {
    float4 rect, uv, color, clip;
    float kind, radius, width, pad;
};
struct UiOut {
    float4 position [[position]];
    float2 point, uv;
    uint id [[flat]];
};

vertex UiOut ui_vertex(uint id [[vertex_id]], uint index [[instance_id]],
                       constant Instance *list [[buffer(0)]], constant Screen &s [[buffer(1)]]) {
    constant Instance &i = list[index];
    float2 corner = float2(id & 1, id >> 1);
    // Room for antialiasing, except where the quad maps exactly onto texels.
    float grow = (i.kind == 2 || i.kind == 4 || i.kind == 5) ? 0 : 1;
    UiOut o;
    o.point = mix(i.rect.xy - grow, i.rect.zw + grow, corner);
    o.uv = mix(i.uv.xy, i.uv.zw, corner);
    o.position = float4(o.point / s.size * float2(2, -2) + float2(-1, 1), 0, 1);
    o.id = index;
    return o;
}

static float box(float2 p, float4 rect, float radius) {
    float2 half_size = (rect.zw - rect.xy) * 0.5;
    float2 q = abs(p - (rect.xy + rect.zw) * 0.5) - half_size + radius;
    return length(max(q, 0)) + min(max(q.x, q.y), 0.0f) - radius;
}

// Distance to a five-pointed star that touches a circle of radius r.
static float star(float2 p, float r) {
    const float2 k1 = float2(0.809016994, -0.587785252), k2 = float2(-k1.x, k1.y);
    p = float2(abs(p.x), -p.y);
    p -= 2 * max(dot(k1, p), 0.0f) * k1;
    p -= 2 * max(dot(k2, p), 0.0f) * k2;
    p = float2(abs(p.x), p.y - r);
    float2 ba = 0.48 * float2(-k1.y, k1.x) - float2(0, 1);
    float h = clamp(dot(p, ba) / dot(ba, ba), 0.0f, r);
    return length(p - ba * h) * sign(p.y * ba.x - p.x * ba.y);
}

fragment float4 ui_fragment(UiOut in [[stage_in]], constant Instance *list [[buffer(0)]], constant Screen &s [[buffer(1)]],
                            texture2d<float> glyphs [[texture(0)]], texture2d<float> waveform [[texture(1)]],
                            texture2d<float> thumbs [[texture(2)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    constant Instance &i = list[in.id];
    float glyph = glyphs.sample(smooth, in.uv).r;
    float thumb = thumbs.sample(smooth, in.uv).r;
    float wave = waveform.sample(smooth, in.uv).r;
    if (any(in.point < i.clip.xy) || any(in.point > i.clip.zw)) discard_fragment();
    float alpha = 0;
    switch (int(i.kind)) {
    case 0: alpha = saturate(0.5 - box(in.point, i.rect, i.radius) * s.scale); break;
    case 1: alpha = saturate(0.5 + i.width * 0.5 * s.scale - abs(box(in.point, i.rect, i.radius) + i.width * 0.5) * s.scale); break;
    case 2: alpha = glyph; break;
    case 3: {
        float2 a = i.uv.xy, d = i.uv.zw - a, p = in.point - a;
        float dist = length(p - d * saturate(dot(p, d) / max(dot(d, d), 1e-6)));
        alpha = saturate(0.5 + (i.width * 0.5 - dist) * s.scale);
        break;
    }
    case 4: alpha = wave; break;
    case 5: return float4(float3(thumb), 1);
    case 6: alpha = saturate(0.5 - star(in.point - (i.rect.xy + i.rect.zw) * 0.5, (i.rect.z - i.rect.x) * 0.5) * s.scale); break;
    }
    alpha *= i.color.a;
    return float4(i.color.rgb * alpha, alpha);
}
