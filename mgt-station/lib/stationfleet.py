#!/usr/bin/env python3
"""IoT fleet helper, management station: what releases and deployments need. Adds to
shared/lib/fleetlib.py (read its docstring for the registry basics):

  check-manifest FILE            validate a release manifest
                                 (releases/<svc>/<rel>.env), print KEY=VALUE
  render-deployment --manifest M --ring R [--out O]
                                 render a Greengrass deployment from the service's
                                 deployment.template.json, the manifest and the
                                 environment (AWS_REGION ACCOUNT_ID FLEET_ACTOR)
  check-recipe --dir D --component C --version V
                                 check recipe name/version/artifact URIs, print
                                 the artifact file names
  render-recipe --dir D --bucket B [--out O]
                                 substitute the artifact bucket into a recipe
Nothing here calls AWS.
"""
import os
import re
import sys
import json
import argparse

# The role-neutral code lives in shared/. Found relative to this file only (never
# from the environment), as an installed copy or in the checkout.
_HERE = os.path.dirname(os.path.abspath(__file__))
for _d in (os.path.join(_HERE, "..", "shared", "lib"), os.path.join(_HERE, "..", "..", "shared", "lib")):
    if os.path.isfile(os.path.join(_d, "fleetlib.py")):
        sys.path.insert(0, _d)
        break
else:
    sys.exit("ERROR: shared/lib/fleetlib.py not found")
import fleetlib  # noqa: E402
from fleetlib import *  # noqa: E402,F401,F403

fleetlib.SERVICES_CANDIDATES[:] = [os.path.join(_HERE, "..", "services")]

# --------------------------------------------------------------------------- manifests
def parse_manifest(path, reg):
    """releases/<svc>/<rel>.env: SERVICE, RELEASE, one COMPONENT=<name>=<version>
    per component of the service, and CONFIG_<VAR>= for each declared config."""
    v = parse_kv(path, {"SERVICE", "RELEASE"}, repeatable=("COMPONENT",), prefixes=("CONFIG_",))
    s = resolve_service(reg, v.get("SERVICE", ""))
    if v["SERVICE"] != s["name"]:
        raise Invalid(f"{path}: SERVICE={v['SERVICE']}, expected {s['name']}")
    rel = v.get("RELEASE", "")
    if not RELEASE.match(rel):
        raise Invalid(f"{path}: missing or malformed RELEASE {rel!r}")
    if path.endswith(".env"):
        if os.path.basename(path)[:-4] != rel:
            raise Invalid(f"{path}: RELEASE={rel} does not match file name")
        if os.path.basename(os.path.dirname(os.path.abspath(path))) != s["dir"]:
            raise Invalid(f"{path}: a {s['name']} release must be in releases/{s['dir']}/")
    comps = {}
    for entry in v.get("COMPONENT", []):
        name, _, ver = entry.partition("=")
        if name not in s["components"]:
            raise Invalid(f"{path}: {name!r} is not a component of {s['name']} ({' '.join(s['components'])})")
        if name in comps:
            raise Invalid(f"{path}: duplicate COMPONENT {name}")
        if not SEMVER.match(ver):
            raise Invalid(f"{path}: malformed version for {name}: {ver!r} (expected MAJOR.MINOR.PATCH)")
        comps[name] = ver
    missing = [c for c in s["components"] if c not in comps]
    if missing:
        raise Invalid(f"{path}: missing COMPONENT {', '.join(missing)} (every component of {s['name']} must be pinned)")
    config = {}
    for k, val in v.items():
        if k.startswith("CONFIG_"):
            var = k[len("CONFIG_"):]
            if var not in s["config"]:
                raise Invalid(f"{path}: unknown key {k} ({s['name']} declares: {' '.join(sorted(s['config'])) or 'none'})")
            if not s["config"][var].match(val):
                raise Invalid(f"{path}: malformed {k} {val!r}")
            config[var] = val
    missing = [f"CONFIG_{c}" for c in sorted(s["config"]) if c not in config]
    if missing:
        raise Invalid(f"{path}: missing {', '.join(missing)}")
    return {"service": s, "release": rel, "components": comps, "config": config}


