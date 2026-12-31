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


if __name__ == "__main__":
    context = moderngl.create_standalone_context(require=430, backend="egl")
    check_overlay(context)
    check_beacon(context)
    check_halation(context)
    check_end(context)
    check_hand_mask(context)
    check_taa(context)
    check_ridge_shadows(context)
    check_solar_highlights(context)
    check_atmosphere(context)
    check_water(context)
    check_entity_jitter(context)
    check_wind(context)
    check_clouds(context)
