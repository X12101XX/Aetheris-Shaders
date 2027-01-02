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
        sg_size = int(re.search(r"bufferObject\.2\s*=\s*(\d+)", props)[1])
        self.shadow_grid_ssbo = ctx.buffer(bytes(sg_size))
        self.shadow_grid_ssbo.bind_to_storage_buffer(2)
        reduction = source("deferred.csh").replace("layout(r32ui)", "layout(r32ui, binding=0)")
        self.reduce = ctx.compute_shader(reduction.replace("layout(rgba8)", "layout(rgba8, binding=1)"))
        self.detail = ctx.texture3d((128, 128, 128), 1, bytes(128**3 * 4), dtype="u4")
        self.detail.bind_to_image(0, write=False)
        # Explicit bindings avoid driver-dependent image uniform assignment.
        def irradiance_pass(path):
            cache = source(path)
            for binding, image in enumerate(("voxelIrradAImg", "voxelIrradBImg"), 2):
                cache = cache.replace(f"layout(rgba16f) writeonly uniform image3D {image}",
                                      f"layout(rgba16f, binding={binding}) writeonly uniform image3D {image}")
            for binding, image in enumerate(("voxelFaceAImg", "voxelFaceBImg"), 4):
                cache = cache.replace(f"layout(r32ui) writeonly uniform uimage3D {image}",
                                      f"layout(r32ui, binding={binding}) writeonly uniform uimage3D {image}")
            return ctx.compute_shader(cache)

        self.cache = irradiance_pass("deferred_a.csh")
        self.probes = irradiance_pass("deferred_b.csh")
        self.textures = {}
        for i, name in enumerate(("voxelAlbedoTex", "voxelEmitTex", "voxelIrradATex", "voxelIrradBTex")):
            tex = ctx.texture3d((128, 128, 128), 4, dtype="f1" if i == 0 else "f2")
            tex.write(bytes(128**3 * (4 if i == 0 else 8)))
            self.textures[name] = tex
            tex.use(i)
            for shader in (self.reduce, self.cache, self.probes):
                if name in shader:
                    shader[name].value = i
            if i >= 2:
                tex.bind_to_image(i, read=False)
        for i, name in enumerate(("voxelFaceATex", "voxelFaceBTex"), 5):
            tex = ctx.texture3d((384, 256, 128), 1, dtype="u4")
            tex.write(bytes(384 * 256 * 128 * 4))
            self.textures[name] = tex
            tex.use(i)
            if name in self.cache:
                self.cache[name].value = i
            tex.bind_to_image(i - 1, read=False)
        self.textures["voxelAlbedoTex"].bind_to_image(1)
        self.cache["gbufferModelViewInverse"].write(pack("16f", *[int(i % 5 == 0) for i in range(16)]))
        self.cache["shadowModelView"].write(pack("16f", *[int(i % 5 == 0) for i in range(16)]))
        self.cache["shadowProjection"].write(pack("16f", 1/160, 0, 0, 0, 0, 1/160, 0, 0,
                                                  0, 0, -1/256, 0, 0, 0, 0, 1))
        self.cache["sunPosition"].value = (1, 1, 0)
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
        for shader in (self.cache, self.probes):
            shader["frameCounter"].value = frame
            shader.run(16, 16, 16)
            self.ctx.memory_barrier()

    def evaluate(self, code, n=1):
        header = "#version 430 core\n#define VOXEL_USE_MACRO_SSBO\n#define VOXEL_USE_FACE_CACHE\n"
        shader = self.ctx.compute_shader(header + source("lib/lighting/block_material.glsl") + source("lib/water/thickness.glsl") + """
layout(local_size_x = 1) in;
layout(std430, binding = 3) buffer Output { vec4 results[]; };
uniform sampler3D alb, emit, cache;
uniform usampler3D faceCache;
void main() {
    int i = int(gl_GlobalInvocationID.x);
""" + code + "\n}")
        for i, name in enumerate(("alb", "emit", "cache")):
            if name in shader:
                shader[name].value = i
        if "faceCache" in shader:
            shader["faceCache"].value = 5
        out = self.ctx.buffer(reserve=16*n)
        out.bind_to_storage_buffer(3)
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
    vec3 light = evaluateVoxelColoredLighting(alb, emit, cache, faceCache, p, vec3(0), n, n,
        false, 0.0, vec3(0), vec3(0), vec3(0), vec3(0), 0, 0, 0, 0, vec2(i, 7), 5, sky, localLight);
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
    results[i] = vec4(count, activeMacroCell(0, min(i, max(count - 1, 0))),
                      emitterRanges[0].probeCount, 0);
