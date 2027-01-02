#include <metal_stdlib>
using namespace metal;

// ---- picture ----------------------------------------------------------------

constant int max_masks = 28, max_bands = 9, max_slices = 7, max_rings = 232; // FC_MASKS, FC_BANDS, FC_SLICES and FC_RINGS; checked by shaders.zig, as are the structs

struct ImageView {
    float4 view, to_source_x, to_source_y, to_source_w, crop, background, lens_center, lens_k, film_center, film_k, film_r;
    float outside, nearest, undistort, overlay;
    float2 mask_scale;
    float mask_count, split;
    float4 detail, detail_tone, mix_a[max_masks + 1], mix_b[max_masks + 1], vignette_at, vignette, proof, marks, strip_line, strip, strip_hdr[max_bands], mottle, hdr, hdr_smooth;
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
    if (v.undistort <= 0) return uv;
    float2 q = (uv - 0.5) * size * v.lens_k.w + size * 0.5 - center;
    float r2 = min(dot(q, q) * 4 / dot(size, size), v.undistort);
    return (center + q * (1 + r2 * (v.lens_k.x + r2 * (v.lens_k.y + r2 * v.lens_k.z)))) / size;
}

// Must match tone.Lut in tone.zig.
constant float lut_min = -20, lut_max = 2;
constant int lut_size = 4096;

// Must match masks.Curves in masks.zig.
static float tone(constant float *lut, float light, texture2d_array<float> masks, float2 at, int count) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float f = (light - lut_min) / (lut_max - lut_min);
    f = clamp(f, 0.0f, 1.0f) * (lut_size - 1);
    int i = min(int(f), lut_size - 2);
    float plain = mix(lut[i], lut[i + 1], f - i), v = plain;
    for (int m = 0; m < count; m++) {
        lut += lut_size;
        v += masks.sample(smooth, at, m, level(0)).r * (mix(lut[i], lut[i + 1], f - i) - plain);
    }
    return saturate(v);
}

static float ramp(float x, float from, float to) {
    float t = saturate((x - from) / (to - from));
    return t * t * (3 - 2 * t);
}
static float tone_of(constant ImageView &v, float l) {
    return v.detail.z > 0.5 ? (v.detail_tone.x - l) / v.detail_tone.y : exp2((l - v.detail_tone.x) / 2.2);
}
static float light_of(constant ImageView &v, float x) {
    return v.detail.z > 0.5 ? v.detail_tone.x - x * v.detail_tone.y : v.detail_tone.x + 2.2 * log2(max(x, 1e-3));
}

// Must match `apply` in detail.zig.
static float detail(constant ImageView &v, float l, float4 a, float dehaze, float4 bands, float fine, float soft) {
    float masking = v.detail.x, edge = bands.w, o = l;
    o += saturate(a.y) * (1 - v.detail.y * ramp(edge, 0.06, 0.4)) * soft;
    float contour = ramp(edge, 0.15 * masking, 0.02 + 0.7 * masking);
    o += a.x > 0 ? clamp(2 * a.x * fine * contour, -0.8f, 0.8f) : max(a.x, -1.0f) * fine;
    o += bands.x * (a.z > 0 ? 1.6 * a.z : max(a.z, -1.0f));
    float off = 2 * tone_of(v, l) - 1;
    o += bands.y * (a.w > 0 ? 1.2 * a.w : 0.9 * max(a.w, -1.0f)) * max(0.0f, 1 - off * off * off * off);
    if (dehaze != 0) {
        float haze = dehaze > 0 ? min(dehaze, 1.0f) * 0.85 * clamp(tone_of(v, bands.z), 0.0f, 0.85f) : 0.5 * dehaze;
        o = light_of(v, (tone_of(v, o) - haze) / (1 - haze));
    }
    return o;
}

// Must match fog.clear.
static float unfogged(float l, float fog, float base) {
    float left = 1 - fog * exp2((l - base) / 0.6);
    return l - 0.6 * log2(left > 0.2 ? left : max(0.2 * exp((left - 0.2) / 0.2), 1e-4));
}

// Must match vignette.Field.
static float vignette(constant ImageView &v, float x, float2 p) {
    if (v.vignette.z == 0) return x;
    float t = saturate((length((p - v.vignette_at.xy) * v.vignette_at.zw) - v.vignette.x) / (v.vignette.y - v.vignette.x));
    float gain = exp2(v.vignette.z / 2.2 * t * t * (3 - 2 * t));
    // What is above white in HDR gets no brighter.
    return gain <= 1 ? x * gain : x > 1 ? x : x * gain / (1 + x * (gain - 1));
}

// Which band of the test strip a point is in. Must match Strip.band in strip.zig.
static float strip_band(constant ImageView &v, float2 p) {
    float n = v.strip.x;
    if (n < 0.5) return 0;
    float2 size = v.crop.zw - v.crop.xy;
    float2 from = v.crop.xy + v.strip_line.xy * size, along = (v.strip_line.zw - v.strip_line.xy) * size;
    return clamp(floor(dot(p - from, along) / max(dot(along, along), 1e-6f) * n), 0.0f, n - 1);
}

// Must match toning.Table.
static float3 toned(constant float4 *tint, float v) {
    float f = v * 255;
    int i = min(int(f), 254);
    return v + mix(tint[i].rgb, tint[i + 1].rgb, f - i);
}

// Must match curve.zone and curve.toneOfZone.
static float zone_of(float v) {
    float y = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
    return y > 0.008856 ? 11.6 * pow(y, 1.0 / 3) - 1.6 : 90.33 * y;
}
static float tone_of_zone(float z) {
    float l = (z + 1.6) / 11.6, y = z > 0.8 ? l * l * l : z / 90.33;
    return y <= 0.0031308 ? y * 12.92 : 1.055 * pow(y, 1.0 / 2.4) - 0.055;
}

static float3 times(float3 value, float stops) {
    float3 y = select(pow((value + 0.055) / 1.055, 2.4), value / 12.92, value <= 0.04045) * exp2(stops);
    return select(1.055 * pow(y, 1 / 2.4) - 0.055, y * 12.92, y <= 0.0031308);
}

// Brightens highlights by the stops that the scene was brighter, above white
// too. `t` is the finished tone: what was made darker by a mask or the vignette
// is left alone.
static float3 brightened(float4 hdr, float light, float t, float3 value) {
    const float knee = 0.25;
    float stops = (light - hdr.x) / hdr.y;
    stops = stops < -knee ? 0 : stops < knee ? (stops + knee) * (stops + knee) / (4 * knee) : stops;
    // Easing into the limit over its last fifth.
    float limit = hdr.z, soft = 0.2 * limit;
    if (stops > limit - soft) stops = limit - soft * exp((limit - soft - stops) / soft);
    stops *= ramp(t, hdr.w - 0.15, hdr.w);
    return times(value, stops);
}

constant float3 marked_red = float3(0.93, 0.2, 0.12);

// Only for looking: what is clipped as in the histogram, or the zones.
static float3 marked(constant ImageView &v, float t, float3 value) {
    if (v.marks.x < 1.5) {
        if (t < 0.5 / 255) return float3(0.2, 0.45, 1);
        return t >= 254.5 / 255 ? marked_red : value;
    }
    float z = clamp(round(zone_of(t)), 0.0f, 10.0f);
    return z == v.marks.y ? marked_red : float3(tone_of_zone(z));
}

