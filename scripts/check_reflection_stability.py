"""Optional offscreen regression checks. Run with Python, ModernGL and EGL.

Rasterized player and terrain edges exercise deceleration and grid alignment.
Static rows then isolate frame-dependent shadow and reflection sampling.
"""
from array import array
from pathlib import Path

import moderngl

from validate_and_package import preprocess

ROOT = Path(__file__).resolve().parents[1] / "shaders"
VERTEX = """#version 330
void main() {
    vec2 p = vec2(gl_VertexID == 1 ? 3 : -1, gl_VertexID == 2 ? 3 : -1);
    gl_Position = vec4(p, 0, 1);
}
"""
WIDTH, FRAMES = 160, 64


def check_player_slide(ctx, quality):
    """Rasterize an oblique edge, then run all three receiver paths without TAA."""
    size = (1024, 2048, 2048, 4096)[quality]
    distance = (96, 128, 160, 192)[quality]
    matrices = """
uniform vec2 motion;
uniform float scale;
uniform bool player, alignGrid;
mat4 mv = mat4(1,0,0,0, 0,0,1,0, 0,-1,0,0, motion,0,1);
mat4 sp = mat4(scale,0,0,0, 0,scale,0,0, 0,0,-1./256.,0, 0,0,0,1);
"""
    cast = ctx.program(
        vertex_shader="#version 330\n" + preprocess(str(ROOT / "lib/util/space.glsl")) + matrices + """
uniform float resolution;
void main() {
    float y = gl_VertexID < 2 ? -0.65 : 0.65;
    float x = gl_VertexID % 2 == 0 ? -0.7 : 0.013 + 0.31*y;
    vec3 p = vec3(x, 0, -y);
    if (!player) p.xz -= motion * vec2(1., -1.);
    gl_Position = projectShadowCaster(sp * mv * vec4(p, 1.), p, mv, sp,
                                      vec2(resolution), player && alignGrid);
}
""", fragment_shader="""#version 330
uniform bool player, alignGrid;
out vec4 result;
void main() { result = vec4(gl_FragCoord.z, 0., 1., (player && alignGrid) ? 0. : 1.); }
""")
    source = preprocess(str(ROOT / "lib/lighting/shadows.glsl"))
    source = source.replace("#define SHADOW_QUALITY 2", f"#define SHADOW_QUALITY {quality}")
    receive = ctx.program(vertex_shader=VERTEX, fragment_shader="#version 330\n" + source + matrices + """
uniform sampler2D shadow;
uniform int frame;
out vec4 result;
void main() {
    float y = (gl_FragCoord.y / 8.0 - 0.5) * 0.4;
    float x = (gl_FragCoord.x / 160.0 - 0.5) * 0.32 + 0.013 + 0.31*y;
    // Test a flat receiver and a tilted one at shorter contact distance.
    vec3 p = vec3(x, y < 0. ? -1. : -0.55 + x*0.5, -y);
    vec3 normal = normalize(vec3(y < 0. ? 0. : -0.5, 1., 0.));
    if (!player) p.xz -= motion * vec2(1., -1.);
    vec3 up = vec3(0,1,0);
    float rand = ignTemporal(gl_FragCoord.xy, frame);
    float water, a, b, c;
    float snow = sampleShadowMap(shadow,shadow,shadow,shadow,p,normal,up,mv,sp,
                                 rand,true,0.,vec3(0),water,a).r;
    float ground = sampleShadowMap(shadow,shadow,shadow,shadow,p,normal,up,mv,sp,
                                   rand,false,0.,vec3(0),water,b).r;
    float glass = sampleTranslucentShadow(shadow,shadow,p,normal,mv,sp,c);
    float expected = (player && alignGrid) ? 1.-glass : 0.;
    result = vec4(snow, ground, glass, max(max(abs(a-c),abs(b-c)),abs(c-expected)));
}
""")
    caster = ctx.vertex_array(cast, [])
    receiver = ctx.vertex_array(receive, [])
    # Only the centre of the map is accessed. Pack depth and caster flag together.
    tex = ctx.texture((size, size), 4, dtype="f2")
    tex.filter = (moderngl.NEAREST, moderngl.NEAREST)
    shadow = ctx.framebuffer([tex])
    target = ctx.simple_framebuffer((WIDTH, 8), dtype="f4")
    cast["resolution"].value = size
    for program in (cast, receive):
        program["scale"].value = 1.0 / distance
    for label, player, align in (("control", True, False), ("player", True, True), ("terrain", False, True)):
        # Control uses the same moving geometry with both corrections disabled.
        cast["alignGrid"].value = receive["alignGrid"].value = align
        cast["player"].value = receive["player"].value = player
        peak = [0.0] * 3
        for frame in range(112):
            # Cross a shadow interval in both axes and decelerate to rest.
            t = 1 - max(0, 1 - frame / 100)**3
            motion = ((1.85 + 0.68*t) % 2 - 1, (0.15 - 0.59*t) % 2 - 1)
            cast["motion"].value = receive["motion"].value = motion
            if "frame" in receive:
                receive["frame"].value = frame
            shadow.use()
            shadow.clear(1, 1, 1, 1, viewport=(size//2-128, size//2-128, 256, 256))
            if frame < 111:
                caster.render(mode=moderngl.TRIANGLE_STRIP, vertices=4)
            target.use()
            tex.use(0)
            receiver.render(vertices=3)
            data = array("f", target.read(components=4, dtype="f4"))
            assert max(data[3::4]) < 1e-5, "player mask does not match visibility"
            if frame == 111:
                assert all(min(data[i::4]) > 0.999 for i in range(3)), "stale player shadow"
                break
            for i in range(3):
                assert min(data[i::4]) < 0.01 and max(data[i::4]) > 0.99, "missing shadow edge"
                if frame:
                    jump = max(abs(a - b) for a, b in zip(data[i::4], prev[i::4]))
                    peak[i] = max(peak[i], jump)
            prev = data
        print(f"Q{quality} {label} peak jumps (snow, opaque, translucent):", *(f"{v:.5f}" for v in peak))
        if label == "control":
            assert min(peak) > 0.02, "control failed to reproduce shadow jumps"
        else:
            assert max(peak) < 0.002, f"{label} shadow moved relative to its caster"
    shadow.release()
    tex.release()


def check_projection(ctx):
    source = "#version 330\n" + preprocess(str(ROOT / "lib/util/space.glsl"))
    prog = ctx.program(vertex_shader=VERTEX, fragment_shader=source + """
out vec4 result;
void main() {
    float r = gl_FragCoord.x / 4096.;
    vec4 p = vec4(r * vec2(0.6,0.8),0.25,1.);
    vec3 uvz = distortShadowClipPos(p).xyz * 0.5 + 0.5;
    result = vec4(abs(undistortShadowScreenToClip(uvz) - p.xyz), uvz.y);
}
""")
    target = ctx.simple_framebuffer((4096, 1), dtype="f4")
    target.use()
    ctx.vertex_array(prog, []).render(vertices=3)
    data = array("f", target.read(components=4, dtype="f4"))
    assert max(max(data[i::4]) for i in range(3)) < 3e-6
    assert all(a < b for a, b in zip(data[3::4], data[7::4]))
    print("shadow projection: PASS (4096 radii)")


def main():
    ctx = moderngl.create_standalone_context(backend="egl", require=330)
    check_projection(ctx)
    for quality in (2, 1, 3, 0):
        check_player_slide(ctx, quality)
    target = ctx.simple_framebuffer((WIDTH, FRAMES), dtype="f4")
    target.use()
    source = "#version 330\n" + "".join(preprocess(str(ROOT / path)) for path in (
        "lib/lighting/shadows.glsl", "lib/water/water.glsl", "lib/lighting/raytrace.glsl"
    ))
    program = ctx.program(vertex_shader=VERTEX, fragment_shader=source + """
uniform sampler2D shadowDepth, sceneDepth, material, surface;
uniform bool testTranslucency;
out vec4 result;
void main() {
    float u = gl_FragCoord.x / 160.0;
    int frame = int(gl_FragCoord.y);
    vec3 up = vec3(0,1,0);
    mat4 mv = mat4(1,0,0,0, 0,0,1,0, 0,-1,0,0, 0,0,0,1);
    mat4 sp = mat4(1./160.,0,0,0, 0,1./160.,0,0, 0,0,-1./256.,0, 0,0,0,1);
    if (testTranslucency) {
        // Match the default 2048 / 160 texel scale with our smaller test map.
        sp[0][0] = sp[1][1] = 1./40.;
        vec3 p = vec3((u-0.5)*0.24, -1., 0.);
        float player;
        float penumbra = sampleTranslucentShadow(shadowDepth, surface, p, up, mv, sp, player);
        p.y = -0.06;
        float contact = sampleTranslucentShadow(shadowDepth, surface, p, up, mv, sp, player);
        result = vec4(penumbra, contact, 0., 1.);
        return;
    }
    float water, player;
    vec3 snow = sampleShadowMap(shadowDepth,shadowDepth,surface,surface,
        vec3(u-0.5,-2,28),up,up,mv,sp,ignTemporal(vec2(u,1),frame),true,0.,vec3(0),water,player);

    // Distant water looking at a plane 18 blocks behind the reflection origin.
    float n = 0.05, f = 256.;
    mat4 proj = mat4(1,0,0,0, 0,1,0,0, 0,0,-(f+n)/(f-n),-1, 0,0,-2.*f*n/(f-n),0);
    vec3 pos = vec3(0,-u*19.,-48.);
    vec4 ssr = traceSSR(surface,sceneDepth,material,pos,up,reflect(normalize(pos),up),
                        proj,inverse(proj),rasterJitterUV(frame,textureSize(sceneDepth,0)));

    // Downward ray toward an opaque floor on the low-depth side of the step.
    AtmosphereParams atm = computeAtmosphereParams(up,-up,0.,0.);
    vec4 rt = traceWorldShadowReflection(shadowDepth,surface,surface,vec3(-1,2,0),
        -up,-up,atm,mv,sp,inverse(sp),transpose(mv),2.);
    result = vec4(snow.r,ssr.a,rt.a,screenReflectionWeight(u*120.));
}
""")
    vao = ctx.vertex_array(program, [])
    size = 512
    # Shadow depth 0.5 corresponds to the y=0 floor. The other half is open sky.
    row = array("f", [0.5] * (size // 2) + [1.0] * (size // 2))
    shadow = ctx.texture((size, size), 1, row * size, dtype="f4")
    depth = (1 - 0.05 / 66) / (1 - 0.05 / 256)
    scene = ctx.texture((size, size), 1, array("f", [depth]) * size**2, dtype="f4")
    material = ctx.texture((size, size), 4)
    surface = ctx.texture((size, size), 4)
    for unit, (name, tex) in enumerate(zip(
        ("shadowDepth", "sceneDepth", "material", "surface"), (shadow, scene, material, surface)
    )):
        tex.filter = (moderngl.NEAREST, moderngl.NEAREST)
        tex.use(unit)
        program[name].value = unit

    program["testTranslucency"].value = True
    vao.render(vertices=3)
    edges = array("f", target.read(components=4, dtype="f4"))
    widths = []
    for channel in (0, 1):
        edge = edges[channel:WIDTH * 4:4]
        assert edges[channel::4] == edge * FRAMES, "translucent shadow flicker"
        assert edge[0] < 0.01 and edge[-1] > 0.99
        assert all(a <= b + 1e-5 for a, b in zip(edge, edge[1:]))
        widths.append(sum(0.1 < value < 0.9 for value in edge))
    # Old 2x2 interpolation covered less than one texel (16 pixels here).
    assert widths[0] > widths[1] > 16, f"unexpected shadow transition widths: {widths}"
    print(f"translucent shadow: PASS ({FRAMES} frames, widths {widths})")
    program["testTranslucency"].value = False

    for label, mat_id, reflectable in (("entity", 15, True), ("player", 21, False)):
        material.write(bytes([0, 0, mat_id, 255]) * size**2)
        surface.write(bytes([128, 255, 255, 255 if reflectable else 0]) * size**2)
        vao.render(vertices=3)
        data = array("f", target.read(components=4, dtype="f4"))
        first = data[:WIDTH * 4]
        drift = max(abs(x - y) for x, y in zip(data, first * FRAMES))
        assert drift < 1e-5, f"{label}: static frame changed by {drift}"
        snow, ssr, rt, fade = (first[i::4] for i in range(4))
        assert min(snow) < 0.1 and max(snow) > 0.9 and any(0.1 < s < 0.9 for s in snow)
        assert fade[0] == 1 and fade[-1] == 0 and list(fade) == sorted(fade, reverse=True)
        if reflectable:
            assert min(ssr) > 0.9 and min(rt) > 0.8, "ordinary reflection missing"
        else:
            assert max(ssr) == max(rt) == 0, "player reflection leaked"
        print(f"{label}: PASS ({FRAMES} frames)")


if __name__ == "__main__":
    main()
