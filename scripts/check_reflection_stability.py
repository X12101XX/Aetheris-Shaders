"""Optional offscreen regression checks. Run with Python, ModernGL and EGL.

A moving shadow edge exercises ice deceleration and history rejection.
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


def check_ice_slide(ctx):
    """Slide a player edge across shadow texels, slow to rest, then lift it."""
    source = "#version 330\n" + preprocess(str(ROOT / "lib/lighting/shadows.glsl"))
    program = ctx.program(vertex_shader=VERTEX, fragment_shader=source + """
uniform sampler2D shadowDepth, caster, history;
uniform float phase, speed;
out vec4 result;
void main() {
    mat4 mv = mat4(1,0,0,0, 0,0,1,0, 0,-1,0,0, phase,0,0,1);
    mat4 sp = mat4(1./40.,0,0,0, 0,1./40.,0,0, 0,0,-1./256.,0, 0,0,0,1);
    vec3 p = vec3((gl_FragCoord.x / 160.0 - 0.5) * 0.24, -1., 0.);
    float player;
    float vis = sampleTranslucentShadow(shadowDepth,caster,p,vec3(0,1,0),mv,sp,true,player);
    mat4 proj = mat4(1./0.12,0,0,0, 0,1,0,0, 0,0,1,0, 0,1,0,1);
    float resolved = stabilizeIceShadow(history,p,vec3(speed,0,0),player,mat4(1.),proj);
    result = vec4(vis,vis + player - resolved,player,1.0-resolved);
}
""")
    vao = ctx.vertex_array(program, [])
    targets = [ctx.framebuffer([ctx.texture((WIDTH, 1), 4, dtype="f2")]) for _ in range(2)]
    targets[0].clear(0, 0, 0, 1)
    # Synthetic map uses a central strip, with the same scale as 2048 / 160.
    size = 512
    shadow = ctx.texture((size, size), 1, dtype="f4")
    caster = ctx.texture((size, size), 4)
    caster.write(bytes([128, 255, 255, 0]) * size**2)
    program["shadowDepth"].value = 0
    program["caster"].value = 1
    program["history"].value = 2
    shadow.use(0)
    caster.use(1)
    offset = 0.0
    peaks = [0.0, 0.0]
    for frame in range(129):
        speed = 0.018 * max(0, 1 - frame / 100)**2
        offset += speed
        phase = offset % (2 * 40 * 0.15 / size)
        edge = round(size * 0.5 * (1 + phase / (40 * 0.15 + 0.85 * phase)))

        if frame == 127:
            edge = 0
        elif frame == 128:
            # Reinstate the same depth step, this time from a static caster.
            caster.write(bytes([128, 255, 255, 255]) * size**2)
        row = array("f", [0.5] * edge + [1.0] * (size - edge))
        shadow.write(row * 10, viewport=(0, size // 2 - 5, size, 10))
        program["phase"].value = phase
        program["speed"].value = speed
        targets[frame % 2].color_attachments[0].use(2)
        target = targets[1 - frame % 2]
        target.use()
        vao.render(vertices=3)
        data = array("f", target.read(components=4, dtype="f4"))

        if frame == 127:
            assert min(data[1::4]) > 0.999, "shadow trail after player left"
            continue
        assert min(data[1::4]) < 0.01 and max(data[1::4]) > 0.99, "missing edge"
        if frame == 128:
            assert max(data[2::4]) == 0 and data[0::4] == data[1::4], "static shadow changed"
            break
        if frame > 0:
            for i in (0, 1):
                jump = max(abs(a - b) for a, b in zip(data[i::4], prev[i::4]))
                peaks[i] = max(peaks[i], jump)
        if frame == 126:
            assert max(abs(a - b) for a, b in zip(data[0::4], data[1::4])) < 0.01, "did not settle"
        prev = data
    raw, resolved = peaks
    assert raw > 0.1 and resolved < raw * 0.5, f"unstable player edge: {peaks}"
    print(f"ice slide: PASS (peak visibility jump {raw:.3f} -> {resolved:.3f})")


def main():
    ctx = moderngl.create_standalone_context(backend="egl", require=330)
    check_ice_slide(ctx)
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
        float penumbra = sampleTranslucentShadow(shadowDepth, surface, p, up, mv, sp, false, player);
        p.y = -0.06;
        float contact = sampleTranslucentShadow(shadowDepth, surface, p, up, mv, sp, false, player);
        result = vec4(penumbra, contact, 0., 1.);
        return;
    }
    float water;
    vec3 snow = sampleShadowMap(shadowDepth,shadowDepth,surface,
        vec3(u-0.5,-2,28),up,up,mv,sp,ignTemporal(vec2(u,1),frame),true,0.,vec3(0),water);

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