fragment float4 image_fragment(ImageOut in [[stage_in]], constant ImageView &v [[buffer(0)]],
                               constant float *lut [[buffer(2)]], constant float *before_lut [[buffer(3)]],
                               constant float4 *tint [[buffer(4)]], constant float4 *print [[buffer(5)]],
                               texture2d<float> image [[texture(0)]], texture2d<float> before [[texture(2)]],
                               texture2d_array<float> masks [[texture(1)]], texture2d<float> bands [[texture(3)]],
                               texture2d<float> fine [[texture(4)]], texture2d<float> soft [[texture(5)]],
                               texture2d<float> mottle [[texture(6)]], texture2d<float> guide [[texture(7)]]) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    constexpr sampler sharp(min_filter::linear, mag_filter::nearest, mip_filter::linear, address::clamp_to_edge);
    float3 p = float3(in.point, 1);
    float w = dot(v.to_source_w.xyz, p);
    float2 uv = float2(dot(v.to_source_x.xyz, p), dot(v.to_source_y.xyz, p)) / max(w, 1e-4);
    bool missing = w < 1e-4 || any(uv < 0) || any(uv > 1);
    uv = undistort(v, uv);
    // Sample before any branch so the mip level derivatives stay valid.
    float t = v.nearest > 0.5 ? image.sample(sharp, uv).r : image.sample(smooth, uv).r;
    float t0 = v.nearest > 0.5 ? before.sample(sharp, uv).r : before.sample(smooth, uv).r;
    float f = v.nearest > 0.5 ? fine.sample(sharp, uv).r : fine.sample(smooth, uv).r;
    float s = v.nearest > 0.5 ? soft.sample(sharp, uv).r : soft.sample(smooth, uv).r;
    float flecks = mottle.sample(smooth, uv * v.mottle.zw).r;
    if (missing) return v.background;
    // Only while the amount is being changed; then the pixels have it.
    if (any(v.mottle.xy != 0)) {
        t *= exp2(v.mottle.x * flecks);
        t0 *= exp2(v.mottle.y * flecks);
    }
    bool inside = all(in.point >= v.crop.xy) && all(in.point < v.crop.zw);
    if (!inside && v.outside <= 0) return v.background;
    bool right = in.point.x >= v.split, proof = v.proof.x > 0.5;
    bool edited = right || proof;
    float light = log2(max(t, 1e-7)), grainy = light;
    if (edited && v.detail.w > 0.5) {
        float4 a = v.mix_a[0], b = v.mix_b[0];
        for (int m = 0; m < int(v.mask_count); m++) {
            float cover = masks.sample(smooth, uv * v.mask_scale, m, level(0)).r;
            a += cover * v.mix_a[m + 1];
            b += cover * v.mix_b[m + 1];
        }
        light = detail(v, light, a, b.x, bands.sample(smooth, uv * v.detail_tone.zw, level(0)), f, s);
    }
    if (edited && v.mix_b[0].y > 0.5) {
        float fog = 0;
        for (int m = 0; m < int(v.mask_count); m++) fog += v.mix_b[m + 1].y * masks.sample(smooth, uv * v.mask_scale, m, level(0)).r;
        light = unfogged(light, fog, v.detail_tone.x);
    }
    // A band has more or less light, as strip.shift in strip.zig, or tables of its own.
    float band = strip_band(v, in.point);
    float4 hdr = v.hdr;
    if (v.strip.x > 0.5) light += (band - (v.strip.x - 1) * 0.5) * v.strip.y;
    if (v.strip.z > 0.5) {
        lut += int(band) * int(v.strip.z) * lut_size;
        hdr = v.strip_hdr[int(band)];
    }
    float g = edited ? vignette(v, tone(lut, light, masks, uv * v.mask_scale, int(v.mask_count)), in.point) : tone(before_lut, log2(max(t0, 1e-7)), masks, uv, 0);
    float3 value = edited ? toned(proof && right ? print : tint, g) : float3(g);
    // Less and less up to the middle tones, which stay.
    if (edited && v.hdr_smooth.y > 0) value = times(value, -v.hdr_smooth.y * (1 - ramp(g, 0, 0.5)));
    if (edited && hdr.z > 0) {
        // By the film without its grain, but with what else was done to the light.
        if (v.hdr_smooth.x > 0) light += v.hdr_smooth.x * (guide.sample(smooth, uv * v.hdr_smooth.zw, level(0)).r - grainy);
        value = brightened(hdr, light, g, value);
    }
    if (v.marks.x > 0.5) value = marked(v, g, value);
    if (edited && v.overlay > 0.5) value = mix(value, float3(0.93, 0.2, 0.12), 0.55 * masks.sample(smooth, uv * v.mask_scale, int(v.overlay) - 1, level(0)).r);
    return float4(inside ? value : mix(v.background.rgb, value, v.outside), 1);
}

// ---- a picture in color -------------------------------------------------------

// FcColorFinish in platform.h.
struct ColorFinish { float4 camera[3], screen[3], window[3], scale, knee, bend, to_cones[3], of_cones[3], oklab[3], chroma, mask_chroma[max_masks], from_oklab[3], turn, slices[max_rings], tone_base, tone_range, profile, measured[3], above, shine, film_look, film_grain, film_silver, film_style; };
constant int color_size = 4096; // steps in color.Curves; checked by shaders.zig

// The table of a process. Table.forShader in camera_profile.zig writes it: this,
// `look_steps` + 1 floats for each of two curves, then the colors of the grid.
struct ColorLook { float4 in[3], out[3], low, high; }; // low.w is the steps of the grid each way, or 0 for no table
constant int look_steps = 2048; // of its curves; checked by shaders.zig

static float look_at(device const float *curve, float v) {
    float x = v * look_steps;
    int i = min(int(x), look_steps - 1);
    return mix(curve[i], curve[i + 1], x - i);
}