""", len(expected))
    assert ranks[0][0] == len(expected) and {r[1] for r in ranks} == expected
    nearby = {x + 32*y + 1024*z for x, y, z in cells if max(x, y, z) < 8}
    assert ranks[0][2] == len(nearby) and {r[1] for r in ranks[:len(nearby)]} == nearby
    for x, y, z in cells:
        grid.block((4*x, 4*y, 4*z), 0)
    print("PASS active light ranks and distance-corrected irradiance at 165 positions")


def check_sun_faces(grid):
    # A deliberately unoccluded shadow map isolates the face selection.
    # The same surface must reflect sunlight on its top/east but never
    # on its underside/west, also after several cache feedback passes.
    grid.block((64, 64, 64), 0.85)
    for frame in range(5):
        grid.dispatch(frame)
    values = grid.evaluate("""
    vec3 n = (i < 2 ? vec3(1,0,0) : vec3(0,1,0)) * ((i & 1) == 0 ? 1.0 : -1.0);
    vec3 p = vec3(64.5) + n * 1.5;
    vec3 sun = normalize(vec3(1,1,0));
    bool sky;
    vec3 trans;
    vec3 diffuse = traceVoxelHemisphereRay(alb, emit, cache, faceCache, p, -n, 8, true, sun,
        vec3(1), ivec3(abs(n)), vec4(0), sky, trans);
    vec4 spec = traceVoxelReflectionRay(alb, emit, cache, faceCache, p, -n, 8, sun, vec3(1));
    vec4 hit = texelFetch(cache, ivec3(64), 0);
    results[i] = vec4(diffuse.r, spec.r, hit.r, cachedOccupancy(hit.a));
""", 4)
    for i, (diffuse, spec, bleed, occ) in enumerate(values):
        assert bleed == 0 and isclose(occ, 217/255, abs_tol=1e-6), values
        if i % 2 == 0:
            assert min(diffuse, spec) > 0.1, values
        else:
            assert diffuse == spec == 0, values
    grid.block((64, 64, 64), 0)
    print("PASS one-block roof and wall, diffuse and specular, five frames")


def check_water_columns(grid):
    for x in range(64, 68):
        grid.block((x, 64, 64), 0.18)
    data = grid.evaluate("""
    vec3 front = vec3(64.0 + float(i), 64.5, 64.5);
    float thickness = waterColumnLength(alb, front, vec3(1,0,0), vec3(-1,0,0));
    results[i] = vec4(thickness);
""", 4)
    assert [t[0] for t in data] == [4, 3, 2, 1], data
    for x in range(64, 68):
        grid.block((x, 64, 64), 0)
    print("PASS finite water columns against the sky")


def check_dense_lights(grid):
    # The probe prefix must leave the full list's N/K compensation intact.
    # All 36 differently coloured emitters are visible on the same plane.
    expected = [0.0] * 3
    positions = []
    for y in range(-10, 11, 4):
        for z in range(-10, 11, 4):
            powers = (2 + (z + 10)//4, 1 + (y + 10)//4, 3)
            pos = (76, 64+y, 64+z)
            positions.append(pos)
            grid.block(pos, 1, emission=(*powers, 1))
            d2 = 12**2 + y*y + z*z
            for j, power in enumerate(powers):
                expected[j] += power * 12 / (pi * d2**0.5 * (d2 + 1.2))
    grid.dispatch()
    values = grid.evaluate("""
    vec3 p = vec3(0.44, 0.5, 0.5), localLight;
    vec3 n = vec3(1, 0, 0);
    float sky;
    vec3 light = evaluateVoxelColoredLighting(alb, emit, cache, faceCache, p, vec3(0), n, n,
        false, 0.0, vec3(0), vec3(0), vec3(0), vec3(0), 0, 0, 0, 0, vec2(i / 64, i % 64), i, sky, localLight);
    results[i] = vec4(light / float(RT_COLORED_LIGHT_STRENGTH), 1);
