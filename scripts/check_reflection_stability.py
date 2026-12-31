"""Optional offscreen regression checks. Run with Python, ModernGL and EGL.

Rasterized player and terrain edges exercise deceleration and grid alignment.
Static rows then isolate frame-dependent shadow and reflection sampling.
"""
from array import array
from pathlib import Path
from struct import pack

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
out vec4 result;
void main() {
    float y = (gl_FragCoord.y / 8.0 - 0.5) * 0.4;
    float x = (gl_FragCoord.x / 160.0 - 0.5) * 0.32 + 0.013 + 0.31*y;
    // Test a flat receiver and a tilted one at shorter contact distance.
    vec3 p = vec3(x, y < 0. ? -1. : -0.55 + x*0.5, -y);
    vec3 normal = normalize(vec3(y < 0. ? 0. : -0.5, 1., 0.));
    if (!player) p.xz -= motion * vec2(1., -1.);
    vec3 up = vec3(0,1,0);
    float a, c;
    float opaque = sampleShadowMap(shadow,shadow,shadow,shadow,p,normal,up,mv,sp,
                                 0.,vec3(0),true,a).r;
    float glass = sampleTranslucentShadow(shadow,shadow,p,normal,mv,sp,c);
    float expected = (player && alignGrid) ? 1.-glass : 0.;
    result = vec4(opaque, glass, abs(a-c), abs(c-expected));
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
        peak = [0.0] * 2
        for frame in range(112):
            # Cross a shadow interval in both axes and decelerate to rest.
            t = 1 - max(0, 1 - frame / 100)**3
            motion = ((1.85 + 0.68*t) % 2 - 1, (0.15 - 0.59*t) % 2 - 1)
            cast["motion"].value = receive["motion"].value = motion
            shadow.use()
            shadow.clear(1, 1, 1, 1, viewport=(size//2-128, size//2-128, 256, 256))
            if frame < 111:
                caster.render(mode=moderngl.TRIANGLE_STRIP, vertices=4)
            target.use()
            tex.use(0)
            receiver.render(vertices=3)
            data = array("f", target.read(components=4, dtype="f4"))
            assert max(data[2::4] + data[3::4]) < 1e-5, "player mask does not match visibility"
            if frame == 111:
                assert all(min(data[i::4]) > 0.999 for i in range(2)), "stale player shadow"
                break
            for i in range(2):
                assert min(data[i::4]) < 0.01 and max(data[i::4]) > 0.99, "missing shadow edge"
                if frame:
                    jump = max(abs(a - b) for a, b in zip(data[i::4], prev[i::4]))
                    peak[i] = max(peak[i], jump)
            prev = data
        print(f"Q{quality} {label} peak jumps (opaque, translucent):", *(f"{v:.5f}" for v in peak))
        if label == "control":
            assert min(peak) > 0.02, "control failed to reproduce shadow jumps"
        else:
            assert max(peak) < 0.002, f"{label} shadow moved relative to its caster"
    shadow.release()
    tex.release()


def check_world_shadows(ctx):
    """Track a fixed caster across real camera travel, including Iris recentering."""
    size, distance = 2048, 160
    matrices = """
uniform vec3 camera;
uniform vec2 localCenter;
uniform float resolution, scale;
// A rotated light grid makes a 2-block interval a fractional texel displacement.
mat4 rotation = mat4(.8,.6,0,0, 0,0,1,0, .6,-.8,0,0, 0,0,0,1);
mat4 sp = mat4(scale,0,0,0, 0,scale,0,0, 0,0,-1./256.,0, 0,0,0,1);
mat4 view() {
    mat4 mv = rotation;
    mv[3].xyz = mat3(mv) * (mod(camera, 2.) - 1.);
    return stableShadowView(mv, sp, camera, resolution);
}
vec3 point(vec2 offset, float height) {
    return vec3(localCenter.x,height,localCenter.y) + transpose(mat3(rotation))*vec3(offset,0.);
}
"""
    cast = ctx.program(vertex_shader="#version 330\n" + preprocess(str(ROOT / "lib/util/space.glsl")) + matrices + """
out vec2 local;
void main() {
    local = vec2(gl_VertexID%2 == 0 ? -0.8 : 0.012, gl_VertexID<2 ? -0.6 : 0.6);
    vec3 p = point(vec2(local.x + 0.31*local.y,local.y), 0.);
    mat4 mv = view();
    gl_Position = projectShadowCaster(sp * mv * vec4(p,1), p, mv, sp, vec2(resolution), false);
}
""", fragment_shader="""#version 330
in vec2 local;
out vec4 result;
float leaf(vec2 p) {
    return (p.y < 0. && length(fract(p * 8.) - 0.5) < 0.29) ? 0. : 1.;
}
void main() {
    vec2 u = .25*(dFdx(local)+dFdy(local)), v = .25*(dFdx(local)-dFdy(local));
    float coverage = .25*(leaf(local+u)+leaf(local-u)+leaf(local+v)+leaf(local-v));
    if (coverage < .5) discard;
    result = vec4(gl_FragCoord.z, 0., 1., 1.);
}
""")
    src = preprocess(str(ROOT / "lib/lighting/shadows.glsl"))
    # The test follows the same world points across frames, without TAA.
    src = src.replace("#define TAA_ENABLED", "// no jitter")
    src += preprocess(str(ROOT / "lib/lighting/shadow_history.glsl"))
    receive = ctx.program(vertex_shader=VERTEX, fragment_shader="#version 330\n" + src + matrices + """
uniform sampler2D shadow;
uniform float layer;
layout(location=0) out vec4 result;
layout(location=1) out vec2 saved;
void main() {
    vec2 local = (gl_FragCoord.xy / vec2(96,12) - .5) * vec2(.48,.48);
    vec3 p = point(vec2(local.x + 0.31*local.y,local.y), -1.);
    mat4 mv = view();
    vec3 up = vec3(0,1,0);
    float a, c;
    float opaque = sampleShadowMap(shadow,shadow,shadow,shadow,p,up,up,mv,sp,
                                 0.,camera,true,a).r;
    float glass = sampleTranslucentShadow(shadow,shadow,p,up,mv,sp,c);
    float weight = distantShadowWeight(p,mv,sp);
    float raw = layer > 0. ? opaque : glass;
    float vis = resolveObjectShadow(raw,p,camera-previousCameraPosition,layer,weight,0);
    float wrongLayer = resolveObjectShadow(raw,p,camera-previousCameraPosition,-layer,weight,0);
    result = vec4(opaque,glass,vis,a+c+abs(wrongLayer-raw));
    saved = vec2(vis,layer*36.);

}
""")
    caster = ctx.vertex_array(cast, [])
    receiver = ctx.vertex_array(receive, [])
    tex = ctx.texture((size, size), 4, dtype="f2")
    tex.filter = (moderngl.NEAREST, moderngl.NEAREST)
    shadow = ctx.framebuffer([tex])
    targets = [ctx.framebuffer([ctx.texture((96, 12), 4, dtype="f4"),
                                ctx.texture((96, 12), 2, dtype="f2")]) for _ in range(2)]
    receive["colortex8"].value = 1
    # Invert the shear of the test strip when projecting previous view positions.
    receive["gbufferPreviousProjection"].write(array("f", [
        1/.24,0,0,0, -.31/.24,1/.24,0,0, 0,0,1,0, 0,0,0,1]))
    for prog in (cast, receive):
        prog["scale"].value = 1 / distance
        if "resolution" in prog:
            prog["resolution"].value = size
    for dist, layer in ((1,1), (3,1), (5,1), (9,1), (24,1), (36,1), (36,-1)):
        peaks = [0.] * 3
        receive["layer"].value = layer
        targets[0].clear()
        start = 64. if dist == 9 else 14.
        for frame in range(36):
            # Camera is continuous, the light matrix wraps by two blocks.
            travel = (frame-16.4)*.037
            old = (max(frame-1, 0)-16.4)*.037
            receive["previousCameraPosition"].value = (start+old, 65., -4.-old*.35)
            x, z = dist-old, .25+old*.35
            receive["gbufferPreviousModelView"].write(array("f", [
                .8,.6,0,0, 0,0,1,0, .6,-.8,0,0, -.8*x-.6*z,-.6*x+.8*z,-35,1]))
            for prog in (cast, receive):
                prog["camera"].value = (start+travel, 65., -4.-travel*.35)
                prog["localCenter"].value = (dist-travel, 0.25+travel*.35)
            shadow.use()
            shadow.clear(1., 1., 1., 1.)
            caster.render(mode=moderngl.TRIANGLE_STRIP, vertices=4)
            targets[frame%2].color_attachments[1].use(1)
            target = targets[1-frame%2]
            target.use()
            tex.use(0)
            receiver.render(vertices=3)
            data = array("f", target.read(components=4, dtype="f4"))
            assert max(data[3::4]) == 0, "player mask or layer rejection failed"
            for i in range(3):
                assert min(data[i::4]) < .3 and max(data[i::4]) > .9, "missing caster edge"
                if frame:
                    jump = max(abs(a-b) for a,b in zip(data[i::4], previous[i::4]))
                    peaks[i] = max(peaks[i], jump)
            previous = data
        if dist < 25.:
            assert max(peaks) < .002, f"object shadow jumped at a grid or filter boundary {peaks}"
        else:
            assert peaks[2] < .12 and peaks[2] < peaks[0]*.5, "unstable distant cutout"
        print(f"world {dist:g}, layer {layer} (opaque, translucent, resolved):",
              *(f"{v:.5f}" for v in peaks))
    shadow.release()
    tex.release()


def check_leaf_coverage(ctx):
    """A hole in vegetation must reveal the depth of the next caster."""
    vert = VERTEX.replace("void main()", """
uniform float phase, blockId;
out vec2 texcoord, tileHalfSize, lmcoord;
flat out vec2 midTexCoord;
out vec4 glcolor;
out vec3 vWorldNormal;
flat out float vBlockId;
void main()""").replace("gl_Position =", """
    texcoord = p * 0.5 + 0.5 + vec2(phase,0.);
    midTexCoord = tileHalfSize = vec2(0.5);
    glcolor = vec4(1.);
    lmcoord = vec2(0.);
    vWorldNormal = vec3(0,1,0);
    vBlockId = blockId;
    gl_Position =""")
    frag = preprocess(str(ROOT / "shadow.fsh")).replace("430 compatibility", "330").replace("330 compatibility", "330")
    prog = ctx.program(vertex_shader=vert, fragment_shader=frag)
    vao = ctx.vertex_array(prog, [])
    atlas = ctx.texture((16,16), 4, (bytes([255]*4)*8 + bytes(4)*8)*16)
    atlas.filter = (moderngl.NEAREST, moderngl.NEAREST)
    atlas.use(0)
    target = ctx.framebuffer([ctx.texture((16, 16), 4, dtype="f4") for _ in range(2)],
                             depth_attachment=ctx.depth_texture((16, 16)))
    target.use()
    ctx.enable(moderngl.DEPTH_TEST)
    for block in (10002, 10003):
        prog["blockId"].value = block
        for backing in (1., .75):
            for fraction in (0., .5, 1.):
                prog["phase"].value = fraction/16
                target.clear(alpha=1. if backing < 1 else 0., depth=backing)
                vao.render(vertices=3)
                flags = array("f", target.read(attachment=1, components=4, dtype="f4"))[3::4]
                depth = array("f", target.read(attachment=-1, components=1, dtype="f4"))
                assert abs(depth[4]-.5) < 1e-5 and abs(depth[10]-backing) < 1e-5
                for z, flag in zip(depth, flags):
                    assert flag == float(z < 1.), (block, fraction, z, flag)
    # Tree leaves (10004) render as solid opaque canopies without binary cutout strobing.
    prog["blockId"].value = 10004
    for backing in (1., .75):
        for fraction in (0., .5, 1.):
            prog["phase"].value = fraction/16
            target.clear(alpha=1. if backing < 1 else 0., depth=backing)
            vao.render(vertices=3)
            flags = array("f", target.read(attachment=1, components=4, dtype="f4"))[3::4]
            depth = array("f", target.read(attachment=-1, components=1, dtype="f4"))
            assert all(abs(z - .5) < 1e-5 for z in depth), (10004, fraction, min(depth), max(depth))
            assert all(flag == 1. for flag in flags), (10004, fraction)
    ctx.disable(moderngl.DEPTH_TEST)
    print("vegetation cutouts and solid leaf canopy: PASS")


def check_held_light(ctx):
    """Trace a soul torch through a single voxel and through a wall-adjacent pane."""
    source = "#version 330\n" + preprocess(str(ROOT / "lib/lighting/voxel.glsl"))
    prog = ctx.program(vertex_shader=VERTEX, fragment_shader=source + """
uniform sampler3D volume;
uniform int blockId;
out vec4 result;
void main() {
    vec4 voxel, emission;
    classifyVoxelBlock(blockId, 0., vec3(0.), vec3(0.), voxel, emission);
    vec3 feet = vec3(0., -.15, -4.), camera = vec3(.5), n = vec3(0,0,1);
    vec3 origin = feetToVoxelPos(feet, camera) + .06*n;
    bool offhand = gl_FragCoord.x > 1.;
    vec3 light = evaluateHeldLight(volume, origin, feet, n, camera,
                                  20002, offhand ? 0 : 10, 20002, offhand ? 10 : 0);
    result = vec4(light, voxel.a);
}
""")
    target = ctx.simple_framebuffer((2, 1), dtype="f4")
    target.use()
    vao = ctx.vertex_array(prog, [])
    volume = ctx.texture3d((128, 128, 128), 4, bytes(128**3 * 4))
    volume.use(0)

    def trace(block, rgba, z=62):
        prog["blockId"].value = block
        volume.write(bytes(rgba), viewport=(64, 64, z, 1, 1, 1))
        vao.render(vertices=3)
        data = array("f", target.read(components=4, dtype="f4"))
        volume.write(bytes(4), viewport=(64, 64, z, 1, 1, 1))
        assert data[:4] == data[4:], "offhand light mismatch"
        return data[:4]

    clear = trace(10030, [0]*4)
    assert clear[3] == 0 and clear[2] > clear[1] > clear[0] > 0
    pane = trace(10032, [245, 250, 255, 66])
    assert abs(pane[3] - .26) < .001 and pane[2] > .97 * clear[2]
    red = [242, 20, 20, 66]
    stained = trace(10006, red)
    assert stained == trace(10006, red, 60), "pane lost at ray origin"
    assert stained[0] > .9 * clear[0] and stained[2] < .4 * clear[2]
    assert not any(trace(0, [255]*4)[:3]), "light leaked through opaque wall"
    volume.release()
    print("held light transmission: PASS")


def check_partial_voxels(ctx):
    """Check the same RGBA8 geometry in visibility, GI and reflection rays."""
    source = "#version 330\n" + preprocess(str(ROOT / "lib/lighting/voxel.glsl"))
    prog = ctx.program(vertex_shader=VERTEX, fragment_shader=source + """
uniform sampler3D volume, emptyGrid;
uniform vec3 start, finish;
uniform int block;
out vec4 result;
void main() {
    vec4 voxel, em;
    classifyVoxelBlock(block, 15., vec3(.5), vec3(.5), voxel, em);
    if (block == 10033) {
        // Sample directly across the boundary, half a block from the emitter.
        float dx = (gl_FragCoord.x - 1.) * .002;
        vec3 probe = sampleVoxelColoredProbe(volume, emptyGrid, vec3(1.+dx, .5, .5), vec3(0));
        result = vec4(probe.r, voxel.a, em.a, em.b);
        return;
    }
    vec3 dir = normalize(finish - start);
    bool sky;
    vec3 trans;
    vec4 first = texelFetch(volume, ivec3(start), 0);
    traceVoxelHemisphereRay(volume, emptyGrid, emptyGrid, start, dir, 8, false, vec3(0), vec3(0),
                            ivec3(0,1,0), first, sky, trans);
    vec4 reflection = traceVoxelReflectionRay(volume, emptyGrid, emptyGrid, start, dir, 8, vec3(0), vec3(0));
    vec3 vis = traceVoxelShadowRay(volume, start, finish, ivec3(finish));
    result = vec4(voxel.a, vis.r, float(sky), 1.-reflection.a);
}
""")
    target = ctx.simple_framebuffer((2, 1), dtype="f4")
    target.use()
    vao = ctx.vertex_array(prog, [])
    empty = ctx.texture3d((128,)*3, 4, bytes(128**3 * 8), dtype="f2")
    volume = ctx.texture3d((128,)*3, 4, bytes(128**3 * 4))
    empty.use(1)
    volume.use(0)
    prog["emptyGrid"].value = 1
    cell = (64, 64, 64, 1, 1, 1)

    def test(block, start, finish, passes):
        prog["block"].value = block
        prog["start"].value = tuple(64 + v for v in start)
        prog["finish"].value = tuple(64 + v for v in finish)
        vao.render(vertices=3)
        occ = array("f", target.read(components=4, dtype="f4"))[0]
        volume.write(bytes((0, 0, 0, round(255 * occ))), viewport=cell)
        vao.render(vertices=3)
        data = array("f", target.read(components=4, dtype="f4"))
        assert list(data[1:4]) == [float(passes)] * 3, (block, start, finish, data)

    def across(block, x, y, passes):
        test(block, (x, y, -1.), (x, y, 2.), passes)

    for group in (10100, 10120, 10140, 10160, 10180):
        for upper in (0, 1):
            across(group + upper, .5, .25, upper)
            across(group + upper, .5, .75, not upper)
    for x in (.25, .75):
        across(10106, x, .75, x > .5)
        across(10109, x, .25, x < .5)
        test(10102, (-1., .75, x), (2., .75, x), x > .5)
    test(10106, (.75, .75, .5), (-1., .75, .5), False)
    test(10106, (.75, .75, .5), (2., .75, .5), True)
    for block in (10110, 10111, 10113):
        across(block, .5, .4, False)
        across(block, .1, .4, True)
    across(10114, .5, .45, False)
    across(10114, .5, .60, True)
    for group in (10200, 10204):
        for direction in range(4):
            # East/west panels leave a N-S path open through the centre.
            across(group + direction, .5, .5, direction % 2 == 0)
            test(group + direction, (-1., .5, .5), (2., .5, .5), direction % 2 == 1)
        across(group, .1, .5, False)
        across(group + 2, .9, .5, False)
    for layer in range(1, 8):
        across(10209 + layer, .5, layer/8 - .04, False)
        across(10209 + layer, .5, layer/8 + .04, True)
    across(10030, .5, .45, True)
    across(10116, .5, .03, False)
    across(10116, .5, .1, True)
    across(10117, .5, .1, False)
    across(10118, .5, .1, True)
    across(0, .5, .75, False)
    prog["block"].value = 10033
    empty.write(pack("4e", .65, .65, .65, -.46), viewport=cell)
    volume.write(bytes([255, 255, 255, 120]), viewport=cell)
    vao.render(vertices=3)
    data = array("f", target.read(components=4, dtype="f4"))
    assert data[1] < .2 and 0 < data[2] < .5 and data[3] > 0, data
    assert data[0] > 0 and abs(data[0] - data[4]) < .001, data
    volume.release()
    empty.release()
    print("partial voxel shadows, GI, reflections and probe continuity: PASS")


def check_transmission(ctx):
    source = "#version 330\n" + preprocess(str(ROOT / "lib/lighting/shadows.glsl"))
    prog = ctx.program(vertex_shader=VERTEX, fragment_shader=source + """
uniform sampler2D allDepth, opaqueDepth, tint;
out vec4 result;
void main() {
    mat4 mv = mat4(1,0,0,0, 0,0,1,0, 0,-1,0,0, 0,0,0,1);
    mat4 sp = mat4(1./4.,0,0,0, 0,1./4.,0,0, 0,0,-1./256.,0, 0,0,0,1);
    vec3 p = vec3(0,-1,0), up = vec3(0,1,0);
    float mask;
    vec3 ground = sampleShadowMap(allDepth,opaqueDepth,tint,tint,p,up,up,mv,sp,0.,vec3(0),true,mask);
    float glass = sampleTranslucentShadow(opaqueDepth,tint,p,up,mv,sp,mask);
    result = vec4(ground,glass);
}
""")
    target = ctx.simple_framebuffer((1, 1), dtype="f4")
    target.use()
    vao = ctx.vertex_array(prog, [])
    textures = []
    for i, (name, pixel) in enumerate((("allDepth", [.5]), ("opaqueDepth", [1.]),
                                       ("tint", [1., .2, .1, .6]))):
        tex = ctx.texture((16, 16), len(pixel), array("f", pixel)*256, dtype="f4")
        textures.append(tex)
        tex.use(i)
        prog[name].value = i
    vao.render(vertices=3)
    red, green, blue, glass = array("f", target.read(components=4, dtype="f4"))
    assert red > .9 and red > green > blue > .0 and glass == 1., "glass transmission changed"
    # A partially transparent object in front of a solid wall can overwrite
    # shadowcolor1 but must never attenuate the opaque depth comparison.
    textures[1].write(array("f", [.5])*256)
    vao.render(vertices=3)
    assert max(array("f", target.read(components=4, dtype="f4"))) < .001
    print("glass transmission and solid backing on terrain and water: PASS")


def check_grazing_plane(ctx):
    # Same core pitch as 1024 at 160 blocks. A plane z = -20x is almost
    # parallel to the light. The left half can also carry a raised blocker.
    source = "#version 330\n" + preprocess(str(ROOT / "lib/lighting/shadows.glsl"))
    prog = ctx.program(vertex_shader=VERTEX, fragment_shader=source + """
uniform sampler2D shadow;
out vec4 result;
void main() {
    mat4 sp = mat4(.1,0,0,0, 0,.1,0,0, 0,0,-1./256.,0, 0,0,0,1);
    float x = (gl_FragCoord.x / 256. - 0.5) * 0.8;
    vec3 p = vec3(x, 0, -20.*x);
    float player, water;
    result = vec4(sampleSurfaceShadow(shadow,shadow,shadow,shadow,p,
        normalize(vec3(20,0,1)),mat4(1),sp,vec3(0),false,player,water),1);
}
""")
    target = ctx.simple_framebuffer((256, 1), dtype="f4")
    target.use()
    vao = ctx.vertex_array(prog, [])
    tex = ctx.texture((64, 64), 1, dtype="f4")
    tex.use(0)
    for blocker in (0, 2):
        row = array("f", (0.5 + (20*(i+0.5-32)*0.2945*20/64 - (blocker if i < 32 else 0))/1024
                          for i in range(64)))
        tex.write(row*64)
        vao.render(vertices=3)
        edge = array("f", target.read(components=4, dtype="f4"))[::4]
        if not blocker:
            assert min(edge) > 0.999, ("grazing plane self-shadow", min(edge))
        else:
            assert edge[0] < .001 and edge[-1] > .999
            assert max(abs(b-a) for a,b in zip(edge, edge[1:])) < .03, "single-texel step"
    print("grazing receiver plane and continuous PCF edge: PASS")


def check_merged_player_shadow(ctx):
    """Player shadows overlapping terrain shadows must never leak bright halos."""
    for quality in (2, 0):
        source = preprocess(str(ROOT / "lib/lighting/shadows.glsl"))
        source = source.replace("#define SHADOW_QUALITY 2", f"#define SHADOW_QUALITY {quality}")
        prog = ctx.program(vertex_shader=VERTEX, fragment_shader="#version 330\n" + source + """
uniform sampler2D shadowDepth, casterData;
uniform vec2 gridShift;
out vec4 result;
void main() {
    mat4 mv = mat4(1,0,0,0, 0,0,1,0, 0,-1,0,0, 0,0,0,1);
    mat4 sp = mat4(1./160.,0,0,0, 0,1./160.,0,0, 0,0,-1./256.,0, 0,0,0,1);
    float x = (gl_FragCoord.x / 128. - 0.5) * 2.0;
    vec3 p = vec3(x, -2.0, 0.0);
    float player, water;
    vec3 vis = sampleSurfaceShadow(shadowDepth, shadowDepth, casterData, casterData,
                                   p, vec3(0,1,0), mv, sp, vec3(gridShift, 1.0),
                                   false, player, water);
    result = vec4(vis.r, player, 0., 1.);
}
""")
        target = ctx.simple_framebuffer((128, 1), dtype="f4")
        target.use()
        vao = ctx.vertex_array(prog, [])
        size = 64
        depth_tex = ctx.texture((size, size), 1, array("f", [0.5]) * size**2, dtype="f4")
        depth_tex.filter = (moderngl.NEAREST, moderngl.NEAREST)
        # Central band carries player caster flag (a=0) inside a solid terrain shadow (a=1).
        caster_row = []
        for i in range(size):
            is_player = (size // 2 - 4 <= i <= size // 2 + 4)
            caster_row.extend((0.5, 1.0, 1.0, 0.0 if is_player else 1.0))
        caster_tex = ctx.texture((size, size), 4, array("f", caster_row) * size, dtype="f4")
        caster_tex.filter = (moderngl.NEAREST, moderngl.NEAREST)
        depth_tex.use(0)
        caster_tex.use(1)
        prog["shadowDepth"].value = 0
        prog["casterData"].value = 1
        for gx in (-0.48, -0.25, 0.0, 0.25, 0.48):
            prog["gridShift"].value = (gx, 0.0)
            vao.render(vertices=3)
            vis = array("f", target.read(components=4, dtype="f4"))[::4]
            assert max(vis) < 0.001, (quality, gx, max(vis))
        depth_tex.release()
        caster_tex.release()
    print("merged player + terrain shadow (zero bright halo): PASS")


def check_sunlit_block_corner(ctx):
    """A sunlit vertical wall on a flat floor must not self-shadow along the corner."""
    source = "#version 330\n" + preprocess(str(ROOT / "lib/lighting/shadows.glsl"))
    prog = ctx.program(vertex_shader=VERTEX, fragment_shader=source + """
uniform sampler2D shadowDepth, casterData;
uniform float overhang;
out vec4 result;
void main() {
    // Grazing sun from (+0.12, +0.99277, 0): shadow +Z = lightDir, +X = (0.99277, -0.12, 0).
    vec3 L = normalize(vec3(0.12, 0.9927739, 0.0));
    vec3 R = normalize(vec3(L.y, -L.x, 0.0));
    vec3 U = vec3(0.0, 0.0, 1.0);
    mat4 mv = mat4(
        R.x, U.x, L.x, 0.0,
        R.y, U.y, L.y, 0.0,
        R.z, U.z, L.z, 0.0,
        0.0, 0.0, 0.0, 1.0
    );
    mat4 sp = mat4(1./10.,0,0,0, 0,1./10.,0,0, 0,0,-1./256.,0, 0,0,0,1);
    // Walk up the sunlit +X wall face (x=0, y in [0.06, 0.90]).
    float y = mix(0.06, 0.90, gl_FragCoord.x / 64.0);
    vec3 p = vec3(0.0, y, 0.0);
    float player, water;
    vec3 vis = sampleSurfaceShadow(shadowDepth, shadowDepth, casterData, casterData,
                                   p, vec3(1,0,0), mv, sp, vec3(0.0), false, player, water);
    result = vec4(vis.r, overhang, 0., 1.);
}
""")
    target = ctx.simple_framebuffer((64, 1), dtype="f4")
    target.use()
    vao = ctx.vertex_array(prog, [])
    size = 128
    # Orthographic raster at the default 2048/160 texel scale (128/10 = 12.8).
    # Tests the sunlit +X wall (x=0, y in [0,1]) meeting floor y=0 (x >= 0),
    # versus a 1-block-thick overhanging roof (top face at y=2.0).
    L = (0.12 / (0.12**2 + 0.9927739**2)**0.5, 0.9927739 / (0.12**2 + 0.9927739**2)**0.5)
    # Octahedral encode of +Y=(0,1,0) is (0.5, 1.0); +X=(1,0,0) is (1.0, 0.5).
    for overhang in (0.0, 1.0):
        depth_row = []
        caster_row = []
        for i in range(size):
            # Distorted clip x inside linear core: x_light = (u*2 - 1) * SHADOW_SCALE * 10
            u = (i + 0.5) / size
            x_light = (u * 2.0 - 1.0) * 0.2945 * 10.0
            if overhang > 0.5:
                # 1-block-thick overhanging roof above the wall (top face y = 2.0)
                x_w = (x_light + L[0] * 2.0) / L[1]
                z_light = L[0] * x_w + L[1] * 2.0
                enc = (0.5, 1.0)
            elif x_light >= 0.0:
                # Flat floor at y = 0.0, x >= 0
                x_w = x_light / L[1]
                z_light = L[0] * x_w
                enc = (0.5, 1.0)
            elif x_light >= -L[0]:
                # Sunlit +X wall at x = 0.0, y in [0, 1]
                y_w = -x_light / L[0]
                z_light = L[1] * y_w
                enc = (1.0, 0.5)
            else:
                # Top face of block at y = 1.0, x <= 0
                x_w = (x_light + L[0]) / L[1]
                z_light = L[0] * x_w + L[1] * 1.0
                enc = (0.5, 1.0)
            d = 0.5 - z_light / 1024.0
            depth_row.append(d)
            caster_row.extend((enc[0], enc[1], 1.0, 1.0))
        depth_tex = ctx.texture((size, size), 1, array("f", depth_row) * size, dtype="f4")
        caster_tex = ctx.texture((size, size), 4, array("f", caster_row) * size, dtype="f4")
        for tex in (depth_tex, caster_tex):
            tex.filter = (moderngl.NEAREST, moderngl.NEAREST)
        depth_tex.use(0)
        caster_tex.use(1)
        prog["shadowDepth"].value = 0
        prog["casterData"].value = 1
        prog["overhang"].value = overhang
        vao.render(vertices=3)
        vis = array("f", target.read(components=4, dtype="f4"))[::4]
        if overhang < 0.5:
            assert min(vis) > 0.99, ("sunlit block corner self-shadow", min(vis))
        else:
            assert max(vis) < 0.01, ("overhanging roof light leak", max(vis))
        depth_tex.release()
        caster_tex.release()
    print("sunlit block corner and overhanging roof: PASS")


def check_projection(ctx):
    source = "#version 330\n" + preprocess(str(ROOT / "lib/util/space.glsl"))
    prog = ctx.program(vertex_shader=VERTEX, fragment_shader=source + """
out vec4 result;
void main() {
    float r = gl_FragCoord.x / 4096.;
    vec4 p = vec4(r * vec2(0.6,0.8),0.25,1.);
    vec3 uvz = distortShadowClipPos(p).xyz * 0.5 + 0.5;
    mat4 original = mat4(1.);
    original[3].xyz = vec3(.32, -.87, .4);
    mat4 proj = mat4(1./160.,0,0,0, 0,1./160.,0,0, 0,0,-1./256.,0, 0,0,0,1);
    mat4 mv = stableShadowView(original,proj,vec3(63.6+r,65.,-64.),2048.);
    mat4 inv = stableShadowInverse(original,mv,inverse(original));
    vec3 q = vec3(2.,1.,-4.);
    float f;
    vec3 sc = feetToShadowScreen(q,mv,proj,f);
    vec3 err = abs(shadowScreenToFeet(sc,inverse(proj),inv)-q);
    result = vec4(max(abs(undistortShadowScreenToClip(uvz) - p.xyz), err*0.05), uvz.y);
}
""")
    target = ctx.simple_framebuffer((4096, 1), dtype="f4")
    target.use()
    ctx.vertex_array(prog, []).render(vertices=3)
    data = array("f", target.read(components=4, dtype="f4"))
    assert max(max(data[i::4]) for i in range(3)) < 3e-6
    assert all(a < b for a, b in zip(data[3::4], data[7::4]))
    print("shadow projection: PASS (4096 radii)")


def check_altitude_shadow_stability(ctx):
    """Hovering at high Y (e.g. Y=124) under slow sun rotation must not teleport."""
    source = "#version 330\n" + preprocess(str(ROOT / "lib/util/space.glsl"))
    prog = ctx.program(vertex_shader=VERTEX, fragment_shader=source + """
out vec4 result;
void main() {
    float ang = 0.5 + gl_FragCoord.x * 0.000087;
    float ca = cos(ang), sa = sin(ang);
    mat4 mv = mat4(
        ca, 0., sa, 0.,
        sa * 0.6, 0.8, -ca * 0.6, 0.,
        -sa * 0.8, 0.6, ca * 0.8, 0.,
        0., 0., 0., 1.
    );
    mat4 proj = mat4(1./160.,0,0,0, 0,1./160.,0,0, 0,0,-1./256.,0, 0,0,0,1);
    float pitch = (2.0 * SHADOW_SCALE / 2048.0) / proj[0][0];
    mat4 aligned = stableShadowView(mv, proj, vec3(10.3, 124.0, 12.7), 2048.0);
    result = vec4(aligned[3].xy / pitch, 0., 1.);
}
""")
    target = ctx.simple_framebuffer((300, 1), dtype="f4")
    target.use()
    ctx.vertex_array(prog, []).render(vertices=3)
    data = array("f", target.read(components=4, dtype="f4"))
    xs, ys = data[0::4], data[1::4]
    max_step = 0.0
    for i in range(1, len(xs)):
        dx = ((xs[i] - xs[i - 1] + 0.5) % 1.0) - 0.5
        dy = ((ys[i] - ys[i - 1] + 0.5) % 1.0) - 0.5
        max_step = max(max_step, (dx * dx + dy * dy) ** 0.5)
    assert max_step < 0.05, ("Y=124 sun-rotation seam jump", max_step)
    print(f"high-altitude shadow stability (Y=124): PASS (max_step={max_step:.5f} px)")


def main():
    ctx = moderngl.create_standalone_context(backend="egl", require=330)
    check_projection(ctx)
    check_altitude_shadow_stability(ctx)
    check_grazing_plane(ctx)
    check_sunlit_block_corner(ctx)
    check_merged_player_shadow(ctx)
    check_leaf_coverage(ctx)
    check_held_light(ctx)
    check_partial_voxels(ctx)
    check_transmission(ctx)
    check_world_shadows(ctx)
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
    float player;
    vec3 snow = sampleShadowMap(shadowDepth,shadowDepth,surface,surface,
        vec3(u-0.5,-2,28),up,up,mv,sp,0.,vec3(0),true,player);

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

    surface.write(bytes([128, 255, 255, 255]) * size**2)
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

    for label, mat_id, reflectable in (("entity", 15, True), ("player", 23, False)):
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