static float3 srgb_tone(float3 light) { return select(1.055 * pow(light, 1 / 2.4) - 0.055, light * 12.92, light <= 0.0031308); }
static float3 srgb_light(float3 tone) { return select(pow((tone + 0.055) / 1.055, 2.4), tone / 12.92, tone <= 0.04045); }
// A profile of Lightroom, which Profile.forShader in dcp.zig writes: a ColorLook with
// high.w = 1, the sizes of two maps, a curve, the first map twice, for a warmer and a
// cooler light, and the second. These must match Map.at, mapped and Profile.apply there.
static float3 hue_change(device const float *map, float4 size, float3 hsv) {
    int3 n = int3(size.xyz);
    float3 x = float3(hsv.x * size.x / 6, hsv.yz * (size.yz - 1));
    int3 i = int3(min(int(x.x), n.x - 1), min(int(x.y), n.y - 2), clamp(int(x.z), 0, max(n.z - 2, 0)));
    float3 part = float3(min(1.0f, x.x - i.x), x.yz - float2(i.yz));
    int3 next = int3(i.x + 1 < n.x ? i.x + 1 : 0, i.y + 1, min(i.z + 1, n.z - 1));
    float3 out = 0;
    for (int k = 0; k < 8; k++) {
        bool3 far = bool3(k & 1, k & 2, k & 4);
        int3 at = select(i, next, far);
        float3 share = select(1 - part, part, far);
        device const float *e = map + ((at.z * n.x + at.x) * n.y + at.y) * 3;
        out += share.x * share.y * share.z * float3(e[0], e[1], e[2]);
    }
    return out;
}
static float3 hue_mapped(device const float *warm, device const float *cool, float share, float4 size, float3 rgb) {
    float v = max3(rgb.r, rgb.g, rgb.b), gap = v - min3(rgb.r, rgb.g, rgb.b);
    float3 hsv = float3(0, 0, v);
    if (gap > 0) {
        float h = rgb.r == v ? (rgb.g - rgb.b) / gap : rgb.g == v ? 2 + (rgb.b - rgb.r) / gap : 4 + (rgb.r - rgb.g) / gap;
        hsv.xy = float2(h < 0 ? h + 6 : h, gap / v);
    }
    bool encoded = size.w > 0.5;
    if (encoded) hsv.z = srgb_tone(float3(hsv.z)).x;
    float3 change = hue_change(warm, size, hsv);
    if (share > 0) change = mix(change, hue_change(cool, size, hsv), share);
    hsv.x += change.x / 60;
    hsv.yz = saturate(hsv.yz * change.yz);
    if (encoded) hsv.z = srgb_light(float3(hsv.z)).x;
    float3 x = hsv.x - 6 * floor(hsv.x / 6) + float3(0, 4, 2);
    x = saturate(abs(select(x, x - 6, x >= 6) - 3) - 1);
    return hsv.z * (1 - hsv.y * (1 - x));
}
static float3 color_profile(constant ColorFinish &f, device const float *data, float3 wide) {
    device const ColorLook &t = *(device const ColorLook *)data;
    device const float4 *sizes = (device const float4 *)(data + sizeof(ColorLook) / 4);
    device const float *curve = data + sizeof(ColorLook) / 4 + 8;
    device const float *map = curve + look_steps + 1;
    float3 light = float3(dot(t.in[0].xyz, wide), dot(t.in[1].xyz, wide), dot(t.in[2].xyz, wide));
    float over = max(1.0f, max3(light.r, light.g, light.b));
    light /= over;
    float3 done = saturate(light), rest = light - done;
    if (sizes[0].x > 0) {
        int count = int(sizes[0].x) * int(sizes[0].y) * int(sizes[0].z) * 3;
        done = hue_mapped(map, map + count, f.profile.x, sizes[0], done);
        map += 2 * count;
    }
    if (sizes[1].x > 0) done = hue_mapped(map, map, 0, sizes[1], done);
    if (f.profile.y > 0.5) {
        float low = min3(done.r, done.g, done.b), high = max3(done.r, done.g, done.b);
        float to_low = look_at(curve, sqrt(low)), to_high = look_at(curve, sqrt(high));
        done = high > low ? to_low + (to_high - to_low) * (done - low) / (high - low) : float3(to_low);
    }
    done = (done + rest) * over;
    return float3(dot(t.out[0].xyz, done), dot(t.out[1].xyz, done), dot(t.out[2].xyz, done));
}
// Must match Table.apply in camera_profile.zig.
static float3 color_look(constant ColorFinish &f, device const float *data, float3 wide) {
    device const ColorLook &t = *(device const ColorLook *)data;
    if (t.high.w > 0.5) return color_profile(f, data, wide);
    int n = int(t.low.w);
    if (n < 2) return wide;
    device const float *encode = data + sizeof(ColorLook) / 4;
    device const float *decode = encode + look_steps + 1;
    device const float *grid = decode + look_steps + 1;
    float3 light = float3(dot(t.in[0].xyz, wide), dot(t.in[1].xyz, wide), dot(t.in[2].xyz, wide));
    float3 inside = saturate(light);
    float3 root = sqrt(inside);
    float3 codes = float3(look_at(encode, root.r), look_at(encode, root.g), look_at(encode, root.b));
    float3 x = saturate((codes - t.low.xyz) / (t.high.xyz - t.low.xyz)) * (n - 1);
    int3 i = min(int3(x), n - 2);
    float3 part = x - float3(i);
    int3 strides = int3(n * n, n, 1);
    int corner = i.x * strides.x + i.y * strides.y + i.z;
    // From the channel that is furthest on to the one that is least.
    int3 order = int3(0, 1, 2);
    if (part[order.x] < part[order.y]) order = order.yxz;
    if (part[order.y] < part[order.z]) order = order.xzy;
    if (part[order.x] < part[order.y]) order = order.yxz;
    float3 now = float3(grid[corner * 3], grid[corner * 3 + 1], grid[corner * 3 + 2]);
    float3 done = now;
    for (int k = 0; k < 3; k++) {
        corner += strides[order[k]];
        float3 next = float3(grid[corner * 3], grid[corner * 3 + 1], grid[corner * 3 + 2]);
        done += part[order[k]] * (next - now);
        now = next;
    }
    done = saturate(done);
    done = float3(look_at(decode, done.r), look_at(decode, done.g), look_at(decode, done.b)) + light - inside;
    return float3(dot(t.out[0].xyz, done), dot(t.out[1].xyz, done), dot(t.out[2].xyz, done));
}

static float3 by_rows(constant float4 *m, float3 v) { return float3(dot(m[0].xyz, v), dot(m[1].xyz, v), dot(m[2].xyz, v)); }

// What is done to a hue in radians: turning it, saturation, and stops. Must match
// Ring.change in src/pipeline/color/slices.zig.
static float3 color_slice(constant float4 *ring, float hue) {
    float h = hue < ring[0].x ? hue + 2 * M_PI_F : hue;
    int i = 0;
    while (i < max_slices - 1 && h >= ring[i + 1].x) i++;
    float4 a = ring[i], b = ring[i + 1];
    float t = saturate((h - a.x) / (b.x - a.x));
    return mix(a.yzw, b.yzw, float2(t, t * t * (3 - 2 * t)).xyy);
}

// The same with the slices of masks on top. Must match Rings.change there.
static float3 color_sliced(constant ColorFinish &f, thread const float *cover, float hue) {
    float3 out = f.turn.y > 0.5 ? color_slice(f.slices, hue) : float3(0);
    if (f.turn.w < 0.5) return out;
    for (int m = 0; m < int(f.chroma.w); m++) {
        if (cover[m] == 0 || f.mask_chroma[m].w < 0.5) continue;
        float h = hue + out.x;
        float3 more = cover[m] * color_slice(f.slices + (m + 1) * (max_slices + 1), h - 2 * M_PI_F * round(h / (2 * M_PI_F)));
        out = float3(out.x + more.x, (1 + out.y) * (1 + more.y) - 1, out.z + more.z);
    }
    return out;
}

// Must match Chroma.apply in color.zig. `chroma` is saturation, boost, and hue in degrees.
static float3 color_chroma(constant ColorFinish &f, thread const float *cover, float3 chroma, float3 wide) {
    bool sliced = f.turn.y > 0.5 || f.turn.w > 0.5;
    if (all(chroma == 0) && !sliced) return wide;
    float3 cones = by_rows(f.to_cones, wide);
    float3 roots = sign(cones) * pow(abs(cones), 1 / 3.0);
    float3 lab = by_rows(f.oklab, roots);
    float square = dot(lab.yz, lab.yz);
    float3 own = sliced ? color_sliced(f, cover, square > 0 ? atan2(lab.z, lab.y) : 0) : float3(0);
    float by = (1 + chroma.x) * (1 + chroma.y / (1 + square / (f.chroma.z * f.chroma.z))) * (1 + own.y);
    float turn = chroma.z * (M_PI_F / 180) + own.x;
    float2 to = by * float2(cos(turn), sin(turn));
    roots = by_rows(f.from_oklab, float3(lab.x, to.x * lab.y - to.y * lab.z, to.y * lab.y + to.x * lab.z));
    float grey = f.turn.z * lab.x;
    roots *= exp2(-own.z / 3 * square / (square + grey * grey + 1e-12f));
    return by_rows(f.of_cones, roots * roots * roots);
}


// One table for each channel, at `at` steps, `i` of them whole.
static float3 color_curves(constant float *curves, float3 at, int3 i) {
    float3 out;
    for (int k = 0; k < 3; k++) {
        constant float *table = curves + k * (color_size + 1);
        out[k] = mix(table[i[k]], table[i[k] + 1], at[k] - i[k]);
    }
    return out;
}

// ---- Film look: src/pipeline/color/film_look/, which all of this must match