""", 4096)
    for channel, power in zip(zip(*values), expected):
        measured = sum(channel) / len(channel)
        assert isclose(measured, power, rel_tol=0.025), (measured, power)
    for pos in positions:
        grid.block(pos, 0)
    print("PASS dense active list against analytic RGB irradiance (36 lights, 4096 samples)")


def check_air_probes(grid):
    # Eye at an air cell centre, a pool and glass several cells from a
    # cyan emitter. A solid wall should cut off all three paths.
    grid.block((70, 64, 64), 1, emission=(2, 8, 12, 1))
    grid.block((64, 65, 64), 0.18)
    grid.block((64, 66, 64), 0.26)
    for blocked in (False, True):
        if blocked:
            for y in range(64, 67):
                grid.block((67, y, 64), 0.85)
        grid.dispatch()
        values = grid.evaluate("""
    results[i] = vec4(sampleVoxelColoredProbe(emit, cache, vec3(0, i, 0), vec3(0.5)), 1);
""", 3)
        for r, g, b, _ in values:
            if blocked:
                assert max(r, g, b) == 0, values
            else:
                assert b > g > r > 0.001, values
    for x in (64, 67, 70):
        for y in range(64, 67):
            grid.block((x, y, 64), 0)
    print("PASS shadowed air, pool and glass probes")


def check_waterlogged_arms(grid):
    # A west wall arm and east fence rails. Include water in *all* cells.
    for x, tag, arms in ((64, 230, 1 | 16), (65, 233, 4), (66, 220, 0), (67, 222, 0), (68, 0, 0)):
        grid.block((x, 64, 64), tag/255)
        grid.detail.write(pack("I", 256 | arms), (x, 64, 64, 1, 1, 1))
    grid.dispatch()
    data = grid.evaluate("""
    vec4 cell = texelFetch(alb, ivec3(64 + i, 64, 64), 0);
    vec3 inv = vec3(1e20, 1e20, 1);
    float h = i == 0 ? 0.95 : 0.8;
    bool west = hitsVoxelShape(cell, vec3(0.1, h, -1), inv, 3.0);
    bool east = hitsVoxelShape(cell, vec3(0.9, h, -1), inv, 3.0);
    bool gap = hitsVoxelShape(cell, vec3(0.9, 0.66, -1), inv, 3.0);
    results[i] = vec4(round(255.0*cell.a), west, east, gap);
""", 5)
    assert [v[0] for v in data] == [230, 233, 220, 222, 46], data
    assert data[0][1:3] == (1, 0) and data[1][1:] == (0, 1, 0), data
    for x in range(64, 69):
        grid.block((x, 64, 64), 0)
        grid.detail.write(bytes(4), (x, 64, 64, 1, 1, 1))
    print("PASS waterlogged solids, tall wall arm and fence rail gap")


def check_cauldron(grid):
    (occ, red, green, blue), (fill, surface, rim, side) = grid.evaluate("""
    vec4 voxel, lamp;
    classifyVoxelBlock(10034, 15, vec3(1), vec3(1), voxel, lamp);
    results[i] = i == 0 ? vec4(voxel.a, lamp.rgb)
        : vec4(lamp.a, cauldronMaterial(1,-28), cauldronMaterial(1,-32), cauldronMaterial(0,-28));
""", 2)
    assert (surface, rim, side) == (21, 11, 11) and 0 < fill < 0.5
    grid.block((64,64,64), occ, emission=(red, green, blue, fill))
    grid.dispatch()
    values = grid.evaluate("""
    vec3 dir = i == 0 ? vec3(0,-1,0) : i == 1 ? vec3(0,1,0) : vec3(1,0,0);
    vec3 center = macroCells[macroCellIndex(ivec3(16))].centroidAndCnt.xyz;
    vec3 p = center - dir * 2.0;
    if (i == 2) p.y = 64.5; // side probe centred below the rim
    vec3 vis = traceVoxelShadowRay(alb, p, center, ivec3(64));
    vec4 refl = traceVoxelReflectionRay(alb, emit, cache, faceCache, p, dir, 8, vec3(0), vec3(0));
    vec3 probe = sampleVoxelColoredProbe(emit, cache, p - 64.0, vec3(0));
    results[i] = vec4(vis.r, refl.r, probe.r, center.y);