def cmd_check_manifest(a, reg):
    m = parse_manifest(a.file, reg)
    print(f"SERVICE={m['service']['name']}\nSERVICE_DIR={m['service']['dir']}\nRELEASE={m['release']}")
    for c in m["service"]["components"]:
        print(f"COMPONENT={c}={m['components'][c]}")
    for var in sorted(m["config"]):
        print(f"CONFIG_{var}={m['config'][var]}")


# --------------------------------------------------------------------------- deployment
PLACEHOLDER = re.compile(r"\{\{([A-Z_]+|VERSION:[A-Za-z0-9.]+|CONFIG:[A-Z][A-Z0-9_]*)\}\}")


def substitute(node, env, used):
    if isinstance(node, str):
        def repl(m):
            used.add(m.group(1))
            if m.group(1) not in env:
                raise Invalid(f"template placeholder {{{{{m.group(1)}}}}} has no value")
            return env[m.group(1)]
        return PLACEHOLDER.sub(repl, node)
    if isinstance(node, list):
        return [substitute(x, env, used) for x in node]
    if isinstance(node, dict):
        return {k: substitute(v, env, used) for k, v in node.items()}
    return node


def render_deployment(reg, manifest_path, ring, env):
    m = parse_manifest(manifest_path, reg)
    s, _stage = resolve_ring(reg, ring)
    if s is not m["service"]:
        raise Invalid(f"ring {ring} belongs to {s['name']}, but release {m['release']} is a {m['service']['name']} release")
    values, problems = {"RING": ring, "RELEASE": m["release"], "SERVICE": s["name"]}, []
    for key, rx in RENDER_ENV.items():
        val = env.get(key, "")
        if not val:
            problems.append(f"{key} is empty")
        elif not rx.match(val):
            problems.append(f"{key} is malformed: {val!r}")
        else:
            values[key] = val
    if problems:
        raise Invalid("; ".join(problems))
    values.update({f"VERSION:{c}": v for c, v in m["components"].items()})
    values.update({f"CONFIG:{k}": v for k, v in m["config"].items()})
    with open(os.path.join(s["path"], "deployment.template.json"), encoding="utf-8") as fh:
        template = json.load(fh)
    used = set()
    doc = substitute(template, values, used)
    if doc.get("targetArn", "").rsplit("/", 1)[-1] != ring or ":thinggroup/" not in doc.get("targetArn", ""):
        raise Invalid(f"{s['dir']}/deployment.template.json: targetArn must be the ring's thing group ({{{{RING}}}})")
    if set(doc.get("components", {})) != set(m["components"]):
        raise Invalid(f"{s['dir']}/deployment.template.json deploys {sorted(doc.get('components', {}))}, "
                      f"the release pins {sorted(m['components'])}")
    unused = [f"CONFIG_{k}" for k in m["config"] if f"CONFIG:{k}" not in used]
    if unused:
        raise Invalid(f"{', '.join(unused)} is not used by {s['dir']}/deployment.template.json")
    # configurationUpdate.merge is a JSON *string* in the Greengrass API. The
    # template keeps it as an object so it can be validated; serialise here.
    for name, comp in doc["components"].items():
        upd = comp.get("configurationUpdate")
        if upd and isinstance(upd.get("merge"), (dict, list)):
            upd["merge"] = json.dumps(upd["merge"], separators=(",", ":"), sort_keys=True)
        if comp.get("componentVersion") != m["components"][name]:
            raise Invalid(f"{name}: componentVersion must be {{{{VERSION:{name}}}}}")
    return doc


def cmd_render_deployment(a, reg):
    doc = render_deployment(reg, a.manifest, a.ring, dict(os.environ))
    write_json(doc, a.out)

# --------------------------------------------------------------------------- recipes
def recipe_fields(path):
    text = open(path, encoding="utf-8").read()
    def top(key):
        m = re.search(rf'^{key}:\s*"?([^"\n]+?)"?\s*$', text, re.M)
        return m.group(1) if m else None
    uris = re.findall(r"^\s*-\s*URI:\s*(\S+)\s*$", text, re.M)
    return top("ComponentName"), top("ComponentVersion"), uris