// Effect.bypassed in film_look.zig: bleach bypass.
static float3 film_silver(constant ColorFinish &f, float3 light) {
    if (f.film_silver.x <= 0) return light;
    const float half_way = 0.4560806, norm = max(dot(max(light, 0), float3(0.25, 0.65, 0.10)), 1e-6), inside = min(norm, 1.0f), raised = pow(inside, 1.6f);
    float by = raised * (1 + half_way) / ((raised + half_way) * inside);
    return light + f.film_silver.x * (mix(light, float3(norm), 0.45) * by - light);
}

// Stock.apply in stocks.zig, with the amount. The table is as Stock.forShader writes it.
static float3 film_look(constant ColorFinish &f, device const float *data, float3 wide) {
    if (f.film_look.x <= 0) return wide;
    device const float *grid = data + 4;
    int n = int(data[0]);
    float over = max(1.0f, max3(wide.r, wide.g, wide.b));
    float3 x = sqrt(saturate(wide / over)) * (n - 1);
    int3 i = min(int3(x), n - 2);
    float3 part = x - float3(i);
    int3 strides = int3(n * n, n, 1);
    int corner = i.x * strides.x + i.y * strides.y + i.z;
    // From the channel that is furthest on to the one that is least.
    int3 order = int3(0, 1, 2);
    if (part[order.x] < part[order.y]) order = order.yxz;
    if (part[order.y] < part[order.z]) order = order.xzy;
    if (part[order.x] < part[order.y]) order = order.yxz;
    float3 now = float3(grid[corner * 3], grid[corner * 3 + 1], grid[corner * 3 + 2]);
    float3 done = now;
    for (int k = 0; k < 3; k++) {
        corner += strides[order[k]];
        float3 next = float3(grid[corner * 3], grid[corner * 3 + 1], grid[corner * 3 + 2]);
        done += part[order[k]] * (next - now);
        now = next;
    }
    return wide + f.film_look.x * (done * over - wide);
}

static uint film_hash(uint2 at, uint salt) {
    uint h = (at.x * 0x8da6b343u) ^ (at.y * 0xd8163841u) ^ (salt * 0xcb1ab31fu);
    h = (h ^ (h >> 16)) * 0x85ebca6bu;
    h = (h ^ (h >> 13)) * 0xc2b2ae35u;
    return h ^ (h >> 16);
}
static float4 film_weights(float t) {
    float s = 1 - t;
    return float4(s * s * s, 4 + t * t * (3 * t - 6), 4 + s * s * (3 * s - 6), t * t * t) / 6;
}
// `lattice` in grain.zig.
static float4 film_lattice(float2 at, uint salt) {
    float2 edge = floor(at);
    float4 wx = film_weights(at.x - edge.x), wy = film_weights(at.y - edge.y);
    uint2 corner = uint2(int2(edge));
    float4 sum = 0;
    for (uint j = 0; j < 4; j++) for (uint i = 0; i < 4; i++) {
        uint bits = film_hash(corner + uint2(i, j), salt);
        sum += wx[i] * wy[j] * float4(uint4(bits, bits >> 8, bits >> 16, bits >> 24) & 255);
    }
    return (sum - 127.5) / (73.900271 * sqrt(dot(wx, wx) * dot(wy, wy)));
}
// Grain.lanes, and Grain.spreadAt in the fourth: `at` is a place in the scan, and `step` how many of its pixels one is wide here.
static float4 film_noise(constant ColorFinish &f, float2 at, float step) {
    float2 width = f.film_grain.xy;
    at -= f.film_grain.zw;
    float2 lattices = 0.57735027 / width;
    float4 fine = film_lattice(at * lattices.x, 20270101);
    float4 coarse = film_lattice(float2(0.8 * at.x - 0.6 * at.y, 0.6 * at.x + 0.8 * at.y) * lattices.y, 20270102);
    float2 left = width / sqrt(width * width + max(step * step - 1, 0.0f) / 12);
    float own = f.film_style.x, own_coarse = f.film_style.y;
    float shared = sqrt(0.9f) * left.x * fine.x + sqrt(0.1f) * left.y * coarse.x;
    float3 each = sqrt(1 - own_coarse) * left.x * fine.yzw + sqrt(own_coarse) * left.y * coarse.yzw;
    return float4(sqrt(1 - own) * shared + sqrt(own) * each, 0.9 * left.x * left.x + 0.1 * left.y * left.y);
}

// What depends on the place in the picture.
struct FilmPlace { float3 glow, glow_above; float4 noise; };

static float film_norm(float3 v) { return max(dot(max(v, 0), float3(0.25, 0.65, 0.10)), 1e-6); }
// How strong grain is, as it mostly is and like sand, and how many bright specks the latter has.
static float3 film_strength(float light) {
    const float tones[8] = {0, 0.08, 0.25, 0.45, 0.65, 0.82, 0.93, 1};
    const float3 strengths[8] = {{0, 0, 1}, {0.30, 1.20, 1}, {0.85, 1.55, 1}, {1, 1.20, 0.20}, {0.85, 0.65, 0}, {0.55, 0.24, 0}, {0.28, 0.12, 0}, {0.12, 0.06, 0}};
    float t = srgb_tone(float3(saturate(light))).x;
    int i = 0;
    while (i < 6 && t > tones[i + 1]) i++;
    return mix(strengths[i], strengths[i + 1], saturate((t - tones[i]) / (tones[i + 1] - tones[i])));
}
// Effect.lanes: halation, bloom and grain.
static float3 film_local(constant ColorFinish &f, float3 light, float3 glow, float4 noise) {
    if (f.film_look.z > 0.5) {
        float gate = saturate(film_norm(light));
        light += glow - f.film_look.y * 0.459 * gate * gate * float3(1.0, 0.4629, -0.2065) * light;
    }
    if (f.film_look.w > 0) {
        float norm = film_norm(light);
        float3 strength = film_strength(norm);
        float sand = f.film_style.z, specks = sand * 0.20 * strength.z;
        float by = f.film_look.w * 0.3752 * mix(strength.x, strength.y, sand) / sqrt(1 + 2 * specks * specks * noise.w);
        light += by * mix(float3(norm), light, sand) * (noise.rgb + specks * (noise.rgb * noise.rgb - noise.w));
    }
    return light;
}

// From the colors of the camera to finished tones. Must match color.Finish.pixel
// in color.zig, whose tests run this and compare. `curves` has a table of
// `color_size` + 1 for each channel of the picture, then for those of each mask,
// and `cover` how much of each mask there is.
// The grade, by the tables from `curves` on, up to light of `most`, which `gains` multiply.
static float3 color_graded(constant ColorFinish &f, constant float *curves, float3 at, int3 i, thread const float *cover, float most, float3 gains, device const float *stock, float3 glow, float4 noise) {
    float3 wide = color_curves(curves, at, i);
    float3 chroma = float3(f.chroma.xy, f.turn.x);
    int count = int(f.chroma.w);
    if (count > 0) {
        // They add up in tones, which their tables have, as in Finish.pixel.
        float3 plain = srgb_tone(clamp(wide, 0.0f, most)), sum = plain;
        bool any = false;
        for (int m = 0; m < count; m++) {
            if (cover[m] == 0) continue;
            any = true;
            sum += cover[m] * (color_curves(curves + (m + 1) * 3 * (color_size + 1), at, i) - plain);
            chroma += cover[m] * f.mask_chroma[m].xyz;
        }
        if (any) wide = srgb_light(clamp(sum, 0.0f, srgb_tone(float3(most)).x));
        chroma = clamp(chroma, float3(-1, -1, -180), float3(1, 1, 180));
    }
    wide = film_local(f, film_silver(f, film_look(f, stock, wide)) * gains, glow, noise);
    return color_chroma(f, cover, chroma, wide);
}
// To light in sRGB or Display P3. Colors they don't have are eased into them. Must
// match fwg.Compressor.
static float3 color_fitted(constant ColorFinish &f, float3 wide) {
    float3 rgb = by_rows(f.screen, wide);
    float top = max3(rgb.r, rgb.g, rgb.b);
    if (top > 0) {
        float3 over = max((top - rgb) / top - f.bend.x, 0);
        float3 eased = f.bend.x + over / pow(1 + pow(over / f.knee.xyz, f.bend.y), 1 / f.bend.y);
        rgb = select(rgb, top - eased * top, over > 0);
    }
    return rgb;
}

