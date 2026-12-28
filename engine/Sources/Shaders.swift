// The Metal shaders, compiled when the app starts so there is no library file to ship.
let shaderSource = #"""
#include <metal_stdlib>
using namespace metal;

struct Full { float4 pos [[position]]; float2 uv; };
struct Quad { float4 pos [[position]]; float2 px; };

vertex Full full_vs(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2);
    return { float4(p * float2(2, -2) + float2(-1, 1), 0, 1), p };
}

/// A rectangle in output pixels.
vertex Quad quad_vs(uint i [[vertex_id]], constant float4 &r [[buffer(0)]], constant float2 &out [[buffer(1)]]) {
    float2 p = r.xy + float2(i & 1, i >> 1) * r.zw;
    return { float4(p / out * float2(2, -2) + float2(-1, 1), 0, 1), p };
}

constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);

static float noise(float2 p) { return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715)))); }

static float box(float2 p, float2 half_size, float r) {
    r = min(r, min(half_size.x, half_size.y));
    float2 q = abs(p) - half_size + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// --- YUV to RGB ---

struct Convert { float2 range; };
fragment float4 yuv_fs(Full in [[stage_in]], texture2d<float> y [[texture(0)]], texture2d<float> c [[texture(1)]], constant Convert &k [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float l = y.sample(s, in.uv).r;
    float2 uv = c.sample(s, in.uv).rg - 0.5;
    if (k.range.x > 0) { l = (l - 16.0 / 255.0) * 255.0 / 219.0; uv *= 255.0 / 224.0; }
    return float4(saturate(float3(l + 1.5748 * uv.y, l - 0.1873 * uv.x - 0.4681 * uv.y, l + 1.8556 * uv.x)), 1);
}

// --- Backgrounds ---

struct Paper { float4 c[4]; float2 out; float seed; float kind; float blur; float aspect; };

static float2 hash2(float2 p) { p = float2(dot(p, float2(127.1, 311.7)), dot(p, float2(269.5, 183.3))); return -1.0 + 2.0 * fract(sin(p) * 43758.5453); }
static float grad_noise(float2 p) {
    float2 i = floor(p), f = fract(p), u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(mix(dot(hash2(i), f), dot(hash2(i + float2(1, 0)), f - float2(1, 0)), u.x),
               mix(dot(hash2(i + float2(0, 1)), f - float2(0, 1)), dot(hash2(i + float2(1, 1)), f - float2(1, 1)), u.x), u.y);
}
static float3 lin(float3 c) { return pow(c, 2.2); }

/// The height of a sheet of silk at `p`. Broad folds, bent by slower ones.
static float silk(float2 p, float seed) {
    float2 q = p + seed;
    float2 w = float2(grad_noise(q * 0.55), grad_noise(q * 0.55 + 7.3));
    float2 r = q + 1.25 * w;
    float a = grad_noise(r * 0.8 + 2.1);
    // Folds run mostly one way, like cloth that hangs from a corner.
    float along = dot(r, normalize(float2(0.62, 1.0))) * 1.9 + a * 2.6;
    float folds = sin(along * 2.1) * 0.5 + 0.5;
    return folds * folds * 0.62 + a * 0.55;
}

/// Four pigments on hanging silk, lit from the upper left. It varies slowly, so that what lies on it stays readable.
fragment float4 paper_fs(Full in [[stage_in]], constant Paper &u [[buffer(0)]]) {
    float2 p = (in.uv - 0.5) * float2(u.out.x / u.out.y, 1.0);
    if (u.kind < 0.5) return float4(u.c[0].rgb, 1);
    float2 q = p * 0.78;
    float e = 0.012, h = silk(q, u.seed);
    float2 slope = float2(silk(q + float2(e, 0), u.seed) - h, silk(q + float2(0, e), u.seed) - h) / e;
    float3 n = normalize(float3(-slope * 0.34, 1.0)), sun = normalize(float3(-0.55, -0.75, 0.9));
    float lit = saturate(dot(n, sun)), sheen = pow(saturate(dot(n, normalize(sun + float3(0, 0, 1)))), 26.0);
    float g = grad_noise(q * 0.7 + u.seed * 1.7 + 3.3) * 1.5 + 0.5;
    // From the shadows up: the darkest pigment, the deep one, the main one, and the light one on the crests.
    float tone = saturate(lit * 1.18 - 0.12 + (h - 0.35) * 0.35);
    float3 deep = lin(u.c[0].rgb), low = lin(u.c[3].rgb), mid = lin(u.c[1].rgb), high = lin(u.c[2].rgb);
    float3 col = mix(deep, low, smoothstep(0.05, 0.48, tone));
    col = mix(col, mid, smoothstep(0.38, 0.80, tone));
    col = mix(col, high, smoothstep(0.80, 1.06, tone + 0.18 * smoothstep(0.5, 1.0, g)) * 0.85);
    col += high * sheen * 0.10;
    col *= 1.06 - 0.30 * dot(p, p);
    col = pow(saturate(col), 1.0 / 2.2);
    col += (noise(in.pos.xy) - 0.5) / 160.0;
    return float4(col, 1);
}

/// The light a picture throws around itself: the picture blurred, brightest at its edge and gone at the border of the output.
/// `k.xy` is the picture's half size, as a share of the output's, and `k.z` the strength.
fragment float4 glow_fs(Full in [[stage_in]], texture2d<float> t [[texture(0)]], constant float4 &k [[buffer(0)]]) {
    float2 p = in.uv * 2.0 - 1.0, uv = p / k.xy * 0.5 + 0.5;
    float3 sum = 0; float n = 0;
    float lod = max(log2(float(t.get_width()) / 22.0), 0.0);
    for (int i = 0; i < 40; i++) {
        float m = (float(i) + 0.5) / 40.0, th = float(i) * 2.39996;
        float2 at = uv + float2(cos(th), sin(th)) * sqrt(m) * 0.30;
        float w = exp(-2.2 * m);
        sum += lin(t.sample(smooth, clamp(at, 0.02, 0.98), level(lod)).rgb) * w; n += w;
    }
    float2 past = max(abs(p) - k.xy * 0.96, 0.0) / (1.0 - k.xy * 0.96);
    float fall = pow(saturate(1.0 - length(past)), 2.4) * k.z;
    float3 c = pow(saturate(sum / n), 1.0 / 2.2);
    c += (noise(in.pos.xy) - 0.5) / 180.0;
    return float4(saturate(c) * fall, fall);
}

/// Fills the frame with a picture, cropped to fit.
fragment float4 picture_fs(Full in [[stage_in]], texture2d<float> t [[texture(0)]], constant Paper &u [[buffer(0)]]) {
    float a = u.out.x / u.out.y;
    float2 uv = in.uv - 0.5;
    if (a > u.aspect) uv.y *= u.aspect / a; else uv.x *= a / u.aspect;
    uv += 0.5;
    if (u.blur <= 0.001) return float4(t.sample(smooth, uv).rgb, 1);
    float lod = log2(max(float(t.get_width()) * u.blur * 0.02, 1.0));
    float3 sum = 0; float n = 0;
    float r = u.blur * 0.09;
    for (int i = 0; i < 48; i++) {
        float k = (float(i) + 0.5) / 48.0, th = float(i) * 2.39996;
        float2 o = float2(cos(th), sin(th)) * sqrt(k) * r;
        float w = exp(-2.0 * k);
        sum += t.sample(smooth, uv + o * float2(1, a), level(lod)).rgb * w; n += w;
    }
    return float4(sum / n + (noise(in.pos.xy) - 0.5) / 200.0, 1);
}

// --- The recording on its background ---

struct Scene {
    float4 view_a;      // the part of the canvas in view when the shutter opens: origin and size
    float4 view_b;      // and when it closes
    float4 paper;       // the part of the background in view, 0 to 1
    float4 card;        // origin and size on the canvas
    float2 out;
    float2 tex;
    float radius, shadow, bezel, rim;
    int taps; float light; float2 spare;
};

/// Catmull-Rom, for text that is shown larger than it was recorded.
static float3 sharp(texture2d<float> t, float2 uv, float2 size) {
    float2 p = uv * size, c = floor(p - 0.5) + 0.5, f = p - c;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f)), w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f);
    float2 w12 = w1 + w2, o = w2 / w12;
    float2 t0 = (c - 1.0) / size, t3 = (c + 2.0) / size, t12 = (c + o) / size;
    float4 s = float4(0);
    s += float4(t.sample(smooth, float2(t12.x, t0.y), level(0)).rgb, 1) * w12.x * w0.y;
    s += float4(t.sample(smooth, float2(t0.x, t12.y), level(0)).rgb, 1) * w0.x * w12.y;
    s += float4(t.sample(smooth, t12, level(0)).rgb, 1) * w12.x * w12.y;
    s += float4(t.sample(smooth, float2(t3.x, t12.y), level(0)).rgb, 1) * w3.x * w12.y;
    s += float4(t.sample(smooth, float2(t12.x, t3.y), level(0)).rgb, 1) * w12.x * w3.y;
    return saturate(s.rgb / s.a);
}