""", 3)
    assert min(values[0][:3]) > 0.01 and values[0][3] == 64.9375, values
    assert all(max(v[:3]) == 0 for v in values[1:]), values
    grid.block((64,64,64), 0)
    print("PASS cauldron materials, upper opening and occluded iron shell")


def check_cache_emitters(grid):
    # Seal five faces so the +X cache ray is the sole contributor. At
    # frame 0 its X component is ~0.98 at y=105 (hit), ~0.48 at y=61
    # (miss). A larger blue emitter behind the red torch catches misses.
    blocks = []
    for y in (105, 61):
        for dx,dy,dz in ((0,0,0), (-1,0,0), (0,1,0), (0,-1,0), (0,0,1), (0,0,-1)):
            pos = (64+dx, y+dy, 64+dz)
            blocks.append(pos)
            grid.block(pos, 0.85)
        pos = (65,y,64)
        blocks.append(pos)
        grid.block(pos, 0.45, emission=(10, 0, 0, 0.32))
        for dy in range(-2, 3):
            for dz in range(-2, 3):
                pos = (66, y+dy, 64+dz)
                blocks.append(pos)
                grid.block(pos, 1, emission=(0, 0, 10, 1))
    grid.dispatch()
    hit, miss = grid.evaluate("""
        results[i] = texelFetch(cache, ivec3(64, i == 0 ? 105 : 61, 64), 0);
    """, 2)
    assert hit[0] > 0 and hit[2] == 0 and miss[0] == 0 and miss[2] > 0, (hit, miss)
    for pos in blocks:
        grid.block(pos, 0)
    print("PASS cache ray terminates on a partial lamp and reaches the next lamp on a miss")


def check_fire_fallback(ctx):
    shader = ctx.compute_shader("#version 430 core\n" + source("lib/lighting/voxel.glsl") + """
        layout(local_size_x = 1) in;
        layout(std430, binding = 3) buffer Output { vec4 result; };
        uniform sampler2D atlas;
        void main() {
            vec2 mid = vec2(0.5), halfSize = vec2(0.499);
            int id = resolveEmissiveBlockId(0, 15, atlas, mid, halfSize);
            vec4 a, e;
            ivec3 vc;
            bool valid;
            packVoxelVertexData(vec3(0), vec3(0), vec4(2,3,4,15), id, atlas,
                                mid, halfSize, vec3(1), vc, valid, a, e);
            result = vec4(float(id), a.a, e.a, float(isEmissiveBlockId(10033)));
        }
    """)
    out = ctx.buffer(reserve=16)
    out.bind_to_storage_buffer(3)
    tex = ctx.texture((16,16), 4)
    tex.use(0)
    for rgb, cutout, expected in (((255,120,20), True, 10017),
                                  ((20,205,255), True, 10018),
                                  ((255,110,20), False, 0)):
        tex.write(bytes(c for y in range(16) for x in range(16)
                        for c in (*rgb, 0 if cutout and y < 6 else 255)))
        shader.run()
        ctx.memory_barrier()
        block, occ, fill, pickle = array("f", out.read())
        assert block == expected and (occ < 0.72) == cutout and fill > 0 and pickle == 1
    print("PASS stripped fire IDs, opaque lamp control and waterlogged sea pickle")


def check_light_leaks(grid):
    # 1) A 1-block-thick solid wall at x=64 with a bright emitter at x=66 must
    # bounce light on its +X face while staying completely dark on its -X face,
    # and must not bleed into an adjacent probe or a ray embedded in the wall.
    wall = [(64, y, z) for y in range(61, 68) for z in range(61, 68)]
    emitters = [(66, y, z) for y in range(62, 67) for z in range(62, 67)]
    for pos in wall:
        grid.block(pos, 0.85, rgb=(0.8, 0.8, 0.8))
    for pos in emitters:
        grid.block(pos, 1.0, rgb=(1.0, 0.5, 0.1), emission=(12.0, 6.0, 1.0, 1.0))
    for frame in range(5):
        grid.dispatch(frame)
    values = grid.evaluate("""
    bool sky;
    vec3 trans;
    if (i == 0) {
        // Dark -X side looking at the 1-block wall
        vec3 p = vec3(63.5, 64.5, 64.5);
        vec3 diff = traceVoxelHemisphereRay(alb, emit, cache, faceCache, p, vec3(1,0,0), 8, true, vec3(0), vec3(0), ivec3(1,0,0), vec4(0), sky, trans);
        vec4 spec = traceVoxelReflectionRay(alb, emit, cache, faceCache, p, vec3(1,0,0), 8, vec3(0), vec3(0));
        vec3 probe = sampleVoxelColoredProbe(emit, cache, vec3(-0.08, 0.5, 0.5), vec3(0));
        results[i] = vec4(diff.r, spec.r, probe.r, 0);
    } else if (i == 1) {
        // Seam pixel embedded inside the 1-block wall trying to reach the +X emitter
        vec3 inside = vec3(64.02, 64.5, 64.5);
        vec4 first = texelFetch(alb, ivec3(64), 0);
        vec3 vis = traceVoxelShadowRay(alb, inside, vec3(66.5, 64.5, 64.5), ivec3(66, 64, 64));
        vec3 diff = traceVoxelHemisphereRay(alb, emit, cache, faceCache, inside, vec3(1,0,0), 8, true, vec3(0), vec3(0), ivec3(0,1,0), first, sky, trans);
        vec4 spec = traceVoxelReflectionRay(alb, emit, cache, faceCache, inside, vec3(1,0,0), 8, vec3(0), vec3(0));
        results[i] = vec4(vis.r, diff.r, spec.r, 0);
    } else {
        // Lit +X face of the 1-block wall (viewed from air at x=65.5) must retain bounce
        vec3 p = vec3(65.5, 64.5, 64.5);
        vec3 diff = traceVoxelHemisphereRay(alb, emit, cache, faceCache, p, vec3(-1,0,0), 8, true, vec3(0), vec3(0), ivec3(1,0,0), vec4(0), sky, trans);
        vec4 tinted, em;
        classifyVoxelBlock(10035, 0.0, vec3(0.2), vec3(0.2), tinted, em);
        results[i] = vec4(diff.r, tinted.a, em.a, 0);
    }