// With room for HDR, `room` stops above white, tones go above 1. That has to match
// Finish.pixelAbove. `above` has the tables for it. `calm` is the scan without grain,
// which the colors of film are brightened by.
static float3 color_finished(constant ColorFinish &f, constant float *curves, constant float *above, float room, device const float *look, float3 scan, float3 calm, thread const float *cover, device const float *stock, FilmPlace place, thread float &brightest) {
    scan = min(scan * f.scale.xyz, f.scale.w);
    float3 wide = float3(dot(f.camera[0].xyz, scan), dot(f.camera[1].xyz, scan), dot(f.camera[2].xyz, scan));
    wide = color_look(f, look, wide);
    float3 at = saturate(sqrt(max(wide, 0)) / f.bend.z) * color_size;
    int3 i = min(int3(at), color_size - 1);
    wide = color_graded(f, curves, at, i, cover, 1, 1, stock, place.glow, place.noise);
    // Fitting leaves the brightest channel as it is, so this is the same as after it.
    float3 measured = by_rows(f.measured, wide);
    brightest = srgb_tone(float3(saturate(max3(measured.r, measured.g, measured.b)))).x;
    float3 rgb = saturate(color_fitted(f, wide));
    if (f.above.x <= 0 || room <= 0) return srgb_tone(rgb);
    float most = exp2(f.above.x);
    float3 bright;
    bool film = f.shine.x > 0.5;
    if (film) {
        calm = min(calm * f.scale.xyz, f.scale.w);
        float3 dense = float3(dot(f.camera[0].xyz, calm), dot(f.camera[1].xyz, calm), dot(f.camera[2].xyz, calm));
        float3 code = saturate(sqrt(max(dense, 0)) / f.bend.z) * color_size;
        float3 own = color_curves(above, code, min(int3(code), color_size - 1));
        float3 normal = srgb_tone(rgb);
        float share = ramp(max3(normal.r, normal.g, normal.b), f.shine.z - 0.15, f.shine.z);
        bright = color_graded(f, curves, at, i, cover, 1, exp2(share * mix(float3(max3(own.r, own.g, own.b)), own, f.shine.y)), stock, place.glow_above, place.noise);
    } else bright = color_graded(f, above, at, i, cover, most, 1, stock, place.glow_above, place.noise);
    // A full sensor knows no color, and the grade would tint the sun.
    float top = max3(bright.r, bright.g, bright.b);
    float gain = log2(max(top, 1e-6) / max(max3(wide.r, wide.g, wide.b), 1e-6));
    float least = min3(scan.r, scan.g, scan.b) / f.scale.w;
    if (!film) bright = mix(bright, float3(top), ramp(least, f.above.y, f.above.z) * ramp(gain, 0, 1));
    bright = color_fitted(f, bright);
    bright = max(bright * min(1.0f, most / max(max3(bright.r, bright.g, bright.b), 1e-6)), 0);
    // With less room than that, in between, as with a gain map.
    float3 from = rgb + f.above.w;
    return srgb_tone(max(from * pow((bright + f.above.w) / from, min(1.0f, room / f.above.x)) - f.above.w, 0));
}

// What the light of a pixel is multiplied by to calm grain. Must match calming in calm.zig.
static float3 calming(float4 texel, float3 scan, float smooth) {
    float3 off = log2(max(scan, 1e-7)) - texel.rgb;
    float shared = (off.r + off.g + off.b) / 3;
    float less = smooth * (1 - texel.a), less_color = min(1.0f, 2 * smooth) * (0.85 - 0.45 * texel.a);
    return exp2(-shared * less - (off - shared) * less_color);
}

// What Detail and Presence do to the scan. These must match InColors in detail.zig. `a` is
// how much of them, as for `detail`.
static float3 color_tone(constant ColorFinish &f, float3 l) {
    return f.tone_base.w > 0.5 ? (f.tone_base.xyz - l) / f.tone_range.xyz : exp2((l - f.tone_base.xyz) / 2.2);
}
static float3 color_light(constant ColorFinish &f, float3 x) {
    return f.tone_base.w > 0.5 ? f.tone_base.xyz - x * f.tone_range.xyz : f.tone_base.xyz + 2.2 * log2(max(x, 1e-3));
}
static float3 color_detail(constant ImageView &v, constant ColorFinish &f, float3 scan, float4 a, float dehaze, float4 bands, float fine, float3 soft) {
    float3 stops;
    for (int k = 0; k < 3; k++) stops[k] = detail(v, 0, float4(a.xyz, 0), 0, bands, fine, soft[k]);
    scan = min(scan * f.scale.xyz, f.scale.w);
    float3 l = log2(max(scan, 1e-7));
    if (a.w != 0) {
        float off = 2 * dot(color_tone(f, l), float3(0.25, 0.5, 0.25)) - 1;
        stops += bands.y * (a.w > 0 ? 1.2 * a.w : 0.9 * max(a.w, -1.0f)) * max(0.0f, 1 - off * off * off * off);
    }
    if (dehaze != 0) {
        float haze = dehaze > 0 ? min(dehaze, 1.0f) * 0.85 * clamp(bands.z, 0.0f, 0.85f) : 0.5 * dehaze;
        scan = exp2(color_light(f, (color_tone(f, l + stops) - haze) / (1 - haze)));
    } else scan *= exp2(stops);
    return min(scan, f.scale.w) / f.scale.xyz;
}

// Light for video, which has a curve of its own; see `video_signal`.
static float4 color_out(constant ColorFinish &f, float4 value) {
    return f.bend.w > 1.5 ? float4(by_rows(f.window, srgb_light(value.rgb)), value.a) : value;
}

// What is left is to frame it, the masks and the vignette. Apart from `image_fragment`, so
// that monochrome pays nothing for it. The place is found in the same way.
// What paper makes of a finished color, and above 0 if it can't show it. Must match
// InColors.apply in proof.zig; `paper_black` is InColors.black.
constant int paper_size = 33;
constant float paper_black = 0.0143031;
static float4 on_paper(constant ColorFinish &f, device const float4 *papers, float3 value) {
    device const float4 *grid = papers + int(f.tone_range.w) * paper_size * paper_size * paper_size;
    float3 x = saturate(value) * (paper_size - 1);
    int3 i = min(int3(x), paper_size - 2);
    float3 part = x - float3(i);
    int3 strides = int3(paper_size * paper_size, paper_size, 1);
    int corner = i.x * strides.x + i.y * strides.y + i.z;
    // From the channel that is furthest on to the one that is least.
    int3 order = int3(0, 1, 2);
    if (part[order.x] < part[order.y]) order = order.yxz;
    if (part[order.y] < part[order.z]) order = order.xzy;
    if (part[order.x] < part[order.y]) order = order.yxz;
    float4 now = grid[corner], done = now;
    for (int k = 0; k < 3; k++) {
        corner += strides[order[k]];
        float4 next = grid[corner];
        done += part[order[k]] * (next - now);
        now = next;
    }
    return done;
}

