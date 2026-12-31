/// The whole cursor in one fragment shader, compiled at launch so the build needs no Metal toolchain.
///
/// A signed distance field gives the edge. Its gradient plus a rounded bevel profile gives a
/// surface normal, and each material is just a different way to light that normal:
/// glass bends the captured screen through it, metal mirrors a fake studio, ink and clay shade it.
enum Shader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct U { float4 view, screen, motion, anim, misc, dot, image; };
    struct V { float4 pos [[position]]; };

    vertex V vmain(uint vid [[vertex_id]]) {
        V o;
        o.pos = float4(float2((vid << 1) & 2, vid & 2) * 2.0 - 1.0, 0.0, 1.0);
        return o;
    }

    constant float CANVAS = 96.0;   // Shapes.canvas
    constant float RANGE = 12.0;    // Shapes.range

    // Distance to the edge in points, positive inside, blended between the old and the new shape.
    static float dist(texture2d<float> a, texture2d<float> b, sampler s, float2 q, float m) {
        float2 uv = q / CANVAS + 0.5;
        return (mix(a.sample(s, uv, level(0.0)).r, b.sample(s, uv, level(0.0)).r, m) * 2.0 - 1.0) * RANGE;
    }

    // Premultiplied alpha.
    static float4 over(float4 top, float4 under) { return top + under * (1.0 - top.a); }

    fragment float4 fmain(V in [[stage_in]], constant U &u [[buffer(0)]],
                          texture2d<float> sdfA [[texture(0)]], texture2d<float> sdfB [[texture(1)]],
                          texture2d<float> screenTex [[texture(2)]], texture2d<float> imageTex [[texture(3)]],
                          sampler lin [[sampler(0)]]) {
        float2 frag = in.pos.xy;
        float2 rel = frag - u.view.zw;                              // pixels from the hotspot
        float ppp = u.motion.w * (1.0 - 0.13 * u.anim.y);           // pixels per point, squashed while pressed
        float2 dir = u.motion.xy;
        float along = dot(rel, dir);
        // Undo the stretch: longer along the direction of travel, thinner across it.
        float2 q = (dir * (along / u.motion.z) + (rel - dir * along) * sqrt(u.motion.z)) / ppp;
        float px = 1.0 / ppp;
        float4 col = float4(0.0);

        if (u.misc.z > 0.5) {
            float2 uv = (q + u.image.zw) / u.image.xy;
            if (all(uv >= 0.0) && all(uv <= 1.0)) col = imageTex.sample(lin, uv, level(0.0));
        } else {
            int material = int(u.misc.x);
            float m = u.anim.x;
            float d = dist(sdfA, sdfB, lin, q, m);

            float ds = dist(sdfA, sdfB, lin, q - float2(1.0, 2.2), m);
            col = float4(0.0, 0.0, 0.0, 0.32 * smoothstep(-6.5, 1.0, ds));   // soft shadow

            float ripple = u.anim.z;
            if (ripple >= 0.0) {
                float r = length(rel) / u.motion.w;
                float radius = mix(4.0, 22.0, 1.0 - (1.0 - ripple) * (1.0 - ripple));
                float fade = 1.0 - ripple;
                float dark = (1.0 - smoothstep(1.2, 2.4, abs(r - radius))) * fade * 0.20;
                float light = (1.0 - smoothstep(0.5, 1.3, abs(r - radius))) * fade * 0.75;
                col = over(float4(light), over(float4(0.0, 0.0, 0.0, dark), col));
            }

            if (d > -2.0) {
                float e = 0.75;
                float2 g = float2(dist(sdfA, sdfB, lin, q + float2(e, 0.0), m) - dist(sdfA, sdfB, lin, q - float2(e, 0.0), m),
                                  dist(sdfA, sdfB, lin, q + float2(0.0, e), m) - dist(sdfA, sdfB, lin, q - float2(0.0, e), m)) / (2.0 * e);
                float gl = length(g);
                float2 gn = gl > 1e-4 ? g / gl : float2(0.0);       // points into the shape
                float w = material == 3 ? 9.0 : (material == 1 ? 7.5 : 6.0);   // bevel width, points
                float t = clamp(d / w, 0.0, 1.0);
                float slope = (1.0 - t) / sqrt(max(2.0 * t - t * t, 0.04)) * min(gl, 1.0);   // quarter-circle bevel
                float3 n = normalize(float3(-gn * slope, 1.0));
                float3 L = normalize(float3(-0.52, -0.68, 0.52));   // light from the top left
                float3 H = normalize(L + float3(0.0, 0.0, 1.0));
                float ndl = dot(n, L);
                float ndh = max(dot(n, H), 0.0);
                float rim = pow(1.0 - n.z, 1.6);
                float3 rgb = float3(0.0);
                float alpha = 1.0;
                float4 outline = float4(0.0, 0.0, 0.0, 0.30);       // hairline just outside the edge
                float outlineWidth = 0.7;

                if (material == 0) {                                // glass
                    float lit = rim * rim * max(ndl, 0.0) * 0.7 + pow(ndh, 70.0) * 0.7 + (1.0 - smoothstep(0.0, 0.8, d)) * 0.22;
                    float shade = rim * max(-ndl, 0.0) * 0.6;
                    if (u.misc.y > 0.5) {
                        float2 base = u.screen.xy + frag * u.misc.w;
                        float2 bend = gn * pow(1.0 - t, 3.0) * 4.6 * u.motion.w * u.misc.w;   // pull inwards, hardest at the rim
                        float3 s;                                   // split the colours a little, like real glass
                        s.r = screenTex.sample(lin, (base + bend * 0.97) / u.screen.zw, level(0.0)).r;
                        s.g = screenTex.sample(lin, (base + bend) / u.screen.zw, level(0.0)).g;
                        s.b = screenTex.sample(lin, (base + bend * 1.03) / u.screen.zw, level(0.0)).b;
                        rgb = s * (1.0 - shade) + lit;
                    } else {                                        // no screen access: frosted glass, a milky veil
                        float veil = 0.40 + lit;
                        alpha = clamp(veil + shade * 0.7, 0.0, 1.0);
                        rgb = float3(clamp(veil / alpha, 0.0, 1.0));
                        col *= 1.0 - clamp(d / px + 0.5, 0.0, 1.0);    // its own shadow must not show through it
                    }
                } else if (material == 1) {                         // metal: mirror a horizon and a sky
                    float3 r = reflect(float3(0.0, 0.0, -1.0), n);
                    float up = -r.y + 0.22 - r.x * 0.25;
                    float3 sky = mix(float3(0.62, 0.66, 0.72), float3(1.0), smoothstep(0.0, 0.85, up));
                    float3 ground = mix(float3(0.07, 0.07, 0.09), float3(0.42, 0.42, 0.44), smoothstep(0.0, 0.9, -up));
                    rgb = mix(ground, sky, smoothstep(-0.05, 0.05, up));
                    rgb += pow(ndh, 90.0) * 0.7;
                    rgb *= mix(0.82, 1.0, smoothstep(0.0, 1.4, d));
                    outline.a = 0.35;
                } else if (material == 2) {                         // ink: black gloss, white edge so it shows on dark
                    rgb = float3(0.04, 0.04, 0.055);
                    rgb += rim * max(ndl, 0.0) * float3(0.42, 0.46, 0.55) + pow(ndh, 70.0) * 0.95;
                    rgb += rim * max(-ndl, 0.0) * float3(0.06, 0.07, 0.10);
                    outline = float4(1.0, 1.0, 1.0, 0.9);
                    outlineWidth = 1.1;
                } else {                                            // clay: matte, soft, a little darker at the edge
                    rgb = float3(0.84, 0.60, 0.50) * clamp(0.70 + ndl * 0.46, 0.0, 1.2);
                    rgb *= mix(0.84, 1.0, smoothstep(0.0, 3.0, d));
                    rgb += pow(ndh, 10.0) * 0.10;
                    outline = float4(0.26, 0.14, 0.10, 0.30);
                }

                float inside = clamp(d / px + 0.5, 0.0, 1.0);
                float edge = clamp((d + outlineWidth) / px + 0.5, 0.0, 1.0) * (1.0 - inside);
                col = over(float4(outline.rgb, 1.0) * outline.a * edge, col);
                col = over(float4(clamp(rgb, 0.0, 1.0), 1.0) * inside * alpha, col);
            }
        }

        if (u.dot.z > 0.5) {                                        // where the real pointer is
            float r = length(rel - u.dot.xy) / u.dot.w;
            float inner = 1.0 - smoothstep(1.8, 2.6, r);
            float outer = (1.0 - smoothstep(2.8, 3.6, r)) * 0.6;
            col = over(float4(inner), over(float4(0.0, 0.0, 0.0, outer), col));
        }
        return col * u.anim.w;
    }
    """
}
