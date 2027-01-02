"""Optional offscreen regressions for the real post passes (ModernGL + EGL)."""
from array import array
from math import exp, isclose
from pathlib import Path
from struct import pack, unpack

import moderngl

from validate_and_package import PROFILES, apply_overrides, preprocess

ROOT = Path(__file__).resolve().parents[1] / "shaders"
VERTEX = """#version 430 core
out vec2 texcoord;
void main() {
    texcoord = vec2(gl_VertexID == 1 ? 2 : 0, gl_VertexID == 2 ? 2 : 0);
    gl_Position = vec4(texcoord * 2.0 - 1.0, 0, 1);
}
"""


class Screen:
    def __init__(self, ctx, path, overrides=None, size=(1, 1), main=None):
        self.ctx = ctx
        raw = preprocess(str(ROOT / path)).replace("compatibility", "core")
        frag = apply_overrides(raw, overrides or {})
        if main is not None:
            frag = frag[:frag.rindex("void main()")] + "void main() {" + main + "}"
        self.program = ctx.program(vertex_shader=VERTEX, fragment_shader=frag)
        self.output = ctx.simple_framebuffer(size, dtype="f4")
        self.vao = ctx.vertex_array(self.program, [])
        self.textures = {}
        self.size = size
        # Orthogonal view axes, near 0.05 and infinite far plane.
        identity = tuple(float(i % 5 == 0) for i in range(16))
        values = {
            "gbufferModelView": identity, "gbufferModelViewInverse": identity,
            "gbufferProjection": (1,0,0,0, 0,1,0,0, 0,0,-1,-1, 0,0,-0.1,0),
            "gbufferProjectionInverse": (1,0,0,0, 0,1,0,0, 0,0,0,-10, 0,0,-1,10),
            "sunPosition": (0,1,0), "moonPosition": (0,-1,0),
            "viewWidth": size[0], "viewHeight": size[1], "far": 192.0,
        }
        for key, value in values.items():
            if key in self.program:
                self.program[key].value = value
        for name in self.program:
            # GL_SAMPLER_2D / GL_SAMPLER_3D / GL_UNSIGNED_INT_SAMPLER_3D.
            # Initialize even unused branches so a newly added texture cannot
            # silently alias scene colour.
            kind = getattr(self.program[name], "gl_type", None)
            if kind not in (0x8B5E, 0x8B5F, 0x8DD3):
                continue
            unit = len(self.textures)
            if kind == 0x8DD3:
                texture = ctx.texture3d((384, 256, 128), 1, bytes(384*256*128*4), dtype="u4")
            elif kind == 0x8B5F:
                texture = ctx.texture3d((128, 128, 128), 4, bytes(128**3 * 4))
            else:
                texture = ctx.texture(size, 4, bytes(size[0]*size[1]*16), dtype="f4")
            self.textures[name] = texture
            texture.repeat_x = texture.repeat_y = False
            texture.use(unit)
            self.program[name].value = unit

    def fill(self, name, *value):
        self.textures[name].write(pack("4f", *value, *([0]*(4-len(value)))) * (self.size[0]*self.size[1]))

    def draw(self):
        self.output.use()
        self.vao.render(vertices=3)
        return self.output.read(components=4, dtype="f4")


def check_overlay(ctx):
    scene = Screen(ctx, "composite.fsh", PROFILES["ALL_OFF"])
    scene.fill("colortex0", 0.8, 0.6, 0.4, 0.8)
    scene.fill("colortex5", 0.2, 0.4, 0.8, 0.5)
    scene.fill("colortex6", 0.5, 0.5, 0.5, 0.5)
    for mat in (0, 2, 6, 10):
        scene.fill("colortex7", 0, 0, mat/255, 4 if mat else 0)
        for back in (1, 0.999):
            scene.fill("depthtex1", back)
            scene.fill("depthtex0", 1 - 0.05/4)
            scene.fill("colortex13", 0)
            base = unpack("4f", scene.draw())
            if mat == 2:
                assert base[0] > 0.35, ("one-block waterfall became opaque", base)
            # Held glass writes a much nearer depth but is composited after fog.
            scene.fill("colortex2", 0, 0, 25/255, 1)
            scene.fill("depthtex0", 0.5)
            held = unpack("4f", scene.draw())
            assert all(isclose(v, e, abs_tol=1e-4) for v, e in zip(held, base)), (mat, held, base)
            scene.fill("colortex2", 0)
            for overlay in ((0.04, 0.12, 0.2, 0.4), (1.2, 2.4, 5.2, 0)):
                scene.fill("colortex13", *overlay)
                # Simulate a depth-writing foreground particle at z=1.
                scene.fill("depthtex0", 0.95)
                result = unpack("4f", scene.draw())
                expected = [v*(1-overlay[3])+a for v, a in zip(base[:3], overlay)] + [base[3]]
                assert all(isclose(v, e, abs_tol=1e-4) for v, e in zip(result, expected)), (mat, result, expected)
    # Particles below the waterline can also be rendered before water.
    # Keep the same screen position while varying their clip W.
    scene.fill("colortex7", 0, 0, 2/255, 4)
    scene.fill("depthtex0", 1 - 0.05/4)
    scene.fill("depthtex1", 1 - 0.05/24)
    scene.fill("colortex13", 0)
    base = unpack("4f", scene.draw())
    scene.fill("colortex13", 0, 0, 1, 1)
    for z in (2., 4., 6., 20.):
        scene.fill("colortex15", z)
        result = unpack("4f", scene.draw())
        if z <= 4.:
            assert result[:3] == (0., 0., 1.)
        elif z == 6.:
            assert base[2] < result[2] < 1.
        else:
            assert abs(result[2] - base[2]) < .001
    print("PASS submerged particles, foreground smoke and additive lightning over water, glass, portal and sky")


def check_beacon(ctx):
    frag = preprocess(str(ROOT / "gbuffers_beaconbeam.fsh")).replace("330 compatibility", "430 core")
    vert = VERTEX.replace("void main() {", """
uniform float opacity;
out vec4 glcolor;
void main() {
    glcolor = vec4(0.2, 0.8, 1.0, opacity);
""")
    shader = ctx.program(vertex_shader=vert, fragment_shader=frag)
    vao = ctx.vertex_array(shader, [])
    target = ctx.framebuffer([ctx.texture((1, 1), 4, dtype="f4") for _ in range(5)])
    target.use()
    tex = ctx.texture((1, 1), 4, bytes([255]*4))
    tex.use(0)
    ctx.enable(moderngl.BLEND)
    ctx.blend_func = (moderngl.SRC_ALPHA, moderngl.ONE_MINUS_SRC_ALPHA,
                      moderngl.ONE, moderngl.ONE_MINUS_SRC_ALPHA)
    def draw(opacity):
        target.clear()
        shader["opacity"].value = opacity
        vao.render(vertices=3)
        return [unpack("4f", target.read(components=4, attachment=i, dtype="f4")) for i in range(5)]
    core = draw(1)
    sheath = draw(0.125)
    ctx.disable(moderngl.BLEND)
    assert core[0][2] > 1 and core[4] == (0,)*4 and round(core[2][2]*255) == 24
    assert all(output[3] == 1 for output in core[:4])
    assert all(output == (0,)*4 for output in sheath[:4])
    assert sheath[4][2] > 0.3 and sheath[4][3] == 0.125
    print("PASS unlit beacon core and independent translucent sheath")