// Clamped, because tanh of a large number is not a number in fast maths.
static float shade(float d, float sigma) { return 0.5 - 0.5 * tanh(clamp(d / sigma * 1.1, -8.0, 8.0)); }

fragment float4 scene_fs(Full in [[stage_in]], constant Scene &u [[buffer(0)]],
                         texture2d<float> paper [[texture(0)]], texture2d<float> screen [[texture(1)]]) {
    float3 back = paper.sample(smooth, u.paper.xy + in.uv * u.paper.zw).rgb;
    float2 center = u.card.xy + u.card.zw * 0.5, half_size = u.card.zw * 0.5;
    float grain = noise(in.pos.xy);
    float3 sum = 0; float alpha = 0, dark = 0;
    int n = max(u.taps, 1);
    for (int i = 0; i < n; i++) {
        float k = n == 1 ? 0.5 : (float(i) + grain) / float(n);
        float4 v = mix(u.view_a, u.view_b, k);
        float2 p = v.xy + in.uv * v.zw;
        float px = v.z / u.out.x;                       // canvas units per output pixel
        float d = box(p - center, half_size + u.bezel, u.radius + u.bezel);
        float cover = saturate(0.5 - d / px);
        // Two shadows: a wide one from the room, and a tight one where the card meets the wall.
        float room = shade(box(p - center - float2(0, 26), half_size + u.bezel - 10, u.radius + 24), 62.0);
        float touch = shade(box(p - center - float2(0, 5), half_size + u.bezel - 1, u.radius + 3), 9.0);
        dark += (1.0 - (1.0 - 0.62 * u.shadow * room) * (1.0 - 0.30 * u.shadow * touch)) * (1.0 - cover);
        if (cover > 0.0) {
            float3 c;
            float inner = box(p - center, half_size, u.radius);
            float2 uv = (p - u.card.xy) / u.card.zw;
            float density = u.tex.x / u.card.z * px;    // recorded pixels per output pixel
            if (density < 1.0 && n == 1) c = sharp(screen, uv, u.tex);
            else c = screen.sample(smooth, uv, level(max(log2(density) - 0.3, 0.0))).rgb;
            if (u.bezel > 0.0) {
                float edge = saturate(0.5 - inner / px);
                float lip = smoothstep(u.bezel, u.bezel - 2.5, inner) ;
                c = mix(mix(float3(0.42, 0.43, 0.45), float3(0.025), lip), c, edge);
            } else {
                // A hairline of light keeps dark windows from sinking into dark backgrounds.
                float line = saturate(1.0 - abs(inner + 0.8) / max(px, 0.9)) * u.rim;
                c = mix(c, float3(1), line);
            }
            sum += c * cover; alpha += cover;
        }
    }
    float inv = 1.0 / float(n);
    return float4(back * (1.0 - dark * inv) * (1.0 - alpha * inv) + sum * inv, 1);
}