# Greengrass platform architectures a manifest may name, and the suffix of the
# per-arch artifact (<name>-<suffix>.zip, from build-artifact.sh) it must carry
RECIPE_ARCHES = {"aarch64": "aarch64", "amd64": "x86_64"}


def recipe_manifests(text):
    """[(architecture or None, [artifact URIs])] for each manifest of a recipe."""
    out = []
    for block in re.split(r"^\s*-\s*Platform:\s*$", text, flags=re.M)[1:]:
        arch = re.search(r'^\s*architecture:\s*"?([^"\s]+)"?\s*$', block, re.M)
        out.append((arch.group(1) if arch else None,
                    re.findall(r"^\s*-\s*URI:\s*(\S+)\s*$", block, re.M)))
    return out


def cmd_check_recipe(a):
    path = os.path.join(a.dir, "recipe.yaml")
    try:
        name, version, uris = recipe_fields(path)
    except OSError as e:
        fail(str(e))
    errs = []
    if name != a.component:
        errs.append(f"ComponentName is {name!r}, expected {a.component!r}")
    if version != a.version:
        errs.append(f"ComponentVersion is {version!r}, expected {a.version!r}")
    if not uris:
        errs.append("recipe has no artifact URIs")
    files = []
    prefix = f"s3://ART_BUCKET/{a.component}/{a.version}/"
    for uri in uris:
        if not uri.startswith(prefix):
            errs.append(f"artifact URI {uri} does not start with {prefix}")
            continue
        fname = uri[len(prefix):]
        if "/" in fname or not fname:
            errs.append(f"artifact URI {uri} must name a single file")
        elif not os.path.isfile(os.path.join(a.dir, fname)):
            errs.append(f"artifact {fname} referenced by recipe is missing from {a.dir}")
        elif fname not in files:
            files.append(fname)
    for arch, muris in recipe_manifests(open(path, encoding="utf-8").read()):
        if arch is None:
            continue
        if arch not in RECIPE_ARCHES:
            errs.append(f"manifest architecture {arch!r} is not one of {', '.join(RECIPE_ARCHES)}")
            continue
        for uri in muris:
            m = re.search(r"-(aarch64|x86_64)\.zip$", uri)
            if m and m.group(1) != RECIPE_ARCHES[arch]:
                errs.append(f"{arch} manifest ships {uri.rsplit('/', 1)[-1]} (built for {m.group(1)})")
    if errs:
        fail(f"{path}: " + "; ".join(errs))
    print("\n".join(files))


def cmd_render_recipe(a):
    if not BUCKET.match(a.bucket):
        fail(f"malformed bucket {a.bucket!r}")
    text = open(os.path.join(a.dir, "recipe.yaml"), encoding="utf-8").read()
    out = text.replace("s3://ART_BUCKET/", f"s3://{a.bucket}/")
    if "ART_BUCKET" in out:
        fail("recipe still contains ART_BUCKET outside an s3:// artifact URI")
    if a.out:
        with open(a.out, "w", encoding="utf-8") as fh:
            fh.write(out)
    else:
        sys.stdout.write(out)




def extend(sub, reg_parser):
    reg_parser("check-manifest", cmd_check_manifest).add_argument("file")
    s = reg_parser("render-deployment", cmd_render_deployment)
    s.add_argument("--manifest", required=True); s.add_argument("--ring", required=True); s.add_argument("--out")
    s = sub.add_parser("check-recipe"); s.add_argument("--dir", required=True)
    s.add_argument("--component", required=True); s.add_argument("--version", required=True)
    s.set_defaults(fn=cmd_check_recipe)
    s = sub.add_parser("render-recipe"); s.add_argument("--dir", required=True)
    s.add_argument("--bucket", required=True); s.add_argument("--out"); s.set_defaults(fn=cmd_render_recipe)


if __name__ == "__main__":
    fleetlib.main(extend)