""", 3)
    assert max(values[0][:3]) == 0, ("1-block wall leaked to dark side or probe", values[0])
    assert max(values[1][:3]) == 0, ("embedded solid start cell leaked through wall", values[1])
    assert values[2][0] > 0.05 and isclose(values[2][1], 0.85, abs_tol=1e-4) and values[2][2] == 0, values[2]
    for pos in wall + emitters:
        grid.block(pos, 0)

    # 2) L-corner macro-cell centroid must snap to an actual emitter outside the walls,
    # never landing inside the dark corner room.
    l_wall = [(65, 65, 65), (65, 66, 65), (66, 65, 65), (65, 65, 66), (66, 65, 66), (65, 66, 66)]
    l_emit = [(64, 66, 66), (66, 64, 66)]
    for pos in l_wall:
        grid.block(pos, 0.85)
    for pos in l_emit:
        grid.block(pos, 1.0, emission=(12.0, 6.0, 1.0, 1.0))
    grid.dispatch(0)
    cpos = grid.evaluate("""
    vec3 c = macroCells[macroCellIndex(ivec3(16))].centroidAndCnt.xyz;
    float e = texelFetch(emit, ivec3(floor(c)), 0).a;
    results[i] = vec4(c, e);
""", 1)[0]
    assert cpos[3] > 0.5, ("macro centroid landed outside an emitter", cpos)
    for pos in l_wall + l_emit:
        grid.block(pos, 0)
    print("PASS 1-block wall face isolation, embedded seam guard, tinted glass and L-corner macro snap")


if __name__ == "__main__":
    context = moderngl.create_standalone_context(require=430, backend="egl")
    scene = Grid(context)
    check_outer_lights(scene)
    check_sun_faces(scene)
    check_water_columns(scene)
    check_dense_lights(scene)
    check_air_probes(scene)
    check_waterlogged_arms(scene)
    check_cauldron(scene)
    check_cache_emitters(scene)
    check_light_leaks(scene)
    check_fire_fallback(context)
