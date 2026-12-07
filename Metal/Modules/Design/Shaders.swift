package let waveMetalShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

struct PulseUniforms {
    float4 viewport;
    float4 presentation;
    float4 bands;
    float4 impact;
    float4 texture;
    float4 character;
    float4 flow;
    float4 primary;
    float4 secondary;
    float4 accent;
    float4 tint;
    float4 touchA;
    float4 touchB;
    float4 touchC;
    float4 burst;
};

vertex VertexOut waveVertexShader(uint vertexID [[vertex_id]]) {
    float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    VertexOut out;
    out.position = float4(positions[vertexID], 0.0, 1.0);
    out.uv = positions[vertexID] * 0.5 + 0.5;
    return out;
}

// Modulo 289
float3 mod289(float3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
float2 mod289(float2 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
float3 permute(float3 x) { return mod289(((x * 34.0) + 1.0) * x); }

// 2D Simplex Noise
float snoise(float2 v) {
    const float4 C = float4(0.211324865405187,
                            0.366025403784439,
                           -0.577350269189626,
                            0.024390243902439);
    float2 i  = floor(v + dot(v, C.yy));
    float2 x0 = v -   i + dot(i, C.xx);
    float2 i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
    float4 x12 = x0.xyxy + C.xxzz;
    x12.xy -= i1;
    i = mod289(i);
    float3 p = permute(permute(i.y + float3(0.0, i1.y, 1.0))
                     + i.x + float3(0.0, i1.x, 1.0));
    float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
    m = m * m;
    m = m * m;
    float3 x = 2.0 * fract(p * C.www) - 1.0;
    float3 h = abs(x) - 0.5;
    float3 ox = floor(x + 0.5);
    float3 a0 = x - ox;
    m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
    float3 g;
    g.x  = a0.x  * x0.x  + h.x  * x0.y;
    g.yz = a0.yz * x12.xz + h.yz * x12.yw;
    return 130.0 * dot(m, g);
}

static_assert(sizeof(PulseUniforms) == 240, "Pulse uniform layout");

float3 pulseRipple(float2 uv, float2 aspect, float4 touch) {
    if (touch.w <= 0.0) { return float3(0.0); }
    const float2 offset = (uv - touch.xy) * aspect;
    const float distance = length(offset);
    if (distance >= 0.26) { return float3(0.0); }
    const float radius = 0.012 + touch.z * 0.37;
    const float band = (distance - radius) / (0.034 + touch.z * 0.038);
    const float tail = mix(0.29, 0.56, smoothstep(0.61, 1.0, touch.w));
    const float lifetime = smoothstep(0.0, 0.065, touch.z) * (1.0 - smoothstep(0.09, tail, touch.z));
    const float weight = exp(-band * band) * touch.w * lifetime * (1.0 - smoothstep(0.15, 0.26, distance));
    return float3(offset / max(0.016, distance) * weight, weight);
}

float pulseVeil(float distance, float softness) {
    return 1.0 - smoothstep(-softness, softness, distance);
}

fragment float4 waveFragmentShader(VertexOut in [[stage_in]], constant PulseUniforms &u [[buffer(0)]]) {
    const float2 size = max(float2(1.0), u.viewport.xy);
    const float height = mix(size.y * u.presentation.w, size.y, u.presentation.x);
    if (in.position.y >= height) { return float4(0.0); }

    const float pixels = min(size.x, height);
    const float center = clamp(size.y * u.presentation.y, height * 0.04, height * 0.96);
    const float2 anchor = (in.position.xy - float2(size.x * 0.5, center)) / pixels;
    const float sub = u.bands.x, bass = u.bands.y, mid = u.bands.z, treble = u.bands.w;
    const float flux = u.impact.y, beat = u.impact.z, loud = u.impact.w;
    const float width = u.texture.z, pan = u.texture.w, chaos = u.texture.y;
    const float dynamics = u.character.x, voice = u.character.y, section = u.character.z;
    const float inner = u.viewport.z, outer = u.flow.x, detail = u.flow.z;
    const float reduced = u.presentation.z;
    const float2 p = anchor / (1.0 + sub * 0.055);
    const float radius = length(p);
    const float2 turn = float2(-p.y, p.x);

    // Low-frequency flow moves through each sheet while its broad volume stays anchored.
    const float2 drift = float2(
        snoise(p * 1.65 + float2(3.2, outer * 0.75)),
        snoise(p.yx * 1.51 + float2(-outer * 0.62, 8.3))
    );
    const float2 main = p + turn * (drift.x * (0.36 + mid * 0.20) * u.flow.y + pan * 0.11)
                         + drift * smoothstep(0.12, 0.61, radius) * (0.13 + chaos * 0.10);
    const float2 lower = p + turn * (0.22 * drift.y - 0.13)
                          + float2(p.y * width, p.x * pan) * 0.13;
    const float fold = snoise(main * float2(1.55, 1.94) + float2(-inner * 0.66, 0.9));
    const float curl = snoise(lower * float2(2.07, 1.43) + float2(9.7, inner * 0.47));
    const float wake = snoise(p * float2(1.06, 1.67) + float2(outer * 0.43, -4.7));
    const float frontDistance = length((main + float2(-0.02, -0.02)) * float2(1.01, 0.89))
        - (0.38 + fold * 0.22 + section * 0.051);
    const float veilDistance = length((lower - float2(0.058, 0.20)) * float2(0.84, 1.05))
        - (0.43 + curl * 0.18);
    const float haloDistance = length((p + float2(0.038, 0.07)) * float2(0.88, 1.01))
        - (0.58 + wake * 0.15);
    const float halo = pulseVeil(haloDistance, 0.30);
    const float veil = pulseVeil(veilDistance, 0.19);
    const float front = pulseVeil(frontDistance, 0.11 + 0.04 * (1.0 - mid));

    // Broad plumes with a brighter spine. Their motion uses angular coordinates,
    // so a transient can reach the screen edge while the sheets stay in place.
    const float2 rayPoint = p + turn * (width * 0.10 + drift.y * 0.24 * radius);
    const float2 direction = normalize(rayPoint + float2(0.00001, 0.00003));
    const float crest = snoise(direction * (2.65 + chaos * 0.85) + float2(outer * 0.48, -outer * 0.22));
    const float lengthNoise = snoise(direction * 1.71 + float2(4.1, outer * 0.37));
    const float reach = 0.57 + 0.23 * lengthNoise + 0.21 * bass + 0.12 * dynamics;
    const float sweep = smoothstep(0.20, 0.43, radius) * (1.0 - smoothstep(reach * 0.53, reach, radius));
    const float gate = 0.18 + 0.27 * bass + 0.11 * u.character.w;
    float plume = sweep * smoothstep(0.22, 0.70, crest) * gate * (1.0 - reduced * 0.93);
    float spine = sweep * smoothstep(0.54, 0.81, crest) * gate * (0.26 + 0.22 * treble + 0.22 * flux)
                  * (1.0 - reduced);
    if (u.burst.y > 0.0 && reduced < 0.5) {
        const float travel = u.burst.x * (2.0 - u.burst.x);
        const float seed = u.burst.z;
        const float spoke = snoise(direction * 2.85 + float2(seed * 0.48, -seed * 0.22));
        const float throwLength = 0.78 + 0.27 * snoise(direction * 1.71 + float2(4.1, seed * 0.37))
            + u.burst.y * 0.33;
        const float tip = 0.14 + travel * throwLength;
        const float spread = 0.045 + 0.07 * travel;
        const float front = 1.0 - smoothstep(tip - spread * 0.48, tip + spread * 0.55, radius);
        const float tail = smoothstep(max(0.02, tip - 0.27 - travel * 0.35), tip - spread, radius);
        const float pulse = u.burst.y * (0.82 + 0.18 * u.burst.w * direction.x)
            * (1.0 - smoothstep(0.46, 1.0, u.burst.x));
        plume += smoothstep(0.12, 0.68, spoke) * front * tail * pulse * 1.04;
        spine += smoothstep(0.45, 0.76, spoke) * front * tail * pulse * (0.50 + 0.21 * treble);
    }

    const float contourWidth = clamp(fwidth(frontDistance), 0.006, 0.06);
    const float rim = (1.0 - smoothstep(0.012, 0.043 + contourWidth, abs(frontDistance + 0.017)))
        * smoothstep(-0.31, 0.44, fold + curl * 0.49) * (0.24 + 0.22 * voice + 0.11 * treble);
    const float ribbonDistance = abs(lower.y * 1.15 - curl * 0.29 + fold * 0.22 - 0.08);
    const float ribbon = pulseVeil(ribbonDistance - 0.028 - voice * 0.012, 0.064)
        * front * veil * smoothstep(-0.33, 0.43, curl - fold);
    float grain = 0.0;
    if (detail > 0.68) {
        grain = snoise(main * 5.3 + float2(inner * 0.61, 8.9)) * (0.05 + treble * 0.085);
    }
    const float temperature = u.texture.x;
    const float3 cool = mix(u.secondary.rgb, float3(0.10, 0.68, 0.89), 0.19);
    const float3 warm = mix(u.accent.rgb, float3(1.0, 0.43, 0.22), 0.16 + temperature * 0.23);
    const float3 core = mix(u.primary.rgb, u.tint.rgb, 0.28);
    const float wash = smoothstep(-0.40, 0.63, wake + p.y * 0.29);
    const float3 background = mix(warm, cool, wash);
    const float3 stream = mix(core, cool, smoothstep(-0.31, 0.63, curl + fold * 0.42));
    const float3 skin = mix(core, warm, smoothstep(-0.16, 0.71, fold + curl * 0.16 + grain));
    const float3 reflected = mix(0.62 * cool, float3(0.95, 0.93, 1.0), 0.28 + temperature * 0.18);
    const float3 gleam = mix(warm, float3(1.0, 0.94, 0.81), 0.44 + temperature * 0.15);
    const float glow = 0.65 + 0.35 * u.flow.w;

    float4 color = float4(background * halo * 0.36, halo * 0.36);
    const float jetAlpha = saturate(plume * 0.66 + spine * 0.44);
    const float3 jetColor = mix(background, gleam, saturate(spine * 1.1 + 0.25));
    color = mix(color, float4(jetColor, 1.0), jetAlpha);
    color = mix(color, float4(stream, 1.0), veil * 0.70);
    color = mix(color, float4(skin, 1.0), front * 0.84);
    const float depth = smoothstep(-0.46, 0.55, fold - curl * 0.48);
    color.rgb *= mix(0.92 + depth * 0.12, 0.71 + depth * 0.29 + loud * 0.13, u.viewport.w);
    color.rgb += (gleam * rim * 0.65 + reflected * ribbon * 0.32 + jetColor * spine * 0.17) * glow * color.a;
    color.rgb = mix(color.rgb, gleam * color.a, min(0.12, 0.085 * loud + 0.06 * beat));

    if (u.touchA.w + u.touchB.w + u.touchC.w > 0.0 && reduced < 0.5) {
        const float2 uv = in.position.xy / size;
        const float2 aspect = size / pixels;
        const float3 ripple = pulseRipple(uv, aspect, u.touchA) + pulseRipple(uv, aspect, u.touchB)
            + pulseRipple(uv, aspect, u.touchC);
        if (ripple.z > 0.001) {
            const float refraction = snoise((main + ripple.xy * 0.14) * float2(1.55, 1.94)
                + float2(-inner * 0.66, 0.9)) - fold;
            color.rgb += (core - cool) * refraction * 0.42 * color.a;
            color.rgb = mix(color.rgb, gleam * color.a, saturate(ripple.z * 0.37));
        }
    }

    const float top = smoothstep(0.0, min(pixels * 0.18, height * 0.19), in.position.y);
    const float bottom = 1.0 - smoothstep(height - pixels * 0.12, height, in.position.y);
    return float4(clamp(color.rgb, float3(0.0), float3(color.a)), color.a) * top * bottom;
}

struct MixBurstUniforms {
    float2 resolution;
    float2 origin;
    float time;
    float isDark;
    float cornerRadius;
    float padding;
};

fragment float4 mixBurstFragmentShader(
    VertexOut in [[stage_in]],
    constant MixBurstUniforms &u [[buffer(0)]]
) {
    float2 res = max(u.resolution, float2(1.0));
    float scale = min(res.x, res.y) / 390.0;
    float2 pixel = in.position.xy;
    float2 offset = pixel - u.origin;
    float distance = length(offset);
    float angle = atan2(offset.y, offset.x);
    float t = u.time;
    float progress = clamp((t - 0.04) / 0.55, 0.0, 1.0);
    float farthest = length(max(u.origin, res - u.origin));
    float radius = farthest * (1.0 - pow(1.0 - progress, 1.6));
    float ripple = sin(angle * 5.0 - t * 12.0) * 2.0 * scale * (1.0 - progress);
    float front = (distance - radius - ripple) / scale;
    float launch = smoothstep(0.01, 0.07, t) * (1.0 - smoothstep(0.40, 0.65, t));
    float shock = (exp(-front * front / 55.0) * 0.14
                 + exp(-front * front / 650.0) * 0.06) * launch;
    float core = exp(-distance * distance / (2500.0 * scale * scale))
                 * exp(-pow((t - 0.08) / 0.07, 2.0)) * 0.08;

    // Signed distance to the screen contour. Multiple continuous falloffs create
    // a luminous inner bloom rather than a hard stroked rectangle.
    float corner = u.cornerRadius;
    float2 q = abs(pixel - res * 0.5) - (res * 0.5 - corner - 1.5 * scale);
    float sdf = length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - corner;
    float edge = abs(sdf) / scale;
    float localArrival = 0.04 + 0.55 * (1.0 - pow(max(0.0, 1.0 - distance / max(farthest, 1.0)), 0.625));
    float arrival = exp(-pow((t - localArrival) / 0.10, 2.0));
    float settle = smoothstep(0.18, 0.55, t) * (1.0 - smoothstep(0.65, 1.30, t));
    float flow = 0.82 + 0.18 * sin(pixel.y / res.y * 9.0 - pixel.x / res.x * 5.0 - t * 3.5);
    float rim = exp(-edge * edge / 6.0) * 0.40
              + exp(-edge * edge / 55.0) * 0.20
              + exp(-edge * edge / 220.0) * 0.05;
    float glow = rim * (settle * flow + arrival * 0.20);
    float phase = pixel.x / res.x * 0.65 + pixel.y / res.y * 0.45 - t * 0.18;
    float hueFlow = 0.5 + 0.5 * sin(6.2831853 * phase);
    float3 color = mix(float3(0.20, 0.48, 1.0), float3(0.94, 0.18, 0.65), hueFlow);
    float warmth = pow(0.5 + 0.5 * sin(6.2831853 * phase + 1.6), 5.0);
    color = mix(color, float3(1.0, 0.46, 0.22), warmth * 0.65);
    float alpha = clamp(shock + core + glow, 0.0, 0.60);
    alpha *= 1.0 - smoothstep(0.0, 2.0 * scale, sdf);
    alpha *= u.isDark > 0.5 ? 1.0 : 0.82;
    return float4(color * alpha, alpha);
}

"""