// --- The pointer ---

struct Pointer { float4 a, b; float2 hot; float alpha; int taps; };

fragment float4 pointer_fs(Quad in [[stage_in]], constant Pointer &u [[buffer(0)]], texture2d<float> t [[texture(0)]]) {
    float4 sum = 0;
    int n = max(u.taps, 1);
    float grain = noise(in.pos.xy);
    for (int i = 0; i < n; i++) {
        float k = n == 1 ? 0.5 : (float(i) + grain) / float(n);
        float4 r = mix(u.a, u.b, k);                    // tip and size in output pixels
        float2 uv = (in.px - r.xy) / r.zw + u.hot;
        if (all(uv >= 0.0) && all(uv <= 1.0)) {
            float lod = max(log2(float(t.get_width()) / r.z) - 0.4, 0.0);
            sum += t.sample(smooth, uv, level(lod));
        }
    }
    return sum / float(n) * u.alpha;
}

struct Ring { float2 at; float radius, width, alpha, fill; float4 color; };
fragment float4 ring_fs(Quad in [[stage_in]], constant Ring &u [[buffer(0)]]) {
    float d = length(in.px - u.at) - u.radius;
    float line = saturate(u.width * 0.5 + 0.5 - abs(d)), disc = saturate(0.5 - d);
    return u.color * (line * u.alpha + disc * u.fill);
}