def check_halation(ctx):
    width = 201
    raw = preprocess(str(ROOT / "program/composite5_fsh.glsl"))
    frag = "#version 430 core\n" + raw[:raw.index("void main()")] + """
void main() {
    outFinalBloom = vec4(anamorphicBloom(texcoord, 1.0 / viewWidth,
                                       texture(colortex7, texcoord)), 1);
}
"""
    program = ctx.program(vertex_shader=VERTEX, fragment_shader=frag)
    program["viewWidth"].value = width
    # Single compact bright source, after the narrow prior bloom blur.
    row = array("f", (exp(-0.5*((x-width//2)/4)**2) for x in range(width) for _ in range(4)))
    source = ctx.texture((width, 1), 4, row, dtype="f4")
    source.use(0)
    target = ctx.simple_framebuffer((width, 1), dtype="f4")
    target.use()
    ctx.vertex_array(program, []).render(vertices=3)
    values = array("f", target.read(components=4, dtype="f4"))[::4]
    assert max(abs(l-r) for l,r in zip(values, reversed(values))) < 1e-5
    assert all(a >= b - 1e-5 for a,b in zip(values[100:], values[101:])), "detached halation peaks"
    assert isclose(sum(values), sum(x*x for x in row[::4]), rel_tol=0.001)

    # A straight, constant-width beam must have the same halo on every row.
    scene = Screen(ctx, "composite5.fsh", size=(256, 128))
    tex = scene.textures["colortex7"]
    band = array("f", (exp(-0.5*(max(abs(x-128)-5, 0)/2.6)**2)
                       for x in range(256) for _ in range(4)))
    tex.write(band * 128)
    tex.build_mipmaps()
    beam = array("f", scene.draw())[::4]
    for x in range(129, 170):
        column = beam[x::256]
        assert min(column) > 0 and max(column) - min(column) < 1e-5, x
    print("PASS monotone anamorphic bloom, energy conservation and stable wide beam halos")


def check_end(ctx):
    scene = Screen(ctx, "world1/deferred1.fsh", size=(16, 8))
    scene.fill("depthtex0", 1.0)
    scene.fill("colortex0", 0.02, 0.01, 0.03)
    scene.fill("colortex2", 0, 0, 1/255, 1)
    sky = array("f", scene.draw())
    assert all(isclose(r, 0.02, abs_tol=1e-6) for r in sky[::4]), sky[:4]
    scene.fill("colortex2", 0)
    dust = array("f", scene.draw())[::4]
    assert max(dust) - min(dust) > 0.001 and min(dust) > 0
    scene.fill("depthtex0", 0.95)
    scene.fill("colortex1", 0.5, 1, 0.5, 1)
    scene.fill("colortex0", 0.2, 0.1, 0.4)
    ambient = array("f", scene.draw())
    scene.fill("colortex3", 0, 0, 0, 1)
    emissive = array("f", scene.draw())
    assert 0.035 < ambient[0] < 0.08 and isclose(emissive[0], 0.2, abs_tol=1e-6)
    print("PASS End skybox, fallback sky, ambient and full-bright material")


def check_hand_mask(ctx):
    # Interpolating IDs 15 and 17 would invent MAT_HAND (16) at their edge.
    lib = preprocess(str(ROOT / "lib/util/space.glsl"))
    frag = "#version 430 core\n" + lib + """
        uniform sampler2D materials;
        in vec2 texcoord;
        out vec4 color;
        void main() {
            vec2 uv = texcoord + vec2(0.124, 0.0);
            color = vec4(float(isHandPixel(materials, uv)));
        }
    """
    program = ctx.program(vertex_shader=VERTEX, fragment_shader=frag)
    ids = [15, 17, 16, 25]
    materials = ctx.texture((4, 1), 4, bytes(b for i in ids for b in (0, 0, i, 255)))
    materials.use(0)
    target = ctx.simple_framebuffer((4, 1))
    target.use()
    ctx.vertex_array(program, []).render(vertices=3)
    assert list(target.read(components=1)) == [0, 0, 255, 255]

    # A surface 0.1 blocks away has depth 0.5, inside the hand depth range.
    scene = Screen(ctx, "composite1.fsh", PROFILES["ALL_OFF"])
    scene.fill("colortex0", 1, 1, 1, 1)
    scene.fill("depthtex0", 0.5)
    scene.program["isEyeInWater"].value = 2
    for mat in (0, 15, 16, 17):
        scene.fill("colortex2", 0, 0, mat/255, 1)
        color = unpack("4f", scene.draw())
        assert (color[2] > 0.9999) == (mat == 16), (mat, color)
    print("PASS nearest hand IDs and near-plane world immersion fog")


def check_taa(ctx):
    raw = preprocess(str(ROOT / "program/composite2_fsh.glsl"))
    frag = "#version 430 core\n" + raw[:raw.index("void main()")] + """
void main() {
    float oldVis;
    vec3 h = sampleHistoryCatmullRomCompressed(colortex4, texcoord, vec2(4), oldVis);
    outColor = vec4(expandHDR(h), oldVis);
}
"""
    program = ctx.program(vertex_shader=VERTEX, fragment_shader=frag)
    vao = ctx.vertex_array(program, [])
    target = ctx.simple_framebuffer((64, 64), dtype="f4")
    target.use()
    tex = ctx.texture((4, 4), 4, dtype="f4")
    tex.repeat_x = tex.repeat_y = False
    tex.use(0)
    for peak in (20, 25, 100):
        data = array("f", (peak if x in (1,2) and y in (1,2) else 0
                          for x in range(4) for y in range(4) for _ in range(4)))
        tex.write(data)
        vao.render(vertices=3)
        values = array("f", target.read(components=4, dtype="f4"))[::4]
        assert min(values) >= 0 and isclose(max(values), peak, rel_tol=1e-5), (peak, max(values))

    scene = Screen(ctx, "composite2.fsh", size=(4, 4))
    scene.output = ctx.framebuffer([ctx.texture(scene.size, 4, dtype="f4") for _ in range(2)])
    scene.program["gbufferPreviousModelView"].value = scene.program["gbufferModelViewInverse"].value
    scene.program["gbufferPreviousProjection"].value = (1,0,0,0, 0,1,0,0, 0,0,-1,-1, 0,0,-0.1,0)
    scene.fill("depthtex0", 0.95)
    scene.fill("colortex4", 25, 8, 1, 0.75)
    data = array("f", (v for i in range(16) for v in (i+1, 0.5, 0.2, 0.75)))
    scene.textures["colortex0"].filter = (moderngl.NEAREST, moderngl.NEAREST)
    scene.textures["colortex0"].write(data)
    for frame in (0, 1):
        scene.program["frameCounter"].value = frame
        rgb = array("f", scene.draw())
        history = array("f", scene.output.read(attachment=1, components=4, dtype="f4"))
        assert rgb[::4] == data[::4] and history == data, (frame, history)
    print("PASS TAA HDR envelope and first-frame colour/visibility reset")


def check_ridge_shadows(ctx):
    scene = Screen(ctx, "composite1.fsh", {"TAA_ENABLED": False}, main="""
        vec3 dir = normalize(sunPosition);
        AtmosphereParams atm = computeAtmosphereParams(dir, -dir, 0., 0.);
        outColor = vec4(forwardSunVisibility(dir, atm),
            sampleVolumetricShadow(vec3(0), vec3(0), 8., 1., atm, 0., false, false).r,
            sampleVolumetricShadow(vec3(0), vec3(0), shadowDistance, 1., atm, 0., false, false).r,
            sampleVolumetricShadow(vec3(0,0,3), vec3(0), 8., 1., atm, 0., false, false).r);
    """)
    scene.program["sunPosition"].value = (0, 0.1, -1)
    scene.program["shadowProjection"].value = (1/160,0,0,0, 0,1/160,0,0, 0,0,-1/256,0, 0,0,0,1)
    scene.fill("depthtex1", 1)
    scene.fill("shadowtex0", 1)
    scene.fill("shadowtex1", 1)
    assert unpack("4f", scene.draw()) == (1, 1, 0, 0)
    scene.fill("depthtex1", 0.9995)
    scene.fill("shadowtex0", 0.4999)
    scene.fill("shadowcolor0", 1, 1, 1, 1)
    assert unpack("4f", scene.draw()) == (0, 0, 0, 0)
    scene.program["sunPosition"].value = (0, .5, -1)
    assert unpack("4f", scene.draw())[0] == 0.
    scene.fill("shadowcolor0", 0.8, 0.5, 0.2, 0.5)
    assert unpack("4f", scene.draw())[1] > 0
    scene.fill("shadowtex1", 0.49995)
    assert unpack("4f", scene.draw()) == (0, 0, 0, 0)
    print("PASS occluded solar disk, fog range, tinted glass and opaque blocker behind glass")


def check_solar_highlights(ctx):
    scene = Screen(ctx, "final.fsh", {"TAA_ENABLED": False}, main="""
        vec3 dir = normalize(sunPosition);
        AtmosphereParams atm = computeAtmosphereParams(dir, -dir, 0., 0.);
        fragColor = vec4(computeSkyColor(dir, atm, 0., 0, true, 0.).r,
                         computeSkyColor(dir, atm, 0., 0, true, 1.).r,
                         computeLensFlare(texcoord, vec2(1920, 1080), atm).r, 1.);
    """)
    scene.program["sunPosition"].value = (0, .25, -1)
    scene.fill("depthtex0", 1.)
    shadow, sun, flare, _ = unpack("4f", scene.draw())
    assert shadow < 2. and sun > 10. and flare > .001, (shadow, sun, flare)
    scene.fill("depthtex0", .9997)
    assert unpack("4f", scene.draw())[2] == 0.
    print("PASS shadowed sky reflections and lens flare behind distant terrain")


def check_atmosphere(ctx):
    # Use identical paths to the far plane. The sky must receive the same
    # shafts, with no second application of the terrain fog colour.
    scene = Screen(ctx, "composite1.fsh", main="""
        AtmosphereParams atm = computeAtmosphereParams(normalize(vec3(0, 0.2, -1)),
                normalize(vec3(0, -0.2, 1)), 0.0, 0.0);
        vec3 terrain = vec3(1), sky = vec3(1), a, b;
        vec3 dir = vec3(0, 0, -1);
        applyUnifiedVolumetricFog(terrain, a, dir, far, false, vec3(0), atm, 0.4);
        applyUnifiedVolumetricFog(sky, b, dir, far, true, vec3(0), atm, 0.4);
        outColor = vec4(a.r, b.r, terrain.r, sky.r);
    """)
    scene.fill("shadowtex0", 1)
    # An identity projection puts every sample beyond two blocks outside
    # the map. Use a real orthographic range for the positive control.
    scene.program["shadowModelView"].value = tuple(float(i % 5 == 0) for i in range(16))
    scene.program["shadowProjection"].value = (1/160,0,0,0, 0,1/160,0,0, 0,0,-1/256,0, 0,0,0,1)
    scene.program["eyeBrightnessSmooth"].value = (240, 240)
    for y in (64, 183):
        scene.program["cameraPosition"].value = (0, y, 0)
        a, b, terrain, sky = unpack("4f", scene.draw())
        assert a > 0 and isclose(a, b, rel_tol=1e-5), (a,b)
        assert terrain < 0.01 and sky == 1, (terrain, sky)

    width, height = 64, 64
    plume = Screen(ctx, "composite1.fsh", size=(width, height), main="""
        float heat = sampleRisingHeat(texcoord, 1.0, true, 1.0 / viewHeight);
        outColor = vec4(heat);
    """)
    plume.fill("depthtex0", 0.95)
    ids = array("f", (v for y in range(height) for _ in range(width)
                      for v in (0, 0, 18/255 if 4 <= y <= 5 else 0, 1)))
    plume.textures["colortex2"].write(ids)
    heat = array("f", plume.draw())[::4]
    rows = [max(heat[y*width:(y+1)*width]) for y in range(height)]
    assert max(rows[:4] + rows[54:]) == 0 and min(rows[4:52]) > 0, rows
    print("PASS equal sky/terrain shafts at Y=64 and Y=183, continuous two-pixel heat plume")


def check_water(ctx):
    # Exercise a full column of water heights and many phases at maximum swell.
    lib = preprocess(str(ROOT / "lib/water/waves.glsl"))
    frag = "#version 430 core\n" + lib + """
        out vec4 color;
        void main() {
            float level = floor(gl_FragCoord.y) / 256.0;
            vec3 feet = vec3(-0.3, level - 1.75, 0.8);
            vec3 camera = vec3(780.2, 65.75, -600.4);
            float t = gl_FragCoord.x;
            float y = waterVertexOffset(feet, camera, t, 1.8);
            color = vec4(level + y, y, 0, 1);
        }
    """
    program = ctx.program(vertex_shader=VERTEX, fragment_shader=frag)
    target = ctx.simple_framebuffer((64, 257), dtype="f4")
    target.use()
    ctx.vertex_array(program, []).render(vertices=3)
    data = array("f", target.read(components=4, dtype="f4"))
    assert min(data[::4]) >= 0 and max(data[::4]) <= 1
    assert all(y == 0 for y in data[1:4*64:4] + data[-4*64+1::4])
    surface = data[4*64*225+1:4*64*226:4]
    assert max(surface) - min(surface) > 0.04

    for world in ("", "world-1/", "world1/"):
        scene = Screen(ctx, world + "composite1.fsh", PROFILES["ALL_OFF"])
        scene.program["isEyeInWater"].value = 1
        scene.fill("colortex0", 0.95, 0.6, 0.5, 1)
        for opaque, surface in ((2, 0), (48, 0), (48, 6)):
            scene.fill("depthtex1", 1 - 0.05/opaque)
            scene.fill("colortex7", 0, 0, 0, surface)
            scene.fill("colortex2", 0)
            scene.fill("depthtex0", 1 - 0.05/(surface or opaque))
            fogged = unpack("4f", scene.draw())
            assert fogged[0] < 0.9, (world, fogged)
            scene.fill("depthtex0", 0.5)
            scene.fill("colortex2", 0, 0, 25/255, 1)
            for alpha in (0.2, 0.8):
                scene.fill("colortex14", alpha, 0, 0, alpha)
                pixel = unpack("4f", scene.draw())
                expected = (alpha + fogged[0]*(1-alpha), fogged[1]*(1-alpha), fogged[2]*(1-alpha))
                assert all(isclose(v, e, abs_tol=1e-5) for v, e in zip(pixel, expected)), (world, pixel, expected)
    print("PASS shallow water bounds and underwater held glass at three scene depths")


def check_entity_jitter(ctx):
    # Replace the legacy fixed-function inputs with a single test vertex.
    vertex = (0.125, 0.25, 0.75, 2.0)
    constants = {
        "gl_TextureMatrix[0]": "mat4(1)", "gl_TextureMatrix[1]": "mat4(1)",
        "gl_MultiTexCoord0": "vec4(0)", "gl_MultiTexCoord1": "vec4(0)",
        "gl_NormalMatrix": "mat3(1)", "gl_Normal": "vec3(0, 0, 1)",
        "gl_Color": "vec4(1)", "gl_Vertex": "vec4(0.125, 0.25, 0.75, 2.0)",
        "gl_ModelViewMatrix": "mat4(1)", "gl_ProjectionMatrix": "mat4(1)",
    }
    ctx.simple_framebuffer((1, 1)).use()
    output = ctx.buffer(reserve=16)
    for world in ("", "world-1/"):
        sequences = []
        for shader in ("entities", "armor_glint", "entities_glowing"):
            src = preprocess(str(ROOT / f"{world}gbuffers_{shader}.vsh"))
            src = src.replace("#version 330 compatibility", """#version 430 core
#define MC_RENDER_STAGE_HAND_SOLID 7
#define MC_RENDER_STAGE_HAND_TRANSLUCENT 8""")
            for name, value in constants.items():
                src = src.replace(name, value)
            program = ctx.program(vertex_shader=src, varyings=["gl_Position"])
            program["viewWidth"].value = 1920.0
            program["viewHeight"].value = 1080.0
            vao = ctx.vertex_array(program, [])
            sequence = []
            for stage in (0, 7, 8):
                program["renderStage"].value = stage
                for frame in range(16):
                    program["frameCounter"].value = frame
                    vao.transform(output, vertices=1)
                    pos = unpack("4f", output.read())
                    if stage:
                        assert pos == vertex, (stage, pos)
                    else:
                        assert pos[2:] == vertex[2:]
                        sequence.append(pos)
            sequences.append(sequence)
        assert sequences[0] == sequences[1] == sequences[2] and len(set(sequences[0])) == 16
    print("PASS entity, armor glint and outline positions over 16 TAA frames and both hand stages")


def check_wind(ctx):
    frag = "#version 430 core\n" + preprocess(str(ROOT / "lib/util/waving.glsl")) + """
        out vec4 color;
        void main() {
            const int ids[5] = int[5](10002, 10003, 10004, 10017, 10018);
            int row = int(gl_FragCoord.y);
            int id = ids[row / 3];
            vec3 p = vec3(3.6, 9.1, -12.3);
            int axis = row % 3;
            p[axis] = 20.0 * TAU - 0.0001;
            float t = gl_FragCoord.x * 0.37;
            vec3 before = computeWindOffset(p, id, true, t, 0.45, 1.0);
            p[axis] += 0.0002;
            vec3 after = computeWindOffset(p, id, true, t, 0.45, 1.0);
            color = vec4(abs(after-before), length(after));
        }
    """
    shader = ctx.program(vertex_shader=VERTEX, fragment_shader=frag)
    target = ctx.simple_framebuffer((32, 15), dtype="f4")
    target.use()
    ctx.vertex_array(shader, []).render(vertices=3)
    data = array("f", target.read(components=4, dtype="f4"))
    for row in range(15):
        samples = data[row*128:(row+1)*128]
        assert max(samples[3::4]) > 0.01
        assert max(max(samples[c::4]) for c in range(3)) < 0.00025, row
    print("PASS all three wrap axes for plants, leaves, fire and soul fire")


def check_clouds(ctx):
    from random import Random
    scene = Screen(ctx, "composite1.fsh", size=(256, 256), main="""
        AtmosphereParams atm;
        atm.dayFactor = 0;
        atm.nightFactor = float(frameCounter);
        atm.sunsetFactor = 1.0 - atm.nightFactor;
        vec2 p = (texcoord - 0.5) * 6.0;
        float warp = texFbm2D(noisetex, p * 3.6, 2, 256.0) - 0.5;
        outColor = lenticularCloud(p, atm, vec3(0.0), warp);
    """)
    rng = Random(76)
    tex = scene.textures["noisetex"]
    tex.repeat_x = tex.repeat_y = True
    tex.write(array("f", (rng.random() for _ in range(256*256*4))))
    for night in (0, 1):
        scene.program["frameCounter"].value = night
        data = array("f", scene.draw())
        edge = [(r,b) for r,b,a in zip(data[::4], data[2::4], data[3::4]) if 0.05 < a < 0.4]
        assert len(edge) > 100
        assert all((b > r) == bool(night) for r,b in edge), night
    print("PASS soft cloud edges with warm twilight and cool moonlight")


def check_fire_and_emissives(ctx):
    # 1. Verify gbuffers_terrain keeps fire & soul fire albedo in [0, 1] with a
    #    clear tip -> mid -> core gradient, and gives torches a thermal emission curve.
    gbuf_raw = preprocess(str(ROOT / "gbuffers_terrain.fsh")).replace("compatibility", "core")
    gbuf_raw = gbuf_raw.replace(
        "layout(rgba8) writeonly uniform image3D voxelAlbedoImg;",
        "layout(rgba8, binding=0) writeonly uniform image3D voxelAlbedoImg;",
    ).replace(
        "layout(rgba16f) writeonly uniform image3D voxelEmitImg;",
        "layout(rgba16f, binding=1) writeonly uniform image3D voxelEmitImg;",
    )
    gbuf_vs = """#version 430 core
    uniform float uMatId;
    uniform float uFlameH;
    out vec2 texcoord; out vec2 lmcoord; out vec3 vertTint; out float vanillaAO;
    out vec3 viewNormal; out vec3 viewTangent; out float tangentSign;
    out vec3 feetPosOut; flat out vec2 midTexCoord; out vec2 tileHalfSize;
    flat out float vMatId; flat out vec3 vBlockCenterFeet;
    void main() {
        vec2 uv = vec2(gl_VertexID == 1 ? 2.0 : 0.0, gl_VertexID == 2 ? 2.0 : 0.0);
        gl_Position = vec4(uv * 2.0 - 1.0, 0.0, 1.0);
        midTexCoord = vec2(0.5);
        tileHalfSize = vec2(0.25);
        texcoord = vec2(0.5, 0.5 + (0.5 - uFlameH) * 0.5);
        lmcoord = vec2(1.0, 1.0);
        vertTint = vec3(1.0);
        vanillaAO = 1.0;
        viewNormal = vec3(0.0, 0.0, 1.0);
        viewTangent = vec3(1.0, 0.0, 0.0);
        tangentSign = 1.0;
        feetPosOut = vec3(0.0, 0.0, -2.0);
        vMatId = uMatId;
        vBlockCenterFeet = feetPosOut;
    }
    """
    gbuf_prog = ctx.program(vertex_shader=gbuf_vs, fragment_shader=gbuf_raw)
    gbuf_fbo = ctx.framebuffer([ctx.texture((1, 1), 4, dtype="f4") for _ in range(4)])
    img0 = ctx.texture3d((2, 2, 2), 4, bytes(2 * 2 * 2 * 4))
    img1 = ctx.texture3d((2, 2, 2), 4, bytes(2 * 2 * 2 * 8), dtype="f2")
    img0.bind_to_image(0, read=False, write=True)
    img1.bind_to_image(1, read=False, write=True)
    gtex = ctx.texture((1, 1), 4, dtype="f4")
    ztex = ctx.texture((1, 1), 4, bytes(4))
    gtex.use(0)
    ztex.use(1)
    gbuf_prog["gtexture"].value = 0
    for nm in ("normals", "specular"):
        if nm in gbuf_prog:
            gbuf_prog[nm].value = 1
    gbuf_prog["frameTimeCounter"].value = 5.0
    gbuf_prog["alphaTestRef"].value = 0.1
    gbuf_vao = ctx.vertex_array(gbuf_prog, [])

    def eval_gbuf(mat_id, srgb, flame_h=0.5):
        gtex.write(pack("4f", *srgb, 1.0))
        gbuf_prog["uMatId"].value = float(mat_id)
        gbuf_prog["uFlameH"].value = float(flame_h)
        gbuf_fbo.use()
        gbuf_vao.render(vertices=3)
        alb = unpack("4f", gbuf_fbo.read(attachment=0, components=4, dtype="f4"))[:3]
        pbr = unpack("4f", gbuf_fbo.read(attachment=3, components=4, dtype="f4"))
        return alb, pbr

    fire_tiers = [
        eval_gbuf(18, (0.72, 0.17, 0.01), 0.85)[0],  # tip
        eval_gbuf(18, (0.97, 0.55, 0.08), 0.48)[0],  # mid
        eval_gbuf(18, (1.00, 0.96, 0.60), 0.10)[0],  # core
    ]
    soul_tiers = [
        eval_gbuf(19, (0.06, 0.35, 0.47), 0.85)[0],
        eval_gbuf(19, (0.18, 0.72, 0.82), 0.48)[0],
        eval_gbuf(19, (0.82, 0.98, 1.00), 0.10)[0],
    ]
    for tier in fire_tiers + soul_tiers:
        assert max(tier) <= 1.001, ("fire gbuffer albedo exceeds [0,1]", tier)
    luma = lambda c: c[0] * 0.2126 + c[1] * 0.7152 + c[2] * 0.0722
    assert luma(fire_tiers[0]) < 0.20 < luma(fire_tiers[1]) < 0.58 < luma(fire_tiers[2]), fire_tiers
    assert luma(soul_tiers[0]) < 0.25 < luma(soul_tiers[1]) < 0.65 < luma(soul_tiers[2]), soul_tiers

    torch_wood = eval_gbuf(8, (0.55, 0.38, 0.18))
    torch_rim  = eval_gbuf(8, (0.84, 0.38, 0.06))
    torch_mid  = eval_gbuf(8, (0.98, 0.65, 0.12))
    torch_core = eval_gbuf(8, (1.00, 1.00, 0.87))
    assert torch_wood[1][3] < 0.05 < torch_rim[1][3] < 0.60 < torch_mid[1][3] < 0.85 < torch_core[1][3], (
        torch_wood[1][3], torch_rim[1][3], torch_mid[1][3], torch_core[1][3]
    )

    # 2. Verify deferred6 -> composite3 -> final across Day, Cave, and Nether auto-exposures.
    ae_buf = ctx.buffer(reserve=512)
    ae_buf.bind_to_storage_buffer(0)

    def set_ae(exp_val):
        data = bytearray(512)
        data[256:288] = pack("4f4I", exp_val, exp_val, -1.0, 0.0, 1, 1000, 0, 0)
        ae_buf.write(bytes(data))

    for world, exposures in (("", (0.80, 1.65, 2.05)), ("world-1/", (1.85,))):
        def6 = Screen(ctx, world + "deferred6.fsh")
        def6.output = ctx.framebuffer([ctx.texture((1, 1), 4, dtype="f4") for _ in range(4)])
        def6.fill("depthtex0", 0.95)
        def6.fill("colortex1", 0.5, 0.5, 0.5, 0.5)
        def6.fill("colortex5", 1, 1, 1, 1)
        if "colortex9" in def6.textures:
            def6.fill("colortex9", 0, 0, 0, 0)
        if "sunPosition" in def6.program:
            def6.program["sunPosition"].value = (0, 0.14, -0.99)
        if "shadowtex0" in def6.textures:
            def6.fill("shadowtex0", 1)
        if "shadowtex1" in def6.textures:
            def6.fill("shadowtex1", 1)

        bloom3 = Screen(ctx, world + "composite3.fsh")
        fin = Screen(ctx, world + "final.fsh", {"VIGNETTE_STRENGTH": 0.0, "CAS_SHARPENING": 0.0})
        if "depthtex0" in fin.textures:
            fin.fill("depthtex0", 0.95)
        if "colortex2" in fin.textures:
            fin.fill("colortex2", 0)

        def draw_screen(screen):
            for name, tex in screen.textures.items():
                tex.use(screen.program[name].value)
            return screen.draw()

        def shade(mat_id, alb, pbr=(0.1, 0.02, 0.0, 1.0), rt=(0.0, 0.0, 0.0)):
            def6.fill("colortex0", *alb, 1.0)
            def6.fill("colortex2", 1.0, 0.0, mat_id / 255.0, 1.0)
            def6.fill("colortex3", *pbr)
            def6.fill("colortex11", *rt, 0.0)
            return unpack("4f", draw_screen(def6))[:3]

        def present(hdr_rgb, exp_val):
            set_ae(exp_val)
            bloom3.fill("colortex0", *hdr_rgb, 1.0)
            b_val = unpack("4f", draw_screen(bloom3))
            fin.fill("colortex0", *hdr_rgb, 1.0)
            fin.fill("colortex6", b_val[0], b_val[1], b_val[2], 1.0)
            srgb = unpack("4f", draw_screen(fin))[:3]
            return srgb, b_val

        # Non-emissive grass must preserve 100% of RT colored irradiance from fire/torches.
        grass_hdr = shade(0, (0.15, 0.28, 0.05), (0.1, 0.04, 0.18, 0.0), (12.0, 5.0, 1.0))
        assert grass_hdr[0] >= (0.15 / 3.14159265) * 12.0 * 0.98, (world, grass_hdr)

        fire_hdr = [shade(18, t) for t in fire_tiers]
        soul_hdr = [shade(19, t) for t in soul_tiers]
        torch_hdr = [
            shade(8, torch_rim[0], torch_rim[1], (22.0, 12.0, 3.5)),
            shade(8, torch_mid[0], torch_mid[1], (22.0, 12.0, 3.5)),
            shade(8, torch_core[0], torch_core[1], (22.0, 12.0, 3.5)),
        ]
        for exp_val in exposures:
            f_out = [present(h, exp_val) for h in fire_hdr]
            s_out = [present(h, exp_val) for h in soul_hdr]
            t_out = [present(h, exp_val) for h in torch_hdr]
            # Fire tip stays crimson-orange, mid stays orange-gold, clear luma & chroma gradient.
            assert f_out[0][0][0] - f_out[0][0][2] > 0.60, (world, exp_val, f_out[0][0])
            assert f_out[1][0][0] - f_out[1][0][2] > 0.42, (world, exp_val, f_out[1][0])
            assert luma(f_out[0][0]) + 0.22 < luma(f_out[2][0]), (world, exp_val, f_out)
            # Soul fire tip/mid retain deep-blue to electric-cyan chroma.
            assert s_out[0][0][2] - s_out[0][0][0] > 0.55, (world, exp_val, s_out[0][0])
            assert s_out[1][0][2] - s_out[1][0][0] > 0.35, (world, exp_val, s_out[1][0])
            # Torch rim stays vivid orange and distinct from golden mid & bright core even with self-RT.
            assert t_out[0][0][0] - t_out[0][0][2] > 0.55, (world, exp_val, t_out[0][0])
            assert t_out[1][0][0] - t_out[1][0][2] > 0.38, (world, exp_val, t_out[1][0])
            assert luma(t_out[0][0]) + 0.20 < luma(t_out[2][0]), (world, exp_val, t_out)
            # Soft bloom on fire/torch; ultraMask stays low on fire tips and strong on a solar disk.
            assert f_out[0][1][0] < 0.15 and f_out[2][1][0] < 4.5, (world, exp_val, f_out)
            _, sun_b = present((20.0, 16.0, 12.0), exp_val)
            assert sun_b[0] > 2.5 and sun_b[3] > 0.9, (world, exp_val, sun_b)

    print("PASS calibrated fire, soul fire and torch gradients across exposures with full RT light preserved")


def check_shadow_grid_and_joint_integration(ctx):
    """Verify begin.csh SSBO2 + X12-8 grazing/history guards + X12-7 emissives together."""
    from math import cos, radians, sin

    ov_cs = ctx.compute_shader(preprocess(str(ROOT / "begin.csh")).replace("compatibility", "core"))
    ne_cs = ctx.compute_shader(preprocess(str(ROOT / "world-1/begin.csh")).replace("compatibility", "core"))
    sg_buf = ctx.buffer(bytes(64))
    sg_buf.bind_to_storage_buffer(2)

    sp = (1.0 / 160.0, 0, 0, 0, 0, 1.0 / 160.0, 0, 0, 0, 0, -1.0 / 256.0, 0, 0, 0, 0, 1.0)
    cam = (-1002.4, 118.13, 284.52)
    phases = []
    for frame in range(1, 25):
        ang = radians(25.0 + frame * 1.5)
        ca, sa = cos(ang), sin(ang)
        mv = (ca, 0, sa, 0, sa * 0.6, 0.8, -ca * 0.6, 0, -sa * 0.8, 0.6, ca * 0.8, 0, 0, 0, 0, 1)
        ov_cs["shadowModelView"].value = mv
        ov_cs["shadowProjection"].value = sp
        ov_cs["cameraPosition"].value = cam
        ov_cs["previousCameraPosition"].value = cam
        ov_cs["frameCounter"].value = frame
        ov_cs.run(1, 1, 1)
        ctx.memory_barrier()
        px, py, init, frm = unpack("2f2I", sg_buf.read()[:16])
        assert init == 1 and frm == frame
        phases.append((px, py))
    assert max(abs(px - phases[0][0]) + abs(py - phases[0][1]) for px, py in phases[1:]) < 1e-6

    # Nether begin.csh clears SSBO2; returning to Overworld re-initializes cleanly.
    ne_cs.run(1, 1, 1)
    ctx.memory_barrier()
    assert unpack("2f2I", sg_buf.read()[:16]) == (0.0, 0.0, 0, 0)
    ov_cs["frameCounter"].value = 30
    ov_cs.run(1, 1, 1)
    ctx.memory_barrier()
    assert unpack("2f2I", sg_buf.read()[:16])[2] == 1

    # Joint deferred6 + composite pass with live ShadowGridState SSBO2:
    # 1) Grazing vertical snow wall (geoNdotL=0.015) has zero direct sun/SSS leakage (X12-8)
    # 2) Fire keeps calibrated radiance and writes zero shadow history (X12-7 + X12-8)
    # 3) Static sunlit terrain writes valid shadow history while preserving RT light
    def6 = Screen(ctx, "deferred6.fsh")
    def6.output = ctx.framebuffer([ctx.texture((1, 1), 4, dtype="f4") for _ in range(4)])
    def6.fill("depthtex0", 0.95)
    def6.fill("colortex5", 1, 1, 1, 1)
    def6.fill("colortex9", 1, 1, 1, 1)
    def6.fill("shadowtex0", 1)
    def6.fill("shadowtex1", 1)
    def6.program["sunPosition"].value = (0.015, 0.99988, 0.0)
    def6.program["shadowModelView"].value = mv
    def6.program["shadowProjection"].value = sp
    def6.program["cameraPosition"].value = cam
    def6.program["previousCameraPosition"].value = cam
    def6.program["frameCounter"].value = 30

    comp = Screen(ctx, "composite.fsh")
    comp.output = ctx.framebuffer([ctx.texture((1, 1), 4, dtype="f4") for _ in range(2)])
    comp.fill("depthtex0", 0.95)
    comp.fill("depthtex1", 0.95)
    comp.program["shadowModelView"].value = mv
    comp.program["shadowProjection"].value = sp

    def run_d6_c0(mat_id, alb, norm_xy, pbr, rt=(0.0, 0.0, 0.0)):
        def6.fill("colortex0", *alb, 1.0)
        def6.fill("colortex1", norm_xy[0], norm_xy[1], norm_xy[0], norm_xy[1])
        def6.fill("colortex2", 1.0, 1.0, mat_id / 255.0, 1.0)
        def6.fill("colortex3", *pbr)
        def6.fill("colortex11", *rt, 0.0)
        for name, tex in def6.textures.items():
            tex.use(def6.program[name].value)
        hdr = unpack("4f", def6.draw())
        comp.fill("colortex0", *hdr)
        comp.fill("colortex2", 1.0, 1.0, mat_id / 255.0, 1.0)
        for name, tex in comp.textures.items():
            tex.use(comp.program[name].value)
        comp.draw()
        shist = unpack("4f", comp.output.read(attachment=1, components=4, dtype="f4"))
        return hdr, shist

    # Grazing +X snow face (oct=(1.0, 0.5), geoNdotL = +0.015 <= 0.025):
    # direct light + solid SSS must vanish completely, so sunlit (shadowtex=1) == shadowed (shadowtex=0).
    def6.fill("shadowtex0", 1)
    def6.fill("shadowtex1", 1)
    snow_grazing_lit, shist_snow = run_d6_c0(7, (0.85, 0.85, 0.85), (1.0, 0.5), (0.35, 0.03, 0.55, 0.0))
    def6.fill("shadowtex0", 0)
    def6.fill("shadowtex1", 0)
    snow_grazing_shd, _ = run_d6_c0(7, (0.85, 0.85, 0.85), (1.0, 0.5), (0.35, 0.03, 0.55, 0.0))
    assert all(isclose(a, b, abs_tol=1e-5) for a, b in zip(snow_grazing_lit[:3], snow_grazing_shd[:3])), (
        "grazing snow wall leaked direct sun/SSS", snow_grazing_lit, snow_grazing_shd
    )
    assert snow_grazing_lit[3] >= 2.0 and shist_snow[1] > 0.1, (snow_grazing_lit, shist_snow)
    # Positive control: upward +Y snow face (oct=(0.5, 1.0), geoNdotL ~ 1.0) is brightly lit when unshadowed.
    def6.fill("shadowtex0", 1)
    def6.fill("shadowtex1", 1)
    snow_top_lit, _ = run_d6_c0(7, (0.85, 0.85, 0.85), (0.5, 1.0), (0.35, 0.03, 0.55, 0.0))
    assert snow_top_lit[0] > snow_grazing_lit[0] + 0.5, (snow_top_lit, snow_grazing_lit)

    # Fire keeps calibrated HDR radiance and writes zero shadow history.
    fire_hdr, shist_fire = run_d6_c0(18, (0.85, 0.25, 0.02), (0.5, 1.0), (0.1, 0.02, 0.0, 1.0))
    assert 0.5 < fire_hdr[0] < 4.5 and fire_hdr[3] == 1.0 and shist_fire[:2] == (0.0, 0.0), (fire_hdr, shist_fire)

    print("PASS begin.csh ShadowGridState SSBO2 + grazing shadow gate + fire/history joint integration")


def check_end_sky_and_gargantua(ctx):
    """Verify X12-12 real deep-space galaxies, orbiting Gargantua, lensing & reflection sync."""
    from math import isfinite

    def build_end_screen(path, overrides=None, size=(1, 1), main=None):
        raw = preprocess(str(ROOT / path)).replace("compatibility", "core")
        raw = raw.replace("#define DIMENSION_OVERWORLD", "#define DIMENSION_END")
        raw = raw.replace("#version 330 core\n", "#version 430 core\n", 1)
        if "#define DIMENSION_END" not in raw:
            raw = raw.replace("#version 430 core\n", "#version 430 core\n#define DIMENSION_END\n", 1)
        frag = apply_overrides(raw, overrides or {})
        if main is not None:
            frag = frag[:frag.rindex("void main()")] + "void main() {" + main + "}"
        s = object.__new__(Screen)
        s.ctx = ctx
        s.program = ctx.program(vertex_shader=VERTEX, fragment_shader=frag)
        s.output = ctx.simple_framebuffer(size, dtype="f4")
        s.vao = ctx.vertex_array(s.program, [])
        s.textures = {}
        s.size = size
        identity = tuple(float(i % 5 == 0) for i in range(16))
        values = {
            "gbufferModelView": identity, "gbufferModelViewInverse": identity,
            "gbufferProjection": (1, 0, 0, 0, 0, 1, 0, 0, 0, 0, -1, -1, 0, 0, -0.1, 0),
            "gbufferProjectionInverse": (1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, -10, 0, 0, -1, 10),
            "sunPosition": (0, 0.819, -0.574), "moonPosition": (0, -0.819, 0.574),
            "shadowLightPosition": (0, 0.819, -0.574),
            "viewWidth": size[0], "viewHeight": size[1], "far": 192.0,
        }
        for k, v in values.items():
            if k in s.program:
                s.program[k].value = v
        for name in s.program:
            kind = getattr(s.program[name], "gl_type", None)
            if kind not in (0x8B5E, 0x8B5F, 0x8DD3):
                continue
            unit = len(s.textures)
            if kind == 0x8DD3:
                tex = ctx.texture3d((384, 256, 128), 1, bytes(384 * 256 * 128 * 4), dtype="u4")
            elif kind == 0x8B5F:
                tex = ctx.texture3d((128, 128, 128), 4, bytes(128 ** 3 * 4))
            else:
                tex = ctx.texture(size, 4, bytes(size[0] * size[1] * 16), dtype="f4")
            s.textures[name] = tex
            tex.repeat_x = tex.repeat_y = False
            tex.use(unit)
            s.program[name].value = unit
        return s

    # 1. Verify all 6 real galaxies, LOW/HIGH quality tiers, low-purple space base & 3600s orbit wrap.
    probe_main = """
        vec3 sunDir = normalize(vec3(0.0, 0.819, -0.574));
        AtmosphereParams atm = computeAtmosphereParams(sunDir, -sunDir, 0.0, 0.0);
        vec3 d = normalize(cameraPosition);
        if (frameCounter == 1) {
            outHDRColor = vec4(getEndBlackHoleDir(frameTimeCounter), 1.0);
        } else if (frameCounter == 2) {
            outHDRColor = vec4(evaluateEndRealGalaxies(d, 1.0), 1.0);
        } else if (frameCounter == 3) {
            vec3 bhDir = getEndBlackHoleDir(frameTimeCounter);
            float c = dot(d, bhDir);
            float ang = acos(clamp(c, -1.0, 1.0));
            float mag, st;
            vec3 ld = applyGargantuaLensing(d, bhDir, c, ang, 0.068, mag, st);
            outHDRColor = vec4(evaluateEndRealGalaxies(ld, 1.0) * mag, 1.0);
        } else {
            outHDRColor = vec4(computeSkyColor(d, atm, frameTimeCounter, 0, true, 1.0, 0.0014), 1.0);
        }
    """
    q2 = build_end_screen("deferred6.fsh", {"END_SKY_QUALITY": 2, "END_BLACKHOLE_ORBIT": 2}, main=probe_main)
    q1 = build_end_screen("deferred6.fsh", {"END_SKY_QUALITY": 1, "END_BLACKHOLE_ORBIT": 0}, main=probe_main)
    no_bh = build_end_screen("deferred6.fsh", {"END_BLACKHOLE": False, "END_BLACKHOLE_ORBIT": 2}, main=probe_main)

    def eval_probe(scr, vec, t=0.0, mode=0):
        scr.program["cameraPosition"].value = vec
        scr.program["frameTimeCounter"].value = t
        scr.program["frameCounter"].value = mode
        return unpack("4f", scr.draw())[:3]

    galaxies = {
        "M31": (-0.13962, 0.55848, -0.81778),
        "M51": ( 0.71964, 0.61969, -0.30985),
        "M104": (-0.76113, 0.54081, 0.36054),
        "M101": (-0.02003, 0.87113, 0.49064),
        "M33": ( 0.42126, 0.28084, -0.86259),
        "Cartwheel": ( 0.62036, 0.42024, 0.66038),
    }
    for name, gdir in galaxies.items():
        g2 = eval_probe(q2, gdir, 0.0, mode=2)
        g1 = eval_probe(q1, gdir, 0.0, mode=2)
        assert all(isfinite(c) and c >= 0.0 for c in g2), (name, g2)
        assert sum(g2) > 0.65, (f"{name} galaxy too dim at Q2", g2)
        if name in ("M31", "M51", "M104"):
            assert sum(g1) > 0.65, (f"{name} hero galaxy missing at Q1", g1)
        else:
            assert sum(g1) < 1e-4, (f"{name} should be gated off at Q1", g1)

    # Space background far from galaxies/BH stays deep, low-purple Xuan-cyan (R <= G < B).
    void_col = eval_probe(q2, (0.0, -0.88, -0.47), 0.0, mode=0)
    assert void_col[0] <= void_col[1] + 0.002 and void_col[1] < void_col[2] + 0.002, ("purple void cast", void_col)

    # Orbit trajectory: moves smoothly in orbit mode 2, stays above horizon, wraps seamlessly at 3600s,
    # and stays locked in static mode 0.
    bh_t0    = eval_probe(q2, (0, 1, 0), 0.0, mode=1)
    bh_t180  = eval_probe(q2, (0, 1, 0), 180.0, mode=1)
    bh_t360  = eval_probe(q2, (0, 1, 0), 360.0, mode=1)
    bh_t3600 = eval_probe(q2, (0, 1, 0), 3600.0, mode=1)
    assert sum((a - b) ** 2 for a, b in zip(bh_t0, bh_t180)) > 0.25, ("BH did not orbit", bh_t0, bh_t180)
    assert sum((a - b) ** 2 for a, b in zip(bh_t0, bh_t3600)) < 1e-6, ("3600s wrap discontinuity", bh_t0, bh_t3600)
    assert min(bh_t0[1], bh_t180[1], bh_t360[1]) > 0.35, ("BH dipped too low", bh_t0, bh_t180, bh_t360)
    bh_fix0   = eval_probe(q1, (0, 1, 0), 0.0, mode=1)
    bh_fix360 = eval_probe(q1, (0, 1, 0), 360.0, mode=1)
    assert sum((a - b) ** 2 for a, b in zip(bh_fix0, bh_fix360)) < 1e-6, ("static lock drifted", bh_fix0, bh_fix360)

    # Event horizon pitch-black core, Doppler asymmetry (approaching brighter & cooler than receding),
    # and zero orchid-purple cast on the accretion disk.
    from math import cos, sin, sqrt
    def cross3(a, b): return (a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0])
    def norm3(v):
        l = sqrt(sum(c*c for c in v))
        return tuple(c / l for c in v)
    bh_right = norm3(cross3(bh_t0, (0.0, 1.0, 0.0)))
    bh_up    = cross3(bh_right, bh_t0)
    tilt = 0.285
    wing_r = tuple(bh_right[i]*cos(tilt) - bh_up[i]*sin(tilt) for i in range(3))
    wing_u = tuple(bh_right[i]*sin(tilt) + bh_up[i]*cos(tilt) for i in range(3))

    # Pure shadow sits slightly above the front equatorial ribbon (dUV.y = +0.025).
    shadow_dir = norm3(tuple(bh_t0[i] + wing_u[i]*0.025 for i in range(3)))
    shadow_col = eval_probe(q2, shadow_dir, 0.0, mode=0)
    assert max(shadow_col) < 0.015, ("event horizon shadow not black", shadow_col)

    left_dir  = norm3(tuple(bh_t0[i] - wing_r[i]*0.12 for i in range(3)))
    right_dir = norm3(tuple(bh_t0[i] + wing_r[i]*0.12 for i in range(3)))
    left_col  = eval_probe(q2, left_dir, 0.0, mode=0)
    right_col = eval_probe(q2, right_dir, 0.0, mode=0)
    assert sum(left_col) > sum(right_col) * 1.35, ("Doppler beaming asymmetry missing", left_col, right_col)
    # Approaching side cooler (higher B/R ratio) than receding warm amber side; zero magenta/purple.
    assert (left_col[2] / max(left_col[0], 1e-4)) > (right_col[2] / max(right_col[0], 1e-4)) + 0.10, (left_col, right_col)
    assert right_col[1] > right_col[2], ("receding disk should be warm amber, not purple", right_col)

    # Live gravitational lensing of M104 Sombrero at t=146s (BH passes directly across M104):
    # At 0.105 rad below BH, unlensed M104 (ANG_R=0.092) is dark, while Einstein lensing pulls
    # Sombrero's glowing core straight onto the Einstein ring!
    bh_t146 = eval_probe(q2, (0, 1, 0), 146.0, mode=1)
    r146 = norm3(cross3(bh_t146, (0.0, 1.0, 0.0)))
    u146 = cross3(r146, bh_t146)
    einstein_probe = norm3(tuple(bh_t146[i] - u146[i]*0.105 for i in range(3)))
    lensed_gal   = eval_probe(q2, einstein_probe, 146.0, mode=3)
    unlensed_gal = eval_probe(q2, einstein_probe, 146.0, mode=2)
    assert sum(lensed_gal) > 0.30 and sum(unlensed_gal) < 0.01, (
        "live galaxy lensing ring missing", lensed_gal, unlensed_gal
    )

    # Cold eclipse fallback (END_BLACKHOLE OFF) stays finite and de-purpled (B >= R).
    ecl_rim = norm3(tuple(bh_t0[i] + bh_right[i]*0.058 for i in range(3)))
    ecl_col = eval_probe(no_bh, ecl_rim, 0.0, mode=0)
    assert all(isfinite(c) for c in ecl_col) and sum(ecl_col) > 2.0 and ecl_col[2] >= ecl_col[0] * 0.95, ecl_col

    # 2. Verify deferred7 (Obsidian reflection), composite (Water/Glass reflection) & hand glass
    #    track the EXACT orbiting Gargantua direction at t=0s and t=360s.
    def7 = build_end_screen("deferred7.fsh", {"SSR_REFLECTIONS": False, "RT_REFLECTIONS": False, "TAA_ENABLED": False})
    def7.output = ctx.framebuffer([ctx.texture((1, 1), 4, dtype="f4") for _ in range(2)])
    def7.fill("depthtex0", 0.95)
    def7.fill("colortex0", 0.01, 0.01, 0.02, 1.0)
    def7.fill("colortex2", 0.0, 0.0, 12 / 255.0, 1.0) # MAT_POLISHED obsidian
    def7.fill("colortex3", 0.94, 0.08, 0.0, 0.0)
    def7.fill("colortex6", 0.04, 0.04, 0.06, 1.0)

    def oct_encode(n):
        nx, ny, nz = norm3(n)
        inv = 1.0 / (abs(nx) + abs(ny) + abs(nz) + 1e-6)
        ex, ey = nx * inv, ny * inv
        if nz < 0.0:
            ex, ey = (1.0 - abs(ey)) * (1.0 if ex >= 0 else -1.0), (1.0 - abs(ex)) * (1.0 if ey >= 0 else -1.0)
        return ex * 0.5 + 0.5, ey * 0.5 + 0.5

    # Camera looks along (0,0,-1); viewDir=(0,0,-1). Half-vector for reflecting viewDir -> targetDir is norm(targetDir - viewDir).
    def sample_def7_refl(target_dir, t):
        h = norm3((target_dir[0], target_dir[1], target_dir[2] + 1.0))
        ox, oy = oct_encode(h)
        def7.fill("colortex1", ox, oy, ox, oy)
        def7.program["frameTimeCounter"].value = t
        for nm, tx in def7.textures.items():
            tx.use(def7.program[nm].value)
        return unpack("4f", def7.draw())[:3]

    # Sample reflection of bright approaching wing at t=0 vs t=360s (orbiting!)
    bh_t360_r = norm3(cross3(bh_t360, (0.0, 1.0, 0.0)))
    bh_t360_u = cross3(bh_t360_r, bh_t360)
    wing_t360_r = tuple(bh_t360_r[i]*cos(tilt) - bh_t360_u[i]*sin(tilt) for i in range(3))
    wing_t0   = norm3(tuple(bh_t0[i]   - wing_r[i]*0.115 for i in range(3)))
    wing_t360 = norm3(tuple(bh_t360[i] - wing_t360_r[i]*0.115 for i in range(3)))
    refl_hit_t0     = sample_def7_refl(wing_t0, 0.0)
    refl_miss_t0_at360 = sample_def7_refl(wing_t0, 360.0)
    refl_hit_t360   = sample_def7_refl(wing_t360, 360.0)
    refl_miss_t360_at0 = sample_def7_refl(wing_t360, 0.0)
    assert sum(refl_hit_t0) > sum(refl_miss_t0_at360) * 2.2, ("deferred7 reflection did not orbit", refl_hit_t0, refl_miss_t0_at360)
    assert sum(refl_hit_t360) > sum(refl_miss_t360_at0) * 2.0, ("deferred7 missed orbited BH at t=360", refl_hit_t360, refl_miss_t360_at0)

    # Verify composite.fsh water (mat=2) and stained glass (mat=6) reflections also track orbiting BH!
    comp_end = build_end_screen("composite.fsh", {"SSR_REFLECTIONS": False, "RT_REFLECTIONS": False, "TAA_ENABLED": False, "WATER_REFRACTION": False, "WATER_FOAM": False})
    comp_end.output = ctx.framebuffer([ctx.texture((1, 1), 4, dtype="f4") for _ in range(2)])
    comp_end.fill("colortex0", 0.01, 0.01, 0.02, 1.0)
    comp_end.fill("colortex5", 0.2, 0.3, 0.4, 0.35)
    comp_end.fill("colortex13", 0.0)
    comp_end.fill("depthtex0", 1.0 - 0.05 / 4.0)
    comp_end.fill("depthtex1", 0.9999)
    comp_end.fill("shadowtex1", 1.0)

    def sample_comp_refl(mat_id, target_dir, t):
        h = norm3((target_dir[0], target_dir[1], target_dir[2] + 1.0))
        ox, oy = oct_encode(h)
        comp_end.fill("colortex6", ox, oy, ox, oy)
        comp_end.fill("colortex7", 0.0, 1.0, mat_id / 255.0, 4.0)
        comp_end.program["frameTimeCounter"].value = t
        for nm, tx in comp_end.textures.items():
            tx.use(comp_end.program[nm].value)
        return unpack("4f", comp_end.draw())[:3]

    for mat_id in (2, 6):
        c_hit0       = sample_comp_refl(mat_id, wing_t0, 0.0)
        c_miss0_360  = sample_comp_refl(mat_id, wing_t0, 360.0)
        c_hit360     = sample_comp_refl(mat_id, wing_t360, 360.0)
        c_miss360_0  = sample_comp_refl(mat_id, wing_t360, 0.0)
        assert sum(c_hit0) > sum(c_miss0_360) * 1.4 and sum(c_hit360) > sum(c_miss360_0) * 1.2, (
            f"composite mat={mat_id} reflection out of sync", c_hit0, c_miss0_360, c_hit360, c_miss360_0
        )

    # Hand glass (gbuffers_hand_water_fsh.glsl) rim highlight tracks orbiting BH cleanly
    hw_raw = preprocess(str(ROOT / "gbuffers_hand_water.fsh")).replace("compatibility", "core")
    hw_raw = hw_raw.replace("#define DIMENSION_OVERWORLD", "#define DIMENSION_END")
    hw_raw = hw_raw.replace("#version 330 core\n", "#version 430 core\n", 1)
    if "#define DIMENSION_END" not in hw_raw:
        hw_raw = hw_raw.replace("#version 430 core\n", "#version 430 core\n#define DIMENSION_END\n", 1)
    hw_vs = """#version 430 core
    uniform vec3 uNormal;
    out vec2 texcoord; out vec2 lmcoord; out vec4 glcolor; out vec3 viewNormal;
    void main() {
        texcoord = vec2(gl_VertexID == 1 ? 2.0 : 0.0, gl_VertexID == 2 ? 2.0 : 0.0);
        gl_Position = vec4(texcoord * 2.0 - 1.0, 0.0, 1.0);
        lmcoord = vec2(0.0, 0.0);
        glcolor = vec4(1.0);
        viewNormal = uNormal;
    }
    """
    hw_prog = ctx.program(vertex_shader=hw_vs, fragment_shader=hw_raw)
    hw_fbo  = ctx.framebuffer([ctx.texture((1, 1), 4, dtype="f4") for _ in range(2)])
    hw_vao  = ctx.vertex_array(hw_prog, [])
    gtex = ctx.texture((1, 1), 4, pack("4f", 0.5, 0.6, 0.7, 0.4), dtype="f4")
    v3d  = ctx.texture3d((4, 4, 4), 4, bytes(4*4*4*4))
    gtex.use(0); v3d.use(1)
    if "gtexture" in hw_prog: hw_prog["gtexture"].value = 0
    for nm in ("voxelEmitTex", "voxelIrradATex", "voxelIrradBTex"):
        if nm in hw_prog: hw_prog[nm].value = 1
    ident = tuple(float(i % 5 == 0) for i in range(16))
    for nm, val in (
        ("gbufferModelViewInverse", ident),
        ("sunPosition", (0, 0.819, -0.574)),
        ("moonPosition", (0, -0.819, 0.574)),
        ("shadowLightPosition", (0, 0.819, -0.574)),
    ):
        if nm in hw_prog: hw_prog[nm].value = val

    def eval_hand_glass(normal_vec, t):
        hw_prog["uNormal"].value = normal_vec
        hw_prog["frameTimeCounter"].value = t
        hw_fbo.use()
        hw_vao.render(vertices=3)
        return unpack("4f", hw_fbo.read(attachment=0, components=4, dtype="f4"))[:3]

    hg_align0   = eval_hand_glass(bh_t0, 0.0)
    hg_opp0     = eval_hand_glass(tuple(-c for c in bh_t0), 0.0)
    hg_align360 = eval_hand_glass(bh_t360, 360.0)
    hg_opp360   = eval_hand_glass(tuple(-c for c in bh_t360), 360.0)
    assert sum(hg_align0) > sum(hg_opp0) + 0.05, ("hand glass rim ignores BH dir at t=0", hg_align0, hg_opp0)
    assert sum(hg_align360) > sum(hg_opp360) + 0.05, ("hand glass rim ignores BH dir at t=360", hg_align360, hg_opp360)
    assert all(isfinite(c) and c >= 0.0 for c in hg_align360) and hg_align0[0] < hg_align0[1] < hg_align0[2], (hg_align0, hg_align360)

    # 3. 16-frame TAA + Bloom temporal stability over orbiting Gargantua + starfield (64x64)
    w, h_px = 64, 64
    sky_d6 = build_end_screen("deferred6.fsh", {"END_SKY_QUALITY": 2, "END_BLACKHOLE_ORBIT": 2}, size=(w, h_px))
    sky_d6.output = ctx.framebuffer([ctx.texture((w, h_px), 4, dtype="f4") for _ in range(4)])
    sky_d6.fill("depthtex0", 1.0)
    sky_d6.fill("colortex2", 0.0)
    # Orient camera directly toward Gargantua at t=0 using view matrix looking at bh_t0
    fwd = bh_t0
    rgt = bh_right
    upv = bh_up
    # gbufferModelViewInverse maps view (-Z forward) to world (+fwd forward)
    mv_inv = (
        rgt[0], rgt[1], rgt[2], 0.0,
        upv[0], upv[1], upv[2], 0.0,
        -fwd[0], -fwd[1], -fwd[2], 0.0,
        0.0, 0.0, 0.0, 1.0,
    )
    mv = (
        rgt[0], upv[0], -fwd[0], 0.0,
        rgt[1], upv[1], -fwd[1], 0.0,
        rgt[2], upv[2], -fwd[2], 0.0,
        0.0, 0.0, 0.0, 1.0,
    )
    sky_d6.program["gbufferModelViewInverse"].value = mv_inv
    sky_d6.program["gbufferModelView"].value = mv

    taa = build_end_screen("composite2.fsh", size=(w, h_px))
    taa_out0 = ctx.texture((w, h_px), 4, dtype="f4")
    taa_hist = ctx.texture((w, h_px), 4, dtype="f4")
    taa.output = ctx.framebuffer([taa_out0, taa_hist])
    taa.fill("depthtex0", 1.0)
    taa.fill("colortex2", 0.0)
    taa.program["gbufferModelViewInverse"].value = mv_inv
    taa.program["gbufferPreviousModelView"].value = mv
    taa.program["gbufferPreviousProjection"].value = (1, 0, 0, 0, 0, 1, 0, 0, 0, 0, -1, -1, 0, 0, -0.1, 0)

    bloom = build_end_screen("composite3.fsh", size=(w, h_px))
    ae_buf = ctx.buffer(reserve=512)
    ae_data = bytearray(512)
    ae_data[256:288] = pack("4f4I", 1.05, 1.05, -1.0, 0.0, 1, 1000, 0, 0)
    ae_buf.write(bytes(ae_data))
    ae_buf.bind_to_storage_buffer(0)

    frame_means = []
    hist_bytes = bytes(w * h_px * 16)
    for frm in range(1, 17):
        t_cur = frm / 60.0
        sky_d6.program["frameCounter"].value = frm
        sky_d6.program["frameTimeCounter"].value = t_cur
        for nm, tx in sky_d6.textures.items():
            tx.use(sky_d6.program[nm].value)
        raw_hdr = sky_d6.draw()

        taa.textures["colortex0"].write(raw_hdr)
        taa.textures["colortex4"].write(hist_bytes)
        taa.program["frameCounter"].value = frm
        for nm, tx in taa.textures.items():
            tx.use(taa.program[nm].value)
        resolved = taa.draw()
        hist_bytes = taa.output.read(attachment=1, components=4, dtype="f4")

        vals = array("f", resolved)
        assert all(isfinite(v) and v >= 0.0 for v in vals), f"NaN/Inf in TAA frame {frm}"
        frame_means.append(sum(vals[::4]) / (w * h_px))

    # Run Bloom extraction on final TAA-resolved End sky frame
    bloom.textures["colortex0"].write(resolved)
    for nm, tx in bloom.textures.items():
        tx.use(bloom.program[nm].value)
    bloom_vals = array("f", bloom.draw())
    assert all(isfinite(v) and v >= 0.0 for v in bloom_vals), "NaN/Inf in End sky Bloom"
    # Verify stable temporal mean luminance across steady frames (no flicker/firefly blowup)
    settled = frame_means[4:]
    max_step = max(abs(a - b) for a, b in zip(settled, settled[1:]))
    assert max_step < 0.015 and max(bloom_vals[::4]) < 4.5, (max_step, max(bloom_vals[::4]), settled)

    # 4. Verify sparse pinpoint starfield density (<2% lit sky fraction at 1080p angular pitch)
    #    and crisp pinpoint luminance (no blurry over-crowded star haze).
    star_grid = build_end_screen(
        "deferred6.fsh", {"END_SKY_QUALITY": 2, "END_BLACKHOLE": False, "TAA_ENABLED": False}, size=(256, 256),
        main="""
            vec3 fwd = normalize(vec3(0.15, -0.78, 0.60));
            vec3 rgt = normalize(cross(fwd, vec3(0.0, 1.0, 0.0)));
            vec3 upv = cross(rgt, fwd);
            vec2 ndc = texcoord * 2.0 - 1.0;
            vec3 d   = normalize(fwd + (rgt * ndc.x + upv * ndc.y) * 0.22);
            vec3 s   = evaluateEndStarfield(d, 0.0, 0.0, 0.0014, 1.0);
            outHDRColor = vec4(s, 1.0);
        """,
    )
    star_vals = array("f", star_grid.draw())
    star_lums = [star_vals[i] * 0.2126 + star_vals[i + 1] * 0.7152 + star_vals[i + 2] * 0.0722
                 for i in range(0, len(star_vals), 4)]
    lit_frac = sum(1 for v in star_lums if v > 0.05) / len(star_lums)
    assert 0.0004 < lit_frac < 0.020 and max(star_lums) > 0.45, ("starfield density/sharpness out of bounds", lit_frac, max(star_lums))

    print("PASS X12-12 crisp galaxies, sparse pinpoint stars, orbiting Gargantua, lensing, reflections & TAA/Bloom stability")


if __name__ == "__main__":
    context = moderngl.create_standalone_context(require=430, backend="egl")
    shadow_grid_buf = context.buffer(bytes(64))
    shadow_grid_buf.bind_to_storage_buffer(2)
    check_overlay(context)
    check_beacon(context)
    check_halation(context)
    check_end(context)
    check_end_sky_and_gargantua(context)
    check_hand_mask(context)
    check_taa(context)
    check_ridge_shadows(context)
    check_solar_highlights(context)
    check_atmosphere(context)
    check_water(context)
    check_entity_jitter(context)
    check_wind(context)
    check_clouds(context)
    check_fire_and_emissives(context)
    check_shadow_grid_and_joint_integration(context)