fragment float4 color_fragment(ImageOut in [[stage_in]], constant ImageView &v [[buffer(0)]],
                               constant ColorFinish &finish [[buffer(1)]], constant float *curves [[buffer(2)]],
                               device const float *look [[buffer(3)]],
                               device const float4 *papers [[buffer(4)]], device const float *stock [[buffer(5)]],
                               texture2d<float> red [[texture(0)]], texture2d<float> green [[texture(1)]],
                               texture2d<float> blue [[texture(2)]], texture2d_array<float> masks [[texture(3)]],
                               texture2d<float> color_bands [[texture(4)]], texture2d<float> color_fine [[texture(5)]],
                               texture2d<float> soft_red [[texture(6)]], texture2d<float> soft_green [[texture(9)]],
                               texture2d<float> soft_blue [[texture(10)]], texture2d<float> calm [[texture(11)]],
                               texture2d<float> glow [[texture(12)]], texture2d<float> glow_above [[texture(13)]]) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    constexpr sampler sharp(min_filter::linear, mag_filter::nearest, mip_filter::linear, address::clamp_to_edge);
    float3 p = float3(in.point, 1);
    float w = dot(v.to_source_w.xyz, p);
    float2 uv = float2(dot(v.to_source_x.xyz, p), dot(v.to_source_y.xyz, p)) / max(w, 1e-4);
    bool missing = w < 1e-4 || any(uv < 0) || any(uv > 1);
    uv = undistort(v, uv);
    float3 scan = v.nearest > 0.5 ? float3(red.sample(sharp, uv).r, green.sample(sharp, uv).r, blue.sample(sharp, uv).r)
                                  : float3(red.sample(smooth, uv).r, green.sample(smooth, uv).r, blue.sample(smooth, uv).r);
    float fine = v.nearest > 0.5 ? color_fine.sample(sharp, uv).r : color_fine.sample(smooth, uv).r;
    float3 soft = v.nearest > 0.5 ? float3(soft_red.sample(sharp, uv).r, soft_green.sample(sharp, uv).r, soft_blue.sample(sharp, uv).r)
                                  : float3(soft_red.sample(smooth, uv).r, soft_green.sample(smooth, uv).r, soft_blue.sample(smooth, uv).r);
    bool inside = all(in.point >= v.crop.xy) && all(in.point < v.crop.zw);
    float2 on_scan = uv * v.lens_center.zw, along = dfdx(on_scan), aside = dfdy(on_scan);
    if (missing || (!inside && v.outside <= 0)) return color_out(finish, v.background);
    float3 calmed = 1;
    if (finish.shine.x > 0.5 && v.hdr.z > 0 && v.hdr_smooth.x > 0) calmed = calming(calm.sample(smooth, uv * v.hdr_smooth.zw, level(0)), scan, v.hdr_smooth.x);
    float cover[max_masks];
    int count = int(finish.chroma.w);
    for (int m = 0; m < count; m++) cover[m] = masks.sample(smooth, uv * v.mask_scale, m, level(0)).r;
    if (v.detail.w > 0.5) {
        float4 a = v.mix_a[0];
        float dehaze = v.mix_b[0].x;
        for (int m = 0; m < count; m++) {
            a += cover[m] * v.mix_a[m + 1];
            dehaze += cover[m] * v.mix_b[m + 1].x;
        }
        scan = color_detail(v, finish, scan, a, dehaze, color_bands.sample(smooth, uv * v.detail_tone.zw, level(0)), fine, soft);
    }
    // Each band of the test strip has tables of its own, for exposure as well.
    int band = min(int(strip_band(v, in.point)), int(finish.knee.w) - 1);
    FilmPlace place = {0, 0, float4(0, 0, 0, 1)};
    // A texel is 8 pixels of the scan, Proxy.factor, and what is left at the far edges has none.
    if (finish.film_look.z > 0.5) {
        place.glow = glow.sample(smooth, on_scan / (8 * float2(glow.get_width(), glow.get_height())), level(0)).rgb;
        place.glow_above = glow_above.sample(smooth, on_scan / (8 * float2(glow_above.get_width(), glow_above.get_height())), level(0)).rgb;
    }
    // Magnified, every pixel of the scan has one grain, as in exports.
    if (finish.film_look.w > 0) place.noise = film_noise(finish, v.nearest > 0.5 ? floor(on_scan) + 0.5 : on_scan, sqrt((dot(along, along) + dot(aside, aside)) / 2));
    float brightest;
    int tables = (count + 1) * 3 * (color_size + 1);
    float3 value = color_finished(finish, curves + band * tables, curves + (int(finish.knee.w) + band) * tables, v.hdr.z, look, scan, scan * calmed, cover, stock, place, brightest);
    value = float3(vignette(v, value.r, in.point), vignette(v, value.g, in.point), vignette(v, value.b, in.point));
    brightest = vignette(v, brightest, in.point);
    // As in image_fragment, but not before editing, which has no HDR.
    if (v.hdr_smooth.y > 0 && finish.above.x >= 0) value = times(value, -v.hdr_smooth.y * (1 - ramp(max3(value.r, value.g, value.b), 0, 0.5)));
    // Steps on the finished picture go above this, where the values are those that exports
    // have. Below it only what is drawn over the picture, for the window. Every return
    // goes through `color_out`, or video gets tones for light.
    if (v.proof.x > 0.5) {
        float4 print = on_paper(finish, papers, value);
        value = v.proof.y > 0.5 && print.w > 0 && max3(value.r, value.g, value.b) > paper_black ? marked_red : print.rgb;
    }
    if (finish.bend.w > 0.5 && finish.bend.w < 1.5) {
        // The window is in sRGB, where what only Display P3 has is below 0 or above 1.
        float3 light = by_rows(finish.window, srgb_light(value));
        value = sign(light) * srgb_tone(abs(light));
    }
    // By the brightest channel: what is above white is cut off there, and black has none.
    // In the color space that the scopes measure in; Scopes.update counts the same.
    if (v.marks.x > 0.5) value = marked(v, brightest, value);
    if (v.overlay > 0.5) value = mix(value, marked_red, 0.55 * masks.sample(smooth, uv * v.mask_scale, int(v.overlay) - 1, level(0)).r);
    return color_out(finish, float4(inside ? value : mix(v.background.rgb, value, v.outside), 1));
}

// Only for tests, through fc_test_colors.
kernel void color_test(constant ColorFinish &finish [[buffer(0)]], constant float *curves [[buffer(1)]],
                       constant float4 *in [[buffer(2)]], device float4 *out [[buffer(3)]],
                       device const float *look [[buffer(4)]], constant ImageView &v [[buffer(5)]],
                       device const float4 *papers [[buffer(6)]], device const float *stock [[buffer(7)]], uint i [[thread_position_in_grid]]) {
    float cover[max_masks];
    for (int m = 0; m < max_masks; m++) cover[m] = m % 2 == 0 ? in[i].w : 1 - in[i].w;
    float3 scan = in[i].rgb;
    float k = in[i].w;
    float3 calmed = calming(float4(log2(max(scan, 1e-7)) + float3(k - 0.5, 0.2, 0.3 * k), k), scan, v.hdr_smooth.x);
    if (v.detail.w > 0.5) scan = color_detail(v, finish, scan, v.mix_a[0], v.mix_b[0].x, float4(k - 0.5, 0.5 - k, 0.6 * k, 0.5 * k), 0.4 * k - 0.2, float3(k - 0.5, 0.3 * k, -0.2 * k));
    // A glow is made up, and a place in the scan; color_tests.zig has the same.
    FilmPlace place = {k * float3(0.02, 0.008, -0.003), k * float3(0.05, 0.02, -0.01), film_noise(finish, float2(i % 97, i / 97) * 1.5 + 0.5, 1.5)};
    float brightest;
    float3 value = color_finished(finish, curves, curves + (int(finish.chroma.w) + 1) * 3 * (color_size + 1), v.hdr.z, look, scan, scan * calmed, cover, stock, place, brightest);
    out[i] = float4(value, brightest);
    if (v.proof.x > 0.5) out[i] = on_paper(finish, papers, out[i].rgb);
}

