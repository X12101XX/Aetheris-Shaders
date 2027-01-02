#!/usr/bin/env python3
"""
Aetheris Shaders — Static Audit, Cross-Profile GLSL Link Validator & Packager.

Runs on Windows, Linux, and macOS (GitHub Actions CI/CD compatible, stdlib-only).
Requires `glslangValidator` (from glslang-tools / Vulkan SDK) on PATH.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import os
import re
import subprocess
import sys
import tempfile
import zipfile

PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHADERS_ROOT = os.path.join(PROJECT_ROOT, "shaders")
INCLUDE_RE = re.compile(r'^\s*#include\s+"([^"]+)"\s*$')

DEPRECATED_PATTERNS = [
    (re.compile(r"\bftransform\s*\("), "ftransform()"),
    (re.compile(r"\btexture2D\s*\("), "texture2D()"),
    (re.compile(r"\btexture2DLod\s*\("), "texture2DLod()"),
    (re.compile(r"\btexture2DProj\s*\("), "texture2DProj()"),
    (re.compile(r"\btextureCube\s*\("), "textureCube()"),
    (re.compile(r"\bgl_FragColor\b"), "gl_FragColor"),
    (re.compile(r"\bgl_FragData\b"), "gl_FragData"),
]

PROFILES = {
    "HIGH": {},
    "LOW": {
        "SHADOW_QUALITY": 1,
        "CONTACT_SHADOWS": False,
        "GTAO_ENABLED": False,
        "RT_GI": False,
        "RT_SAMPLES": 4,
        "RT_MAX_STEPS": 24,
        "RT_NEE_SAMPLES": 2,
        "VOLUMETRIC_CLOUDS": False,
        "PLANAR_CLOUDS": True,
        "VOLUMETRIC_LIGHT": False,
        "VOLUMETRIC_FOG": False,
        "NETHER_VOLUMETRIC_MIST": False,
        "END_SKY_QUALITY": 1,
        "END_BLACKHOLE": True,
        "END_BLACKHOLE_ORBIT": 2,
        "WATER_REFRACTION": False,
        "WATER_CAUSTICS": False,
        "CHROMATIC_CAUSTICS": False,
        "RT_REFLECTIONS": False,
        "SSR_REFLECTIONS": True,
        "SSR_QUALITY": 1,
        "PUDDLE_MODE": 0,
        "PROCEDURAL_NORMALS": False,
        "HEAT_DISTORTION": False,
        "CINEMATIC_HALATION": False,
    },
    "MEDIUM": {
        "SHADOW_QUALITY": 1,
        "CONTACT_SHADOWS": False,
        "RT_SAMPLES": 6,
        "RT_MAX_STEPS": 24,
        "RT_NEE_SAMPLES": 4,
        "CLOUD_QUALITY": 1,
        "VL_SAMPLES": 8,
        "SSR_QUALITY": 1,
        "END_SKY_QUALITY": 2,
        "END_BLACKHOLE_ORBIT": 2,
        "HEAT_DISTORTION": False,
        "CINEMATIC_HALATION": False,
    },
    "ULTRA": {
        "SHADOW_QUALITY": 3,
        "RT_SAMPLES": 16,
        "RT_MAX_STEPS": 48,
        "RT_NEE_SAMPLES": 8,
        "CLOUD_QUALITY": 3,
        "SSR_QUALITY": 3,
        "VL_SAMPLES": 20,
        "PUDDLE_MODE": 2,
        "TONEMAP_OPERATOR": 3,
        "WATER_STYLE": 2,
        "END_SKY_QUALITY": 3,
        "END_BLACKHOLE_ORBIT": 3,
    },
    "RT_ONLY_NO_SSR": {
        "SSR_REFLECTIONS": False,
        "RT_REFLECTIONS": True,
        "PLANAR_CLOUDS": False,
        "VOLUMETRIC_CLOUDS": True,
        "VOLUMETRIC_FOG": True,
        "BIOME_WATER": True,
        "LIGHTNING_EFFECTS": True,
    },
    "HARD_CAUSTICS": {
        "SHADOW_QUALITY": 0,
        "COLORED_SHADOWS": False,
        "WATER_CAUSTICS": True,
        "CHROMATIC_CAUSTICS": True,
        "WATER_STYLE": 1,
        "TONEMAP_OPERATOR": 1,
        "PUDDLE_MODE": 2,
    },
    "HARD_COLORED": {
        "SHADOW_QUALITY": 0,
        "COLORED_SHADOWS": True,
        "WATER_CAUSTICS": True,
        "VOLUMETRIC_CLOUDS": False,
        "PLANAR_CLOUDS": True,
        "VOLUMETRIC_FOG": False,
        "VOLUMETRIC_LIGHT": True,
    },
    "ALL_OFF": {
        "SHADOW_QUALITY": 0,
        "COLORED_SHADOWS": False,
        "CONTACT_SHADOWS": False,
        "GTAO_ENABLED": False,
        "RT_GI": False,
        "SUBSURFACE_SCATTERING": False,
        "HANDHELD_LIGHT": False,
        "FIRE_EFFECTS": False,
        "LIGHTNING_EFFECTS": False,
        "VOLUMETRIC_CLOUDS": False,
        "PLANAR_CLOUDS": False,
        "VOLUMETRIC_LIGHT": False,
        "VOLUMETRIC_FOG": False,
        "NETHER_VOLUMETRIC_MIST": False,
        "NETHER_BIOME_ATMOSPHERE": False,
        "NETHER_BIOLUMINESCENCE": False,
        "END_BLACKHOLE": False,
        "END_BLACKHOLE_ORBIT": 0,
        "END_SKY_QUALITY": 1,
        "HEAT_DISTORTION": False,
        "NIGHT_STARS": False,
        "NIGHT_AURORA": False,
        "BIOME_WATER": False,
        "WATER_WAVES": False,
        "WATER_CAUSTICS": False,
        "CHROMATIC_CAUSTICS": False,
        "WATER_REFRACTION": False,
        "WATER_FOAM": False,
        "RT_REFLECTIONS": False,
        "SSR_REFLECTIONS": False,
        "PUDDLE_MODE": 0,
        "WAVING_PLANTS": False,
        "WAVING_LEAVES": False,
        "AUTO_PBR": False,
        "LABPBR_SUPPORT": False,
        "PROCEDURAL_NORMALS": False,
        "GLOWING_ORES": False,
        "TAA_ENABLED": False,
        "BLOOM_ENABLED": False,
        "CINEMATIC_HALATION": False,
        "LENS_FLARE": False,
        "AUTO_EXPOSURE": False,
        "TONEMAP_OPERATOR": 2,
    },
}


def strip_comments(src: str) -> str:
    src = re.sub(r"/\*[\s\S]*?\*/", lambda m: "\n" * m.group(0).count("\n"), src)
    src = re.sub(r"//[^\n]*", "", src)
    return src


def preprocess(path: str, visited=None) -> str:
    if visited is None:
        visited = set()
    ap = os.path.abspath(path)
    if ap in visited:
        return ""
    visited = visited | {ap}
    out = []
    with open(ap, "r", encoding="utf-8") as f:
        for line in f:
            m = INCLUDE_RE.match(line)
            if m:
                inc = m.group(1)
                if inc.startswith("/"):
                    ip = os.path.join(SHADERS_ROOT, inc.lstrip("/").replace("/", os.sep))
                else:
                    ip = os.path.join(os.path.dirname(ap), inc.replace("/", os.sep))
                if not os.path.isfile(ip):
                    raise FileNotFoundError(f"Missing include {inc} in {ap}")
                out.append(preprocess(ip, visited))
            else:
                out.append(line)
    return "".join(out)


def apply_overrides(src: str, ov: dict) -> str:
    out = []
    for line in src.splitlines(keepends=True):
        rep = False
        for k, v in ov.items():
            if v is False and re.match(rf"^\s*#define\s+{re.escape(k)}\b", line):
                out.append(f"// OFF: {line}")
                rep = True
                break
            if v is True and re.match(rf"^\s*//\s*#define\s+{re.escape(k)}\b", line):
                out.append(f"#define {k}\n")
                rep = True
                break
            if not isinstance(v, bool):
                if re.match(rf"^\s*#define\s+{re.escape(k)}\s+", line):
                    out.append(f"#define {k} {v}\n")
                    rep = True
                    break
                m = re.match(rf"^\s*const\s+(int|float)\s+{re.escape(k)}\s*=", line)
                if m:
                    out.append(f"const {m.group(1)} {k} = {v};\n")
                    rep = True
                    break
        if not rep:
            out.append(line)
    return "".join(out)


def run_static_audits() -> list:
    errors = []
    settings_path = os.path.join(SHADERS_ROOT, "lib", "settings.glsl")
    with open(settings_path, "r", encoding="utf-8") as f:
        s_src = f.read()

    toggles, defined, option_ranges = set(), set(), {}
    for line in s_src.splitlines():
        rng_m = re.search(r"//\s*\[([^\]]+)\]", line)
        rng_vals = rng_m.group(1).split() if rng_m else None

        m = re.match(r"^\s*#define\s+([A-Za-z0-9_]+)(?:\s+([^\s/]+))?", line)
        if m and m.group(1) != "AETHERIS_SETTINGS_GLSL":
            name, default_val = m.group(1), m.group(2)
            defined.add(name)
            if default_val is None:
                toggles.add(name)
            elif rng_vals is not None:
                option_ranges[name] = rng_vals
                if default_val not in rng_vals:
                    errors.append(
                        f"settings.glsl: default {name}={default_val} not in allowed range {rng_vals}"
                    )
        mc = re.match(r"^\s*const\s+(?:int|float|bool)\s+([A-Za-z0-9_]+)\s*=\s*([^\s;]+)\s*;", line)
        if mc and not mc.group(1).startswith("MAT_"):
            name, default_val = mc.group(1), mc.group(2)
            defined.add(name)
            if rng_vals is not None:
                option_ranges[name] = rng_vals
                if default_val not in rng_vals:
                    errors.append(
                        f"settings.glsl: default {name}={default_val} not in allowed range {rng_vals}"
                    )

    # 1. GLSL syntax, Vulkan/Core compatibility, Iris option scanner, RENDERTARGETS & orphan stage detection
    for dp, _, fns in os.walk(SHADERS_ROOT):
        fset = set(fns)
        for fn in sorted(fns):
            if not fn.endswith((".vsh", ".fsh", ".csh", ".glsl")):
                continue
            full = os.path.join(dp, fn)
            rel = os.path.relpath(full, SHADERS_ROOT)
            rel_posix = rel.replace(os.sep, "/")
            with open(full, "r", encoding="utf-8") as f:
                raw = f.read()

            if fn.endswith((".vsh", ".fsh", ".csh")) and not rel_posix.startswith("program/"):
                first = next((l.strip() for l in raw.splitlines() if l.strip()), "")
                if first not in ("#version 330 compatibility", "#version 430 compatibility"):
                    errors.append(f"{rel_posix}: bad #version {first!r}")
                if fn.endswith((".vsh", ".fsh")):
                    mate = fn[:-4] + (".fsh" if fn.endswith(".vsh") else ".vsh")
                    if mate not in fset:
                        errors.append(f"{rel_posix}: orphan shader stage missing paired '{mate}'")

            clean = strip_comments(raw)
            for pat, lbl in DEPRECATED_PATTERNS:
                if pat.search(clean):
                    errors.append(f"{rel_posix}: deprecated GLSL construct '{lbl}'")

            for ln, line in enumerate(raw.splitlines(), 1):
                if re.match(r"^\s*#\s*(?:el)?if\b", line):
                    for md in re.finditer(r"\bdefined\s*\(\s*([A-Za-z0-9_]+)\s*\)", line):
                        if md.group(1) in toggles:
                            errors.append(
                                f"{rel_posix}:{ln}: Iris option-scanner hazard on '{md.group(1)}' "
                                "(use nested #ifdef/#ifndef)"
                            )

            if fn.endswith(".fsh") and fn != "final.fsh":
                exp = preprocess(full)
                rt = re.search(r"/\*\s*RENDERTARGETS:\s*([0-9,\s]+)\*/", exp)
                locs = sorted(
                    int(x) for x in re.findall(r"layout\s*\(\s*location\s*=\s*(\d+)\s*\)\s*out\b", exp)
                )
                if not rt:
                    errors.append(f"{rel_posix}: missing /* RENDERTARGETS: ... */")
                else:
                    tgts = [t.strip() for t in rt.group(1).split(",") if t.strip()]
                    if locs != list(range(len(tgts))):
                        errors.append(f"{rel_posix}: RENDERTARGETS {tgts} != layout outs {locs}")

    # 2. shaders.properties <-> settings.glsl <-> localization 1-to-1 parity & range checks
    with open(os.path.join(SHADERS_ROOT, "shaders.properties"), "r", encoding="utf-8") as f:
        p_src = f.read()
    prop_opts = set()
    for m in re.finditer(r"^\s*screen\.[A-Z0-9_]+\s*=\s*(.+)$", p_src, re.M):
        for tok in m.group(1).split():
            if not tok.startswith("["):
                prop_opts.add(tok)
    for m in re.finditer(r"^\s*(profile\.[A-Z0-9_]+)\s*=\s*(.+)$", p_src, re.M):
        prof_name = m.group(1)
        for tok in m.group(2).split():
            if "=" in tok:
                opt, val = tok.split("=", 1)
                prop_opts.add(opt)
                if opt in option_ranges and val not in option_ranges[opt]:
                    errors.append(
                        f"shaders.properties ({prof_name}): {opt}={val} not in allowed range {option_ranges[opt]}"
                    )
            else:
                opt = tok.lstrip("!")
                prop_opts.add(opt)
                if opt in defined and opt not in toggles:
                    errors.append(
                        f"shaders.properties ({prof_name}): '{tok}' used as boolean toggle but '{opt}' is a value option"
                    )

    # 2b. Iris strict single-space directive checks (image.* and bufferObject.*)
    for raw_line in p_src.splitlines():
        s = raw_line.strip()
        if not s or s.startswith("#") or "=" not in s:
            continue
        k, v = s.split("=", 1)
        k = k.strip()
        v = v.strip()
        if k.startswith("image."):
            parts = v.split(" ")
            if "" in parts:
                errors.append(f"shaders.properties ({k}): multiple consecutive spaces break Iris value.split(' '): {v!r}")
            elif len(parts) not in (7, 8, 9):
                errors.append(f"shaders.properties ({k}): expected 7/8/9 tokens, got {len(parts)}: {v!r}")
            elif len(parts) == 9 and parts[5].lower() == "false":
                # 3D absolute image: verify integer dimensions
                for dim_tok in parts[6:9]:
                    if not dim_tok.isdigit():
                        errors.append(f"shaders.properties ({k}): non-integer 3D dimension {dim_tok!r}")
        elif k.startswith("bufferObject."):
            parts = v.split(" ")
            if "" in parts:
                errors.append(f"shaders.properties ({k}): multiple consecutive spaces break Iris value.split(' '): {v!r}")
            elif len(parts) not in (1, 2, 4):
                errors.append(f"shaders.properties ({k}): unexpected token count {len(parts)}: {v!r}")

    miss_s = prop_opts - defined
    if miss_s:
        errors.append(f"Options in shaders.properties missing in settings.glsl: {sorted(miss_s)}")

    lkeys = {}
    for lang in ("en_US.lang", "zh_CN.lang"):
        with open(os.path.join(SHADERS_ROOT, "lang", lang), "r", encoding="utf-8") as f:
            ls = f.read()
        keys = set(re.findall(r"^\s*([A-Za-z0-9_.-]+)\s*=", ls, re.M))
        lkeys[lang] = keys
        lo = {k[7:] for k in keys if k.startswith("option.") and not k.endswith(".comment")}
        if prop_opts - lo:
            errors.append(f"Missing in {lang}: {sorted(prop_opts - lo)}")
        if lo - prop_opts:
            errors.append(f"Extra in {lang}: {sorted(lo - prop_opts)}")
        for k in sorted(keys):
            if k.startswith("value."):
                parts = k.split(".", 2)
                if len(parts) == 3:
                    _, opt, val = parts
                    if opt not in option_ranges:
                        errors.append(f"{lang}: value key '{k}' references unknown value option '{opt}'")
                    elif val not in option_ranges[opt]:
                        errors.append(
                            f"{lang}: value key '{k}' has value '{val}' outside {option_ranges[opt]}"
                        )
    if lkeys["en_US.lang"] != lkeys["zh_CN.lang"]:
        errors.append(
            f"Lang mismatch: en-zh={sorted(lkeys['en_US.lang'] - lkeys['zh_CN.lang'])} "
            f"zh-en={sorted(lkeys['zh_CN.lang'] - lkeys['en_US.lang'])}"
        )

    # 3. block.properties, item.properties & entity.properties duplicate & syntax check
    for prop_file, prefix in (
        ("block.properties", "block"),
        ("item.properties", "item"),
        ("entity.properties", "entity"),
    ):
        prop_path = os.path.join(SHADERS_ROOT, prop_file)
        if not os.path.isfile(prop_path):
            continue
        with open(prop_path, "r", encoding="utf-8") as f:
            bp = re.sub(r"\\\r?\n", " ", f.read())
        seen = {}
        for line in bp.splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            m = re.match(rf"^{prefix}\.(\d+)\s*=\s*(.+)$", line)
            if not m:
                errors.append(f"{prop_file} unrecognized line: {line[:60]}")
                continue
            for tok in m.group(2).split():
                if tok in seen:
                    errors.append(
                        f"Duplicate {prefix} '{tok}' in {prefix}.{seen[tok]} and {prefix}.{m.group(1)}"
                    )
                seen[tok] = m.group(1)

    # 4. Nether (world-1) explicit pipeline parity check against root shaders/
    nether_dir = os.path.join(SHADERS_ROOT, "world-1")
    root_stages = sorted(
        fn for fn in os.listdir(SHADERS_ROOT)
        if fn.endswith((".vsh", ".fsh", ".csh")) and os.path.isfile(os.path.join(SHADERS_ROOT, fn))
    )
    for fn in root_stages:
        if not os.path.isfile(os.path.join(nether_dir, fn)):
            errors.append(f"world-1/{fn}: missing explicit Nether pass matching root shaders/{fn}")

    return errors


def run_glslang_links() -> int:
    pairs = []
    computes = []
    for dp, _, fns in os.walk(SHADERS_ROOT):
        fset = set(fns)
        for fn in sorted(fns):
            if fn.endswith(".vsh") and (fn[:-4] + ".fsh") in fset:
                pairs.append((os.path.join(dp, fn), os.path.join(dp, fn[:-4] + ".fsh")))
            elif fn.endswith(".csh"):
                computes.append(os.path.join(dp, fn))

    preprocessed_pairs = []
    for vsh, fsh in pairs:
        rel = os.path.relpath(vsh, SHADERS_ROOT)[:-4]
        preprocessed_pairs.append((rel, preprocess(vsh), preprocess(fsh)))

    preprocessed_computes = []
    for csh in computes:
        rel = os.path.relpath(csh, SHADERS_ROOT)
        preprocessed_computes.append((rel, preprocess(csh)))

    print(
        f"Linking {len(pairs)} shader pairs + {len(computes)} compute shaders "
        f"x {len(PROFILES)} profiles = {(len(pairs) + len(computes)) * len(PROFILES)} checks..."
    )
    fails = 0
    max_workers = min(8, os.cpu_count() or 4)
    with tempfile.TemporaryDirectory() as td:
        def check_pair(args):
            pn, ov, rel, v_raw, f_raw = args
            ve = apply_overrides(v_raw, ov) if ov else v_raw
            fe = apply_overrides(f_raw, ov) if ov else f_raw
            sn = f"{pn}__{rel.replace(os.sep, '__')}"
            vp, fp = os.path.join(td, sn + ".vert"), os.path.join(td, sn + ".frag")
            with open(vp, "w", encoding="utf-8", newline="\n") as out:
                out.write(ve)
            with open(fp, "w", encoding="utf-8", newline="\n") as out:
                out.write(fe)
            proc = subprocess.run(["glslangValidator", "-l", vp, fp], capture_output=True, text=True)
            out_txt = (proc.stdout + "\n" + proc.stderr).strip()
            failed = proc.returncode != 0 or "WARNING:" in out_txt or "ERROR:" in out_txt
            return pn, rel, failed, out_txt

        def check_comp(args):
            pn, ov, rel, c_raw = args
            ce = apply_overrides(c_raw, ov) if ov else c_raw
            sn = f"{pn}__{rel.replace(os.sep, '__')}"
            cp = os.path.join(td, sn + ".comp")
            with open(cp, "w", encoding="utf-8", newline="\n") as out:
                out.write(ce)
            proc = subprocess.run(["glslangValidator", cp], capture_output=True, text=True)
            out_txt = (proc.stdout + "\n" + proc.stderr).strip()
            failed = proc.returncode != 0 or "WARNING:" in out_txt or "ERROR:" in out_txt
            return pn, rel, failed, out_txt

        with ThreadPoolExecutor(max_workers=max_workers) as pool:
            for pn, ov in PROFILES.items():
                pair_tasks = [(pn, ov, rel, vr, fr) for rel, vr, fr in preprocessed_pairs]
                comp_tasks = [(pn, ov, rel, cr) for rel, cr in preprocessed_computes]
                pf = 0
                for _, rel, failed, out_txt in pool.map(check_pair, pair_tasks):
                    if failed:
                        print(f"[FAIL] [{pn}] {rel}\n{out_txt}")
                        fails += 1
                        pf += 1
                for _, rel, failed, out_txt in pool.map(check_comp, comp_tasks):
                    if failed:
                        print(f"[FAIL] [{pn}] {rel}\n{out_txt}")
                        fails += 1
                        pf += 1
                print(
                    f"  {pn:16s}: {'PASS' if pf == 0 else f'{pf} FAILED'} "
                    f"({len(pairs)} programs + {len(computes)} compute)"
                )
    print(f"TOTAL LINK FAILURES: {fails}")
    return fails


def package_zip(output_path: str) -> None:
    os.makedirs(os.path.dirname(os.path.abspath(output_path)), exist_ok=True)
    count = 0
    with zipfile.ZipFile(output_path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for dp, _, fns in os.walk(SHADERS_ROOT):
            for fn in sorted(fns):
                full = os.path.join(dp, fn)
                arcname = "shaders/" + os.path.relpath(full, SHADERS_ROOT).replace(os.sep, "/")
                zf.write(full, arcname)
                count += 1
        for meta in ("README.md", "LICENSE"):
            mp = os.path.join(PROJECT_ROOT, meta)
            if os.path.isfile(mp):
                zf.write(mp, meta)
                count += 1
    kb = os.path.getsize(output_path) / 1024.0
    print(f"PACKAGED: {output_path} ({kb:.2f} KB, {count} entries)")


def main() -> None:
    parser = argparse.ArgumentParser(description="Validate and package Aetheris Shaders.")
    parser.add_argument("--package", metavar="ZIP_PATH", help="Package shader pack zip after validation passes.")
    parser.add_argument("--skip-link", action="store_true", help="Run only static/config audits (skip glslangValidator).")
    args = parser.parse_args()

    errors = run_static_audits()
    print(f"Static/config errors: {len(errors)}")
    for e in errors:
        print("  ERR:", e)

    link_fails = 0 if args.skip_link else run_glslang_links()
    if errors or link_fails:
        sys.exit(1)

    if args.package:
        package_zip(args.package)


if __name__ == "__main__":
    main()
