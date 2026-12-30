"""Optional offscreen regressions for the real post passes (ModernGL + EGL)."""
from math import isclose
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
    def __init__(self, ctx, path, overrides=None, size=(1, 1)):
        self.ctx = ctx
        raw = preprocess(str(ROOT / path)).replace("compatibility", "core")
        frag = apply_overrides(raw, overrides or {})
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
            # GL_SAMPLER_2D / GL_SAMPLER_3D. Initialize even unused branches
            # so a newly added texture cannot silently alias scene colour.
            kind = getattr(self.program[name], "gl_type", None)
            if kind not in (0x8B5E, 0x8B5F):
                continue
            unit = len(self.textures)
            if kind == 0x8B5F:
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
            for overlay in ((0.04, 0.12, 0.2, 0.4), (1.2, 2.4, 5.2, 0)):
                scene.fill("colortex13", *overlay)
                # Simulate a depth-writing foreground particle at z=1.
                scene.fill("depthtex0", 0.95)
                result = unpack("4f", scene.draw())
                expected = [v*(1-overlay[3])+a for v, a in zip(base[:3], overlay)] + [base[3]]
                assert all(isclose(v, e, abs_tol=1e-4) for v, e in zip(result, expected)), (mat, result, expected)
    print("PASS foreground smoke and additive lightning over water, glass, portal and sky")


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


if __name__ == "__main__":
    context = moderngl.create_standalone_context(require=430, backend="egl")
    check_overlay(context)
    check_beacon(context)