// --- The webcam ---

struct Cam { float4 rect; float2 out; float radius, alpha, shadow, cut, mirror, aspect, blur, spare; };

fragment float4 cam_fs(Quad in [[stage_in]], constant Cam &u [[buffer(0)]], texture2d<float> t [[texture(0)]], texture2d<float> mask [[texture(1)]]) {
    float2 half_size = u.rect.zw * 0.5, c = u.rect.xy + half_size;
    float d = box(in.px - c, half_size, u.radius);
    float2 uv = (in.px - u.rect.xy) / u.rect.zw - 0.5;
    float a = u.rect.z / u.rect.w;
    if (a > u.aspect) uv.y *= u.aspect / a; else uv.x *= a / u.aspect;
    uv += 0.5;
    if (u.mirror > 0.5) uv.x = 1.0 - uv.x;
    float density = float(t.get_width()) * min(1.0, a / u.aspect) / u.rect.z;
    float3 col = t.sample(smooth, uv, level(max(log2(density) - 0.3, 0.0))).rgb;
    float person = 1;
    if (u.cut > 0.0 || u.blur > 0.0) person = smoothstep(0.25, 0.75, mask.sample(smooth, uv, level(0)).r);
    if (u.blur > 0.0) {
        float3 soft = 0; float n = 0, r = 0.035;
        float lod = log2(max(float(t.get_width()) * 0.012, 1.0));
        for (int i = 0; i < 32; i++) {
            float k = (float(i) + 0.5) / 32.0, th = float(i) * 2.39996;
            float2 o = uv + float2(cos(th), sin(th) * u.aspect) * sqrt(k) * r;
            // Leaves the person out of their own background, so no halo forms around them.
            float w = 1.02 - mask.sample(smooth, o, level(0)).r;
            soft += t.sample(smooth, o, level(lod)).rgb * w; n += w;
        }
        col = mix(soft / n, col, person);
    }
    float inside = saturate(0.5 - d) * mix(1.0, person, u.cut);
    float room = shade(box(in.px - c - float2(0, u.rect.w * 0.05), half_size - u.rect.w * 0.02, u.radius), u.rect.w * 0.13);
    float dark = 0.5 * u.shadow * room * (1.0 - u.cut) * (1.0 - inside);
    return float4(col * inside, inside + dark * (1.0 - inside)) * u.alpha;
}

// --- Captions and shortcuts ---

fragment float4 label_fs(Quad in [[stage_in]], constant float4 &r [[buffer(0)]], constant float &alpha [[buffer(1)]], texture2d<float> t [[texture(0)]]) {
    return t.sample(smooth, (in.px - r.xy) / r.zw, level(0)) * alpha;
}
"""#
