"""Optional offscreen voxel regressions. Run with Python, ModernGL and EGL."""
from array import array
from math import isclose, pi
from pathlib import Path
import re
from struct import pack

import moderngl

from validate_and_package import preprocess

ROOT = Path(__file__).resolve().parents[1] / "shaders"


def source(path):
    return preprocess(str(ROOT / path)).replace("430 compatibility", "430 core")


class Grid:
    """Exercise the real macro grid, cache dispatches and GLSL ray functions."""

    def __init__(self, ctx):
        self.ctx = ctx
        props = (ROOT / "shaders.properties").read_text(encoding="utf-8")
        size = int(re.search(r"bufferObject\.1\s*=\s*(\d+)", props)[1])
        self.ssbo = ctx.buffer(reserve=size)
        self.ssbo.bind_to_storage_buffer(1)
        self.reduce = ctx.compute_shader(source("deferred.csh"))
        self.cache = ctx.compute_shader(source("deferred_a.csh"))
        self.textures = {}
        for i, name in enumerate(("voxelAlbedoTex", "voxelEmitTex", "voxelIrradATex", "voxelIrradBTex")):
            tex = ctx.texture3d((128, 128, 128), 4, dtype="f1" if i == 0 else "f2")
            tex.write(bytes(128**3 * (4 if i == 0 else 8)))
            self.textures[name] = tex
            tex.use(i)
            for shader in (self.reduce, self.cache):
                if name in shader:
                    shader[name].value = i
            if i >= 2:
                tex.bind_to_image(i, read=False)
                self.cache[name[:-3] + "Img"].value = i
        self.cache["gbufferModelViewInverse"].write(pack("16f", *[int(i % 5 == 0) for i in range(16)]))
        self.cache["sunPosition"].value = (0, 1, 0)
        self.cache["moonPosition"].value = (0, -1, 0)
        self.shadow = ctx.texture((1, 1), 1, pack("f", 1.0), dtype="f4")
        self.shadow.use(4)
        self.cache["shadowtex1"].value = 4

    def block(self, pos, occ, rgb=(0.5, 0.5, 0.5), emission=(0, 0, 0, 0)):
        self.textures["voxelAlbedoTex"].write(bytes(round(x * 255) for x in (*rgb, occ)), (*pos, 1, 1, 1))
        self.textures["voxelEmitTex"].write(pack("4e", *emission), (*pos, 1, 1, 1))

    def dispatch(self, frame=0):
        self.reduce.run(8, 8, 8)
        self.ctx.memory_barrier()
        self.cache["frameCounter"].value = frame
        self.cache.run(16, 16, 16)
        self.ctx.memory_barrier()

    def evaluate(self, code, n=1):
        header = "#version 430 core\n#define VOXEL_USE_MACRO_SSBO\n"
        shader = self.ctx.compute_shader(header + source("lib/lighting/voxel.glsl") + """
layout(local_size_x = 1) in;
layout(std430, binding = 2) buffer Output { vec4 results[]; };
uniform sampler3D alb, emit, cache;
void main() {
    int i = int(gl_GlobalInvocationID.x);
""" + code + "\n}")
        for i, name in enumerate(("alb", "emit", "cache")):
            if name in shader:
                shader[name].value = i
        out = self.ctx.buffer(reserve=16*n)
        out.bind_to_storage_buffer(2)
        shader.run(n)
        self.ctx.memory_barrier()
        data = array("f", out.read())
        out.release()
        shader.release()
        return list(zip(*(data[i::4] for i in range(4))))


def check_outer_lights(grid):
    # A single macro emitter must follow the same attenuation curve across
    # every receiver cell, even when there are no near lights in the mask.
    grid.block((64, 64, 64), 1, emission=(1, 2, 3, 1))
    grid.dispatch()
    values = grid.evaluate("""
    float dist = 5.5 + float(i)*0.125;
    vec3 p = vec3(0.5, 0.5, 0.5) + vec3(dist + 0.06, 0, 0);
    vec3 n = vec3(-1, 0, 0), localLight;
    float sky;
    vec3 light = evaluateVoxelColoredLighting(alb, emit, cache, p, vec3(0), n, n,
        false, 0.0, vec3(0), vec3(0), 0, 0, 0, 0, vec2(i, 7), 5, sky, localLight);
    results[i] = vec4(light * (dist*dist + 1.2) / float(RT_COLORED_LIGHT_STRENGTH), dist);
""", 165)
    for r, g, b, d in values:
        for channel, power in zip((r, g, b), (1, 2, 3)):
            assert isclose(channel, power/pi, rel_tol=1e-4), (d, channel, power/pi)

    # Cross tile and volume boundaries. Ranks must reach every active cell
    # exactly once, and a light removed since the previous dispatch must vanish.
    grid.block((64, 64, 64), 0)
    cells = [(x, y, z) for x in (0, 3, 4, 7, 8, 11, 12) for y in (0, 4, 8) for z in (0, 4, 8)]
    for x, y, z in cells:
        grid.block((4*x, 4*y, 4*z), 1, emission=(1, 1, 1, 1))
    grid.dispatch()
    expected = {x + 32*y + 1024*z for x, y, z in cells if x < 12}
    ranks = grid.evaluate("""
    int count = emitterRanges[0].lightCount;
    results[i] = vec4(count, activeMacroCell(0, min(i, max(count - 1, 0))), 0, 0);
""", len(expected))
    assert ranks[0][0] == len(expected) and {r[1] for r in ranks} == expected
    for x, y, z in cells:
        grid.block((4*x, 4*y, 4*z), 0)
    print("PASS active light ranks and distance-corrected irradiance at 165 positions")


if __name__ == "__main__":
    context = moderngl.create_standalone_context(require=430, backend="egl")
    scene = Grid(context)
    check_outer_lights(scene)