// ---- video ---------------------------------------------------------------------

// FcVideo and FC_WHITE_NITS in platform.h.
struct Video { uint width, height, row, rgb; float gamma, peak; uint light; };
constant float white_nits = 203;

// What the monitor is sent for a pixel, 0 to 1, from what the picture has.
static float3 video_signal(constant Video &o, float3 value) {
    value = max(value, 0.0f);
    if (o.peak <= 0 && o.gamma <= 0) return saturate(value);
    float3 y = o.light ? value : select(pow((value + 0.055) / 1.055, 2.4), value / 12.92, value <= 0.04045);
    if (o.peak <= 0) return pow(saturate(y), 1 / o.gamma);
    // Rec. 709 to Rec. 2020 (ITU-R BT.2087), then PQ (SMPTE ST 2084).
    if (!o.light) y = float3(dot(y, float3(0.6274, 0.3293, 0.0433)), dot(y, float3(0.0691, 0.9195, 0.0114)), dot(y, float3(0.0164, 0.0880, 0.8956)));
    y = pow(min(y * white_nits, o.peak) / 10000, 0.1593017578125);
    return pow((0.8359375 + 18.8515625 * y) / (1 + 18.6875 * y), 78.84375);
}

// Video levels, 64 to 940, and 64 to 960 for color.
static float3 video_ycc(constant Video &o, float3 v) {
    float3 k = o.peak > 0 ? float3(0.2627, 0.6780, 0.0593) : float3(0.2126, 0.7152, 0.0722);
    float y = dot(v, k);
    return float3(64 + 876 * y, 512 + 896 * (v.b - y) / (2 * (1 - k.b)), 512 + 896 * (v.r - y) / (2 * (1 - k.r)));
}

// r210: a pixel in 32 bits, big-endian.
kernel void video_rgb(texture2d<float, access::read> image [[texture(0)]], constant Video &o [[buffer(0)]],
                      device uint *out [[buffer(1)]], uint2 at [[thread_position_in_grid]]) {
    uint3 v = uint3(round(64 + 876 * video_signal(o, image.read(at).rgb)));
    uint x = v.r << 20 | v.g << 10 | v.b;
    out[at.y * (o.row / 4) + at.x] = x << 24 | (x << 8 & 0xff0000) | (x >> 8 & 0xff00) | x >> 24;
}

// v210: six pixels in four times 32 bits, with color for every other one.
kernel void video_yuv(texture2d<float, access::read> image [[texture(0)]], constant Video &o [[buffer(0)]],
                      device uint *out [[buffer(1)]], uint2 at [[thread_position_in_grid]]) {
    float3 p[7]; // from the pixel before the six
    for (int i = 0; i < 7; i++) p[i] = video_ycc(o, video_signal(o, image.read(uint2(clamp(int(at.x) * 6 + i - 1, 0, int(o.width) - 1), at.y)).rgb));
    uint y[6];
    uint2 c[3];
    for (int i = 0; i < 6; i++) y[i] = uint(round(p[i + 1].x));
    // Color sits on the first of each two.
    for (int i = 0; i < 3; i++) c[i] = uint2(round((p[i * 2].yz + 2 * p[i * 2 + 1].yz + p[i * 2 + 2].yz) / 4));
    device uint *to = out + at.y * (o.row / 4) + at.x * 4;
    to[0] = c[0].x | y[0] << 10 | c[0].y << 20;
    to[1] = y[1] | c[1].x << 10 | y[2] << 20;
    to[2] = c[1].y | y[3] << 10 | c[2].x << 20;
    to[3] = y[4] | c[2].y << 10 | y[5] << 20;
}

// ---- interface ----------------------------------------------------------------

// FC_KIND_ in platform.h.
enum Kind { kind_box = 0, kind_border = 1, kind_glyph = 2, kind_line = 3, kind_waveform = 4, kind_thumb = 5, kind_star = 6, kind_wheel = 7, kind_scope = 8 };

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
    float grow = (i.kind == kind_glyph || i.kind == kind_waveform || i.kind == kind_thumb || i.kind == kind_scope) ? 0 : 1;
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

// The color of a tint in the direction p from the middle, as on a
// vectorscope: Oklab turned by 90 degrees. `dials.push` turns it the same way.
static float3 wheel_color(float2 p, float light, float chroma) {
    float2 ab = float2(-p.y, -p.x) * chroma;
    float3 lms = light + float3(dot(ab, float2(0.3963377774, 0.2158037573)), dot(ab, float2(-0.1055613458, -0.0638541728)), dot(ab, float2(-0.0894841775, -1.2914855480)));
    lms *= lms * lms;
    float3 rgb = float3(dot(lms, float3(4.0767416621, -3.3077115913, 0.2309699292)), dot(lms, float3(-1.2684380046, 2.6097574011, -0.3413193965)), dot(lms, float3(-0.0041960863, -0.7034186147, 1.7076147010)));
    return pow(saturate(rgb), 1 / 2.2);
}

