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


def check_end_flash(ctx):
    """Verify X12-13 Iris End Flash sky, dynamic shading, aligned shadows/SSBO2, reflections, Mie, TAA & AE."""
    from math import isfinite

    def preprocess_end(path, overrides=None):
        raw = preprocess(str(ROOT / path)).replace("compatibility", "core")
        raw = raw.replace("#define DIMENSION_OVERWORLD", "#define DIMENSION_END")
        raw = raw.replace("#version 330 core\n", "#version 430 core\n", 1)
        if "#define DIMENSION_END" not in raw:
            raw = raw.replace("#version 430 core\n", "#version 430 core\n#define DIMENSION_END\n", 1)
        return apply_overrides(raw, overrides or {})

    def build_end_screen(path, overrides=None, size=(1, 1), main=None, outputs=1):
        frag = preprocess_end(path, overrides)
        if main is not None:
            frag = frag[:frag.rindex("void main()")] + "void main() {" + main + "}"
        s = object.__new__(Screen)
        s.ctx = ctx
        s.program = ctx.program(vertex_shader=VERTEX, fragment_shader=frag)
        if outputs > 1:
            s.output = ctx.framebuffer([ctx.texture(size, 4, dtype="f4") for _ in range(outputs)])
        else:
            s.output = ctx.simple_framebuffer(size, dtype="f4")
        s.vao = ctx.vertex_array(s.program, [])
        s.textures = {}
        s.size = size
        identity = tuple(float(i % 5 == 0) for i in range(16))
        values = {
            "gbufferModelView": identity, "gbufferModelViewInverse": identity,
            "gbufferPreviousModelView": identity,
            "gbufferProjection": (1, 0, 0, 0, 0, 1, 0, 0, 0, 0, -1, -1, 0, 0, -0.1, 0),
            "gbufferProjectionInverse": (1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, -10, 0, 0, -1, 10),
            "gbufferPreviousProjection": (1, 0, 0, 0, 0, 1, 0, 0, 0, 0, -1, -1, 0, 0, -0.1, 0),
            "shadowModelView": identity, "shadowModelViewInverse": identity,
            "shadowProjection": (1.0 / 160.0, 0, 0, 0, 0, 1.0 / 160.0, 0, 0, 0, 0, -1.0 / 256.0, 0, 0, 0, 0, 1.0),
            "shadowProjectionInverse": (160.0, 0, 0, 0, 0, 160.0, 0, 0, 0, 0, -256.0, 0, 0, 0, 0, 1.0),
            "sunPosition": (0, 81.9, -57.4), "moonPosition": (0, -81.9, 57.4),
            "shadowLightPosition": (0, 81.9, -57.4),
            "endFlashPosition": (0.0, 0.0, 0.0),
            "endFlashIntensity": 0.0, "previousEndFlashIntensity": 0.0,
            "viewWidth": float(size[0]), "viewHeight": float(size[1]), "far": 192.0,
            "frameCounter": 10, "frameTimeCounter": 12.5,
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

    def draw_bound(scr, attachment=0):
        for name, tex in scr.textures.items():
            tex.use(scr.program[name].value)
        scr.output.use()
        scr.vao.render(moderngl.TRIANGLES, vertices=3)
        return unpack("4f", scr.output.read(attachment=attachment, components=4, dtype="f4"))

    # 1. Sky phenomenon: low-purple Lone Trail palette, localization, pole safety, Q1/Q2/Q3 & OFF fallback.
    sky_probe = """
        EndFlashState ef = computeEndFlashState(
            endFlashPosition, endFlashIntensity, previousEndFlashIntensity, gbufferModelViewInverse
        );
        vec3 d = normalize(cameraPosition);
        outHDRColor = vec4(computeEndFlashSky(d, ef, frameTimeCounter, frameCounter == 1), 1.0);
    """
    sky_q1  = build_end_screen("deferred6.fsh", {"END_FLASH_QUALITY": 1}, main=sky_probe, outputs=4)
    sky_q2  = build_end_screen("deferred6.fsh", {"END_FLASH_QUALITY": 2}, main=sky_probe, outputs=4)
    sky_q3  = build_end_screen("deferred6.fsh", {"END_FLASH_QUALITY": 3}, main=sky_probe, outputs=4)
    sky_off = build_end_screen("deferred6.fsh", {"END_FLASH_EFFECTS": False}, main=sky_probe, outputs=4)

    flash_dir = (0.52, 0.56, -0.64498)
    flash_pos = tuple(c * 100.0 for c in flash_dir)
    opp_dir   = tuple(-c for c in flash_dir)

    def set_if(prog, name, val):
        if name in prog:
            prog[name].value = val

    def eval_sky(scr, ray, pos, inten, prev=0.0, refl=0):
        set_if(scr.program, "cameraPosition", ray)
        set_if(scr.program, "endFlashPosition", pos)
        set_if(scr.program, "endFlashIntensity", inten)
        set_if(scr.program, "previousEndFlashIntensity", prev)
        set_if(scr.program, "frameCounter", refl)
        return draw_bound(scr)[:3]

    for label, scr in (("Q1", sky_q1), ("Q2", sky_q2), ("Q3", sky_q3)):
        core = eval_sky(scr, flash_dir, flash_pos, 1.0, 0.8)
        mid  = eval_sky(scr, (0.42, 0.62, -0.662), flash_pos, 1.0, 0.8)
        back = eval_sky(scr, opp_dir, flash_pos, 1.0, 0.8)
        zen  = eval_sky(scr, (0.0, 1.0, 0.0), (0.0, 100.0, 0.0), 1.0, 0.8)
        zero_int = eval_sky(scr, flash_dir, flash_pos, 0.0, 0.0)
        zero_pos = eval_sky(scr, flash_dir, (0.0, 0.0, 0.0), 1.0, 1.0)
        assert all(isfinite(c) and c >= 0.0 for c in core + mid + back + zen), (label, core, mid, back, zen)
        # Cool platinum-ice core, strictly low-purple (never garish R > G*1.12 magenta spike!)
        assert core[2] >= core[1] >= core[0] and core[2] > 4.0, (label, "bad core radiance/hue", core)
        assert mid[2] >= mid[1] and mid[0] <= mid[1] + 0.08, (label, "purple corona cast", mid)
        # Strongly localized to flash hemisphere (no flat full-screen purple tint)
        assert sum(back) < 0.05 and sum(core) > sum(back) * 200.0, (label, "not localized", core, back)
        # Zenith pole safety & zero fallback
        assert zen[2] > 4.0 and all(isfinite(c) for c in zen), (label, "zenith pole fail", zen)
        assert sum(zero_int) == 0.0 and sum(zero_pos) == 0.0, (label, zero_int, zero_pos)
        # Reflection clamp prevents fireflies
        core_refl = eval_sky(scr, flash_dir, flash_pos, 1.0, 0.8, refl=1)
        assert 2.0 < max(core_refl) < max(core) and max(core_refl) < 4.5, (label, core_refl, core)
    # Disabled setting produces exact zero
    assert sum(eval_sky(sky_off, flash_dir, flash_pos, 1.0, 1.0)) == 0.0

    # Monotonic rise across intensity levels
    e_low  = sum(eval_sky(sky_q2, flash_dir, flash_pos, 0.20, 0.10))
    e_mid  = sum(eval_sky(sky_q2, flash_dir, flash_pos, 0.55, 0.45))
    e_peak = sum(eval_sky(sky_q2, flash_dir, flash_pos, 1.00, 0.90))
    assert 0.2 < e_low < e_mid < e_peak, (e_low, e_mid, e_peak)

    # 2. ShadowGridState SSBO2 basis-jump detection in DIMENSION_END begin.csh + colortex8 drop.
    end_begin = ctx.compute_shader(preprocess_end("begin.csh"))
    sg_buf = ctx.buffer(bytes(64))
    sg_buf.bind_to_storage_buffer(2)
    sp = (1.0 / 160.0, 0, 0, 0, 0, 1.0 / 160.0, 0, 0, 0, 0, -1.0 / 256.0, 0, 0, 0, 0, 1.0)
    mv_steady = (1, 0, 0, 0, 0, 0.8, 0.6, 0, 0, -0.6, 0.8, 0, 0, 0, 0, 1)
    # 90-degree azimuth jump (new End Flash shadow direction!)
    mv_flash  = (0, 0, -1, 0, 0.6, 0.8, 0, 0, 0.8, -0.6, 0, 0, 0, 0, 0, 1)
    cam = (12.4, 64.0, -31.8)
    end_begin["shadowProjection"].value = sp
    end_begin["cameraPosition"].value = cam
    end_begin["previousCameraPosition"].value = cam
    for f in (1, 2, 3):
        end_begin["shadowModelView"].value = mv_steady
        end_begin["frameCounter"].value = f
        end_begin.run(1, 1, 1)
        ctx.memory_barrier()
    raw_steady = sg_buf.read()[:48]
    px0, py0, init0, frm0 = unpack("2f2I", raw_steady[:16])
    ax0, ay0, az0, settle0, jump0 = unpack("5f", raw_steady[16:36])
    assert init0 == 1 and frm0 == 3 and settle0 == 1.0 and jump0 == 0.0, (init0, frm0, settle0, jump0)

    # Frame 4: shadowModelView snaps to mv_flash -> immediate jump flag & settle reset to 0.0!
    end_begin["shadowModelView"].value = mv_flash
    end_begin["frameCounter"].value = 4
    end_begin.run(1, 1, 1)
    ctx.memory_barrier()
    raw_jump = sg_buf.read()[:48]
    ax1, ay1, az1, settle1, jump1 = unpack("5f", raw_jump[16:36])
    assert jump1 == 1.0 and settle1 == 0.0, (settle1, jump1)

    # Frames 5..12: stationary on new flash direction -> jump flag clears & settle ramps smoothly to 1.0!
    for f in range(5, 13):
        end_begin["frameCounter"].value = f
        end_begin.run(1, 1, 1)
        ctx.memory_barrier()
    raw_set = sg_buf.read()[:48]
    _, _, _, settle2, jump2 = unpack("5f", raw_set[16:36])
    assert jump2 == 0.0 and settle2 >= 0.99, (settle2, jump2)

    # 3. Dynamic Terrain/Obsidian Shading & Aligned PCSS Shadow + History Drop (deferred6 under DIMENSION_END).
    def6 = build_end_screen("deferred6.fsh", {"END_FLASH_QUALITY": 2}, outputs=4)
    def6.fill("depthtex0", 0.92)
    def6.fill("colortex5", 1, 1, 1, 1)
    def6.fill("colortex9", 1, 1, 1, 1)  # open skyRTVis = 1.0
    def6.fill("colortex11", 0, 0, 0, 0)
    def6.fill("shadowtex0", 1)
    def6.fill("shadowtex1", 1)
    def6.program["shadowModelView"].value = mv_flash
    def6.program["shadowProjection"].value = sp
    def6.program["cameraPosition"].value = cam
    def6.program["previousCameraPosition"].value = cam
    def6.program["frameCounter"].value = 12

    # Align shadowLightPosition & endFlashPosition with +X/+Y direction
    ef_pos_x = (60.0, 80.0, 0.0)  # normalized (0.6, 0.8, 0.0)
    def shade_surface(mat_id, alb, norm_oct, pbr, ef_pos, ef_int, ef_prev, shadow_light, shad_val=1.0, sky_rt=1.0):
        def6.fill("colortex0", *alb, 1.0)
        def6.fill("colortex1", norm_oct[0], norm_oct[1], norm_oct[0], norm_oct[1])
        def6.fill("colortex2", 0.0, 0.0, mat_id / 255.0, 1.0)
        def6.fill("colortex3", *pbr)
        def6.fill("colortex9", 1.0, 1.0, 1.0, sky_rt)
        def6.fill("shadowtex0", shad_val)
        def6.fill("shadowtex1", shad_val)
        set_if(def6.program, "shadowLightPosition", shadow_light)
        set_if(def6.program, "endFlashPosition", ef_pos)
        set_if(def6.program, "endFlashIntensity", ef_int)
        set_if(def6.program, "previousEndFlashIntensity", ef_prev)
        return draw_bound(def6, attachment=0)

    end_stone = (0.64, 0.66, 0.42)
    obsidian  = (0.015, 0.010, 0.025)
    # +X face oct=(1.0, 0.5), -X face oct=(0.0, 0.5), +Y face oct=(0.5, 1.0)
    stone_base_lit  = shade_surface(0, end_stone, (1.0, 0.5), (0.12, 0.04, 0.18, 0.0), ef_pos_x, 0.0, 0.0, ef_pos_x, 1.0)
    stone_flash_lit = shade_surface(0, end_stone, (1.0, 0.5), (0.12, 0.04, 0.18, 0.0), ef_pos_x, 1.0, 1.0, ef_pos_x, 1.0)
    stone_flash_shd = shade_surface(0, end_stone, (1.0, 0.5), (0.12, 0.04, 0.18, 0.0), ef_pos_x, 1.0, 1.0, ef_pos_x, 0.0)
    stone_flash_bak = shade_surface(0, end_stone, (0.0, 0.5), (0.12, 0.04, 0.18, 0.0), ef_pos_x, 1.0, 1.0, ef_pos_x, 1.0)
    stone_legacy    = shade_surface(0, end_stone, (1.0, 0.5), (0.12, 0.04, 0.18, 0.0), (0, 0, 0), 1.0, 1.0, ef_pos_x, 1.0)
    # Lit face responds dramatically with cool-shifted directional lighting, while shadowed & back-facing stay deep!
    assert stone_flash_lit[2] > stone_base_lit[2] * 1.55, (stone_base_lit, stone_flash_lit)
    assert stone_flash_lit[1] > stone_flash_shd[1] * 3.5, ("aligned flash shadow broken", stone_flash_lit, stone_flash_shd)
    assert stone_flash_lit[1] > stone_flash_bak[1] * 3.5, ("backface volume contrast too flat", stone_flash_lit, stone_flash_bak)
    # Legacy MC (endFlashPosition == 0) matches steady baseline identically
    assert all(isclose(a, b, abs_tol=1e-5) for a, b in zip(stone_base_lit[:3], stone_legacy[:3])), (stone_base_lit, stone_legacy)

    # Rapid flash transient invalidates shadow history (alpha < 2.0) so colortex8 never drags stale shadows
    stone_trans = shade_surface(0, end_stone, (1.0, 0.5), (0.12, 0.04, 0.18, 0.0), ef_pos_x, 0.80, 0.10, ef_pos_x, 1.0)
    assert stone_trans[3] < 2.0, ("stale shadow history not bypassed during transient", stone_trans)

    # Obsidian Pillar: dramatic specular + orbital rim boost on open exterior, sheltered in closed interior
    obs_base  = shade_surface(12, obsidian, (1.0, 0.5), (0.72, 0.055, 0.03, 0.0), ef_pos_x, 0.0, 0.0, ef_pos_x, 1.0, 1.0)
    obs_flash = shade_surface(12, obsidian, (1.0, 0.5), (0.72, 0.055, 0.03, 0.0), ef_pos_x, 1.0, 1.0, ef_pos_x, 1.0, 1.0)
    obs_room  = shade_surface(12, obsidian, (1.0, 0.5), (0.72, 0.055, 0.03, 0.0), ef_pos_x, 1.0, 1.0, ef_pos_x, 0.0, 0.0)
    assert obs_flash[2] > obs_base[2] * 1.6 and obs_flash[2] > obs_room[2] * 2.5, (obs_base, obs_flash, obs_room)

    # 4. Obsidian reflection sync (deferred7) + Water/Glass sync (composite) + Held glass (gbuffers_hand_water).
    def7 = build_end_screen("deferred7.fsh", {"SSR_REFLECTIONS": False, "RT_REFLECTIONS": False, "TAA_ENABLED": False}, outputs=2)
    def7.fill("depthtex0", 0.90)
    def7.fill("colortex0", 0.02, 0.02, 0.03, 1.0)
    # Normal oct=(0.5, 0.75) -> (0, 0.707, 0.707); center ray (0, 0, -1) reflects straight to (0, +1, 0)
    def7.fill("colortex1", 0.5, 0.75, 0.5, 0.75)
    def7.fill("colortex2", 0.0, 0.0, 12.0 / 255.0, 1.0)
    def7.fill("colortex3", 0.92, 0.06, 0.0, 0.0)
    def7.fill("colortex6", *obsidian, 1.0)
    set_if(def7.program, "endFlashPosition", (0.0, 100.0, 0.0))
    set_if(def7.program, "endFlashIntensity", 0.0)
    d7_off = draw_bound(def7)[:3]
    set_if(def7.program, "endFlashIntensity", 1.0)
    d7_on  = draw_bound(def7)[:3]
    assert d7_on[2] > d7_off[2] * 3.0 and d7_on[2] >= d7_on[1] and all(isfinite(c) for c in d7_on), (d7_off, d7_on)

    comp0 = build_end_screen("composite.fsh", {"SSR_REFLECTIONS": False, "RT_REFLECTIONS": False, "TAA_ENABLED": False}, outputs=2)
    comp0.fill("colortex0", 0.02, 0.02, 0.03, 1.0)
    comp0.fill("colortex2", 0.0, 0.0, 0.0, 1.0)
    comp0.fill("colortex5", 0.25, 0.55, 0.72, 0.6)
    comp0.fill("colortex6", 0.5, 0.75, 0.5, 0.75)
    comp0.fill("colortex7", 0.0, 0.0, 2.0 / 255.0, 8.0)  # MAT_WATER
    comp0.fill("depthtex0", 0.85)
    comp0.fill("depthtex1", 0.95)
    comp0.fill("shadowtex1", 1.0)
    set_if(comp0.program, "endFlashPosition", (0.0, 100.0, 0.0))
    set_if(comp0.program, "shadowLightPosition", (0.0, 100.0, 0.0))
    set_if(comp0.program, "endFlashIntensity", 0.0)
    c0_off = draw_bound(comp0)[:3]
    set_if(comp0.program, "endFlashIntensity", 1.0)
    c0_on  = draw_bound(comp0)[:3]
    assert c0_on[2] > c0_off[2] * 1.4 and all(isfinite(c) for c in c0_on), (c0_off, c0_on)

    # 5. Void atmospheric forward Mie scattering (composite1 under DIMENSION_END).
    comp1 = build_end_screen("composite1.fsh", {"VOLUMETRIC_FOG": False, "VOLUMETRIC_LIGHT": False, "VOLUMETRIC_CLOUDS": False, "HEAT_DISTORTION": False})
    comp1.fill("colortex0", 0.05, 0.05, 0.06, 1.0)
    comp1.fill("colortex2", 0.0, 0.0, 0.0, 1.0)
    if "colortex3" in comp1.textures:
        comp1.fill("colortex3", 0.0, 0.0, 0.0, 0.0)
    comp1.program["cameraPosition"].value = (0.0, 48.0, 0.0)
    comp1.program["endFlashPosition"].value = (0.0, 10.0, -99.5)  # aligned with -Z center view ray
    comp1.fill("depthtex0", 0.9995) # distant terrain (~100 blocks with near=0.05)
    comp1.program["endFlashIntensity"].value = 0.0
    c1_far_off = draw_bound(comp1)[:3]
    comp1.program["endFlashIntensity"].value = 1.0
    c1_far_on  = draw_bound(comp1)[:3]
    comp1.fill("depthtex0", 0.99)   # close foreground (~5 blocks)
    c1_near_on = draw_bound(comp1)[:3]
    far_add = [c1_far_on[i] - c1_far_off[i] for i in range(3)]
    assert far_add[2] > 0.03 and far_add[2] >= far_add[1] > far_add[0], ("bad Mie scatter hue/mag", far_add)
    assert c1_near_on[2] - 0.06 < far_add[2] * 0.25, ("foreground not vacuum-clean", c1_near_on, far_add)

    # 6. TAA transient protection (composite2): fast convergence on flash spike & drop on textured surface.
    taa = build_end_screen("composite2.fsh", {}, size=(8, 8), outputs=2)
    taa.fill("depthtex0", 0.92)
    taa.fill("colortex2", 0.0, 0.0, 0.0, 1.0)
    # Build an 8x8 textured neighborhood (high/low contrast like End Stone / Obsidian grain)
    # so the 3x3 YCoCg variance box permits history blending, exercising applyEndFlashTAABlend!
    def write_textured(tex, center_val, alt_val):
        buf = bytearray()
        for y in range(8):
            for x in range(8):
                v = center_val if (x == 4 and y == 4) else (alt_val if ((x + y) & 1) == 0 else center_val)
                buf += pack("4f", v, v, v, 1.0)
        tex.write(bytes(buf))

    def read_center(scr):
        for name, tex in scr.textures.items():
            tex.use(scr.program[name].value)
        scr.output.use()
        scr.vao.render(moderngl.TRIANGLES, vertices=3)
        raw = scr.output.read(attachment=0, components=4, dtype="f4")
        idx = (4 * 8 + 4) * 16
        return unpack("4f", raw[idx:idx + 16])[0]

    # Flash onset: history dark (0.18), current textured lit (0.95 with dark mortar 0.18)
    taa.fill("colortex4", 0.18, 0.18, 0.18, 1.0)
    write_textured(taa.textures["colortex0"], 0.95, 0.18)
    taa.program["frameCounter"].value = 10
    taa.program["endFlashIntensity"].value = 0.0
    taa.program["previousEndFlashIntensity"].value = 0.0
    taa_steady = read_center(taa)
    taa.program["endFlashIntensity"].value = 0.85
    taa.program["previousEndFlashIntensity"].value = 0.0
    taa_onset  = read_center(taa)
    # Flash drop: history bright (0.95), current dark (0.18 with lit highlight 0.95) -> must NOT ghost!
    taa.fill("colortex4", 0.95, 0.95, 0.95, 1.0)
    write_textured(taa.textures["colortex0"], 0.18, 0.95)
    taa.program["endFlashIntensity"].value = 0.0
    taa.program["previousEndFlashIntensity"].value = 0.0
    taa_drop_steady = read_center(taa)
    taa.program["endFlashIntensity"].value = 0.0
    taa.program["previousEndFlashIntensity"].value = 0.85
    taa_drop_guard  = read_center(taa)
    assert taa_onset > taa_steady + 0.15, (taa_steady, taa_onset)
    assert taa_drop_guard < taa_drop_steady - 0.12, (taa_drop_steady, taa_drop_guard)

    # 7. Bloom threshold stabilization (composite3) + Auto-Exposure anti-pumping (composite3_a.csh).
    ae_buf = ctx.buffer(bytes(512))
    ae_buf.bind_to_storage_buffer(0)
    ae_data = bytearray(512)
    ae_data[256:288] = pack("4f4I", 1.10, 1.10, -2.5, 0.0, 1, 2000, 0, 0)
    ae_buf.write(bytes(ae_data))

    bloom = build_end_screen("composite3.fsh")
    bloom.fill("colortex0", 1.18, 1.18, 1.18, 1.0)
    bloom.program["endFlashIntensity"].value = 0.0
    b_terrain_off = draw_bound(bloom)[0]
    bloom.program["endFlashIntensity"].value = 1.0
    b_terrain_on  = draw_bound(bloom)[0]
    bloom.fill("colortex0", 6.0, 6.2, 6.8, 1.0)
    b_core_on = draw_bound(bloom)[2]
    assert b_terrain_on < b_terrain_off and b_core_on > 1.2, (b_terrain_off, b_terrain_on, b_core_on)

    ae_cs = ctx.compute_shader(preprocess_end("composite3_a.csh"))
    ae_cs["frameTime"].value = 0.05  # 20 FPS step

    def step_ae(dark_bin, bright_bin, bright_share, cur_f, prev_f):
        bins = [0] * 64
        bins[dark_bin] = int(2000 * (1.0 - bright_share))
        bins[bright_bin] = int(2000 * bright_share)
        cur_state = ae_buf.read()[256:288]
        payload = pack("64I", *bins) + cur_state + bytes(224)
        ae_buf.write(payload)
        ae_cs["endFlashIntensity"].value = cur_f
        ae_cs["previousEndFlashIntensity"].value = prev_f
        ae_cs.run(1, 1, 1)
        ctx.memory_barrier()
        return unpack("4f", ae_buf.read()[256:272])[0]

    # Settle in dark deep space, then inject a dramatic 12-frame flash surge and 12-frame decay.
    for _ in range(15):
        base_exp = step_ae(18, 36, 0.25, 0.0, 0.0)
    min_during_flash = base_exp
    prev_i = 0.0
    for step_idx in range(1, 13):
        cur_i = min(1.0, step_idx / 4.0)
        exp_v = step_ae(26, 46, 0.55, cur_i, prev_i)
        min_during_flash = min(min_during_flash, exp_v)
        prev_i = cur_i
    for step_idx in range(1, 15):
        cur_i = max(0.0, 1.0 - step_idx / 6.0)
        exp_v = step_ae(18, 36, 0.25, cur_i, prev_i)
        prev_i = cur_i
    assert 0.62 <= min_during_flash <= 1.48 and 0.62 <= exp_v <= 1.48, (base_exp, min_during_flash, exp_v)
    # Exposure stays composed during burst (never slams below 0.72x baseline) and recovers cleanly.
    assert min_during_flash >= base_exp * 0.72, ("exposure pumped too hard during flash", base_exp, min_during_flash)
    assert abs(exp_v - base_exp) < 0.16, ("exposure failed to recover cleanly", base_exp, exp_v)

    print("PASS X12-13 End Flash sky, dynamic shading, aligned PCSS/SSBO2, reflections, Mie, TAA & auto-exposure")


if __name__ == "__main__":
    context = moderngl.create_standalone_context(require=430, backend="egl")
    shadow_grid_buf = context.buffer(bytes(64))
    shadow_grid_buf.bind_to_storage_buffer(2)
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
    check_fire_and_emissives(context)
    check_shadow_grid_and_joint_integration(context)
    check_end_flash(context)