fragment float4 ui_fragment(UiOut in [[stage_in]], constant Instance *list [[buffer(0)]], constant Screen &s [[buffer(1)]],
                            texture2d<float> glyphs [[texture(0)]], texture2d<float> waveform [[texture(1)]],
                            texture2d<float> thumbs [[texture(2)]], texture2d<float> palettes [[texture(3)]],
                            texture2d<float> tints [[texture(4)]], texture2d<float> waves [[texture(5)]],
                            texture2d<float> vectors [[texture(6)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    constant Instance &i = list[in.id];
    float glyph = glyphs.sample(smooth, in.uv).r;
    float thumb = thumbs.sample(smooth, in.uv).r;
    // Not into the next slot, which is 128 wide.
    float2 slot = floor(in.uv * 16);
    float2 tint = tints.sample(smooth, clamp(in.uv, (slot + 0.5 / 128) / 16, (slot + 127.5 / 128) / 16)).rg;
    float wave = waveform.sample(smooth, in.uv).r;
    // FC_SCOPE_ in platform.h.
    float3 scope = i.width < 0.5 ? waves.sample(smooth, in.uv).rgb : vectors.sample(smooth, in.uv).rgb;
    if (any(in.point < i.clip.xy) || any(in.point > i.clip.zw)) discard_fragment();
    float alpha = 0;
    switch (int(i.kind)) {
    case kind_box: alpha = saturate(0.5 - box(in.point, i.rect, i.radius) * s.scale); break;
    case kind_border: alpha = saturate(0.5 + i.width * 0.5 * s.scale - abs(box(in.point, i.rect, i.radius) + i.width * 0.5) * s.scale); break;
    case kind_glyph: alpha = glyph; break;
    case kind_line: {
        float2 a = i.uv.xy, d = i.uv.zw - a, p = in.point - a;
        float dist = length(p - d * saturate(dot(p, d) / max(dot(d, d), 1e-6)));
        alpha = saturate(0.5 + (i.width * 0.5 - dist) * s.scale);
        break;
    }
    case kind_waveform: alpha = wave; break;
    case kind_scope: return float4(scope, max3(scope.r, scope.g, scope.b)); // light on what is below
    case kind_thumb: {
        // A row for each slot of the atlas, 16 by 16.
        float4 tone = palettes.sample(smooth, float2((thumb * 255 + 0.5) / 256, (slot.y * 16 + slot.x + 0.5) / 256));
        if (tone.a > 0.5) return float4(tone.rgb, 1);
        // In color; see `combine` in thumbnail.zig.
        float2 rb = thumb + (tint * 255 - 128) / 127;
        return float4(saturate(float3(rb.x, (thumb - 0.2126 * rb.x - 0.0722 * rb.y) / 0.7152, rb.y)), 1);
    }
    case kind_star: alpha = saturate(0.5 - star(in.point - (i.rect.xy + i.rect.zw) * 0.5, (i.rect.z - i.rect.x) * 0.5) * s.scale); break;
    case kind_wheel: {
        // From the outside: a dark edge, a thin ring of the colors, and a
        // dark plate with only a hint of them, not to bias the eye.
        float2 p = in.point - (i.rect.xy + i.rect.zw) * 0.5;
        float r = length(p), outer = (i.rect.z - i.rect.x) * 0.5, rim = outer - 4, plate = rim - 2.5;
        float2 to = p / max(r, 1e-3);
        float3 color = mix(i.color.rgb, wheel_color(to, 0.62, 0.17), saturate(0.5 + (rim - r) * s.scale));
        color = mix(color, wheel_color(to, 0.3, 0.055 * min(r / plate, 1.0f)), saturate(0.5 + (plate - r) * s.scale));
        alpha = saturate(0.5 + (outer - r) * s.scale);
        return float4(color * alpha, alpha);
    }
    }
    alpha *= i.color.a;
    return float4(i.color.rgb * alpha, alpha);
}

// The layers of single pixels: a pixel less its surroundings, or
// the other way round, by the logarithm of the light. Must match what Layers and InColors in
// detail.zig do for exports. `layer_across` and `layer_down` are `Compare` there, and the
// rest is `reduce`, `box` and `Enlarge`.
struct LayerRecipe { float4 weights; float full, reach, box, pad, bell[40]; };

static float layer_light(constant LayerRecipe &l, texture2d<float> red, texture2d<float> green, texture2d<float> blue, int2 at) {
    float3 v = 0;
    // Blur is of one color, as all is in monochrome, and needn't read the others.
    if (l.weights.x > 0) v.r = red.read(uint2(at)).r;
    if (l.weights.y > 0) v.g = green.read(uint2(at)).r;
    if (l.weights.z > 0) v.b = blue.read(uint2(at)).r;
    return dot(l.weights.xyz, min(v, l.full));
}
static float layer_log(float v) { return log2(max(v, 1e-7)); }

// A narrow blur reads each pixel for many others, so a group of threads, for this many
// pixels along the blur and to its side, reads them once for all. Checked by shaders.zig.
constant int group_along = 64, group_aside = 8, most_reach = 19;
constant int group_line = group_along + 2 * most_reach;

static float layer_sum(constant LayerRecipe &l, threadgroup const float *lines, int along, int aside) {
    threadgroup const float *from = lines + aside * group_line + along;
    float sum = 0;
    for (int i = 0; i <= 2 * int(l.reach); i++) sum += l.bell[i] * from[i];
    return sum;
}

[[max_total_threads_per_threadgroup(512)]]
kernel void layer_across(constant LayerRecipe &l [[buffer(0)]], texture2d<float, access::write> to [[texture(0)]],
                         texture2d<float> red [[texture(1)]], texture2d<float> green [[texture(2)]], texture2d<float> blue [[texture(3)]],
                         uint2 at [[thread_position_in_grid]], uint2 here [[thread_position_in_threadgroup]], uint2 threads [[threads_per_threadgroup]],
                         uint index [[thread_index_in_threadgroup]]) {
    threadgroup float lines[group_aside * group_line];
    int last = to.get_width() - 1, length = threads.x + 2 * int(l.reach);
    int2 first = int2(at - here) - int2(int(l.reach), 0);
    // Fewer threads at the ends of the picture share the work.
    for (int i = index; i < length * int(threads.y); i += threads.x * threads.y) {
        int x = i % length, y = i / length;
        lines[y * group_line + x] = layer_log(layer_light(l, red, green, blue, int2(clamp(first.x + x, 0, last), first.y + y)));
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    to.write(layer_sum(l, lines, here.x, here.y), at);
}
[[max_total_threads_per_threadgroup(512)]]
kernel void layer_down(constant LayerRecipe &l [[buffer(0)]], texture2d<float, access::write> to [[texture(0)]],
                       texture2d<float> red [[texture(1)]], texture2d<float> green [[texture(2)]], texture2d<float> blue [[texture(3)]],
                       texture2d<float> across [[texture(4)]], uint2 at [[thread_position_in_grid]], uint2 here [[thread_position_in_threadgroup]],
                       uint2 threads [[threads_per_threadgroup]], uint index [[thread_index_in_threadgroup]]) {
    threadgroup float lines[group_aside * group_line];
    int last = to.get_height() - 1, length = threads.y + 2 * int(l.reach);
    int2 first = int2(at - here) - int2(0, int(l.reach));
    for (int i = index; i < length * int(threads.x); i += threads.x * threads.y) {
        int y = i % length, x = i / length;
        lines[x * group_line + y] = across.read(uint2(first.x + x, clamp(first.y + y, 0, last))).r;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    to.write(l.weights.w * (layer_log(layer_light(l, red, green, blue, int2(at))) - layer_sum(l, lines, here.y, here.x)), at);
}
kernel void layer_reduce(constant LayerRecipe &l [[buffer(0)]], texture2d<float, access::write> to [[texture(0)]],
                         texture2d<float> red [[texture(1)]], texture2d<float> green [[texture(2)]], texture2d<float> blue [[texture(3)]],
                         uint2 at [[thread_position_in_grid]]) {
    int2 last = int2(red.get_width(), red.get_height()) - 1;
    float sum = 0;
    for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) sum += layer_light(l, red, green, blue, min(int2(at) * 4 + int2(x, y), last));
    to.write(layer_log(sum / 16), at);
}
kernel void layer_box(constant LayerRecipe &l [[buffer(0)]], constant int2 &way [[buffer(1)]],
                      texture2d<float, access::write> to [[texture(0)]], texture2d<float> from [[texture(1)]], uint2 at [[thread_position_in_grid]]) {
    int2 whole = int2(to.get_width(), to.get_height());
    int r = int(l.box), here = way.x > 0 ? at.x : at.y, size = way.x > 0 ? whole.x : whole.y;
    int first = max(here - r, 0), last = min(here + r, size - 1);
    float sum = 0;
    for (int i = first; i <= last; i++) sum += from.read(uint2(int2(at) + (i - here) * way)).r;
    to.write(sum / (last - first + 1), at);
}
kernel void layer_enlarge(constant LayerRecipe &l [[buffer(0)]], texture2d<float, access::write> to [[texture(0)]],
                          texture2d<float> red [[texture(1)]], texture2d<float> green [[texture(2)]], texture2d<float> blue [[texture(3)]],
                          texture2d<float> small [[texture(4)]], uint2 at [[thread_position_in_grid]]) {
    float2 last = float2(small.get_width(), small.get_height()) - 1;
    float2 p = clamp((float2(at) + 0.5) / 4 - 0.5, 0, last);
    uint2 a = uint2(p), b = min(a + 1, uint2(last));
    float upper = mix(small.read(a).r, small.read(uint2(b.x, a.y)).r, fract(p.x));
    float lower = mix(small.read(uint2(a.x, b.y)).r, small.read(b).r, fract(p.x));
    to.write(-l.weights.w * (mix(upper, lower, fract(p.y)) - layer_log(layer_light(l, red, green, blue, int2(at)))), at);
}
