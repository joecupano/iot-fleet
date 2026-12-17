#!/usr/bin/env python3
"""IoT fleet helper, role-neutral part: strict validation and JSON-aware rendering.

Stdlib only. Nothing here calls AWS; every output can be inspected before a
request is sent. This module is used by BOTH the administrator workstation and
the management station, so it holds only what neither role may be without and
neither role gains power from: the service registry, the device and artifact
policies, the policy linter. It is imported by the role entry scripts, which add
their own subcommands:

  workstation/lib/adminfleet.py   administrator workstation: access policies, the
                                  station role, service control policy, alerts
  mgt-station/lib/stationfleet.py management station: manifests, deployments, recipes

Service registry (mgt-station/services/<svc>/service.conf; --services DIR or
$FLEET_SERVICES_DIR):
  services                       one line per service: dir, name, description
  service-info SVC               KEY=VALUE facts of one service (folder or name)
  ring-info RING                 the service and stage a ring belongs to
  rings                          every ring, Base first
  component-service COMPONENT    the service folder that owns a component

Subcommands
  render-policy KIND [--out O]   KIND: thing | tes | tes-trust | art-bucket
                                 (roles register more kinds)
  check-policy FILE              lint an IAM/IoT policy for over-broad grants
  json-equal A B                 exit 0 if two JSON files are semantically equal
"""
import argparse
import json
import os
import re
import sys

SEMVER = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+$")
RELEASE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,31}$")
THING = re.compile(r"^edge-(rpi|nuc)-[0-9a-f]{8}$")
REGION = re.compile(r"^[a-z]{2}(-gov)?-[a-z]+-[0-9]$")
ACCOUNT = re.compile(r"^[0-9]{12}$")
BUCKET = re.compile(r"^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$")
IAM_NAME = re.compile(r"^[A-Za-z0-9+=,.@_-]{1,64}$")
ACTOR = re.compile(r"^[a-z_][a-z0-9_.-]{0,31}$")

# Service registry. Every custom component lives in COMPONENT_NAMESPACE, under
# exactly one service's COMPONENT_PREFIX; AWS-provided components (PUBLIC_PREFIX)
# are deployed only by the Base service. Greengrass nucleus lite itself is not a
# deployable component: it is installed from its .deb, pinned in
# workstation/image/greengrass/artifacts.lock.
COMPONENT_NAMESPACE = "com.ne2z."
PUBLIC_PREFIX = "aws.greengrass."
BASE = "base"
BASE_PREFIX = COMPONENT_NAMESPACE + "platform."   # the Base service's own components (HostUpdate)
SERVICE_DIR = re.compile(r"^[a-z][a-z0-9]{1,15}$")
SERVICE_NAME = re.compile(r"^[A-Z][A-Za-z0-9]{1,15}$")
RING = re.compile(r"^([A-Z][A-Za-z0-9]{1,15})-(Canary|Prod)$")
COMPONENT = re.compile(r"^[A-Za-z][A-Za-z0-9]*(\.[A-Za-z][A-Za-z0-9]*)+$")
CONFIG_VAR = re.compile(r"^[A-Z][A-Z0-9_]{0,31}$")
SERVICE_KEYS = {"SERVICE", "DESCRIPTION", "COMPONENT_PREFIX", "COMPONENTS"}
DESCRIPTION = re.compile(r"^[A-Za-z0-9 ,.()/+:'-]{1,120}$")

# Environment values the deployment renderer consumes, with their validators.
RENDER_ENV = {"AWS_REGION": REGION, "ACCOUNT_ID": ACCOUNT, "FLEET_ACTOR": ACTOR}

# Actions that AWS does not let us scope to a resource ARN. Every other Allow
# must name specific resources.
WILDCARD_RESOURCE_OK = {
    "greengrass:ResolveComponentCandidates",  # no resource-level permissions
}


class Invalid(Exception):
    pass


def fail(msg):
    print(f"ERROR: {msg}", file=sys.stderr)
    sys.exit(2)



# Set by the role entry script: where to look for the service registry when
# neither --services nor $FLEET_SERVICES_DIR is given.
SERVICES_CANDIDATES = []

# Policy kinds this module can render, and the registry the roles extend. Each
# renderer takes the parsed arguments. Linting allows extra wildcard-resource
# actions per kind (WILDCARD_OK_BY_KIND); check-policy flags a role may add.
POLICY_KINDS = {}
WILDCARD_OK_BY_KIND = {}
CHECK_POLICY_FLAGS = {}     # "--station" -> frozenset of actions that may use Resource "*"
POLICY_ARGS = []            # extra render-policy options: ("--bucket", {})


# --------------------------------------------------------------------------- service registry
def services_root(arg=None):
    """--services, else $FLEET_SERVICES_DIR, else the first of SERVICES_CANDIDATES,
    which each role's entry script sets (shared code does not know where it runs)."""
    d = arg or os.environ.get("FLEET_SERVICES_DIR", "")
    if not d:
        for cand in SERVICES_CANDIDATES:
            if os.path.isdir(cand):
                d = cand
                break
    if not d or not os.path.isdir(d):
        raise Invalid(f"service registry not found ({d or 'FLEET_SERVICES_DIR is not set'})")
    return d


def parse_kv(path, allowed, repeatable=(), prefixes=()):
    """KEY=VALUE lines, never executed. Returns {key: value} ({key: [values]} for
    repeatable keys). Unknown and duplicate keys are errors."""
    values = {}
    with open(path, encoding="utf-8") as fh:
        for n, raw in enumerate(fh, 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            m = re.match(r"^([A-Z][A-Z0-9_]*)=(.*)$", line)
            if not m:
                raise Invalid(f"{path}:{n}: expected KEY=VALUE, got {line!r}")
            key, val = m.group(1), m.group(2).strip()
            if key not in allowed and key not in repeatable and not key.startswith(tuple(prefixes) or ("\0",)):
                raise Invalid(f"{path}:{n}: unknown key {key}")
            if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
                val = val[1:-1]
            if key in repeatable:
                values.setdefault(key, []).append(val)
            elif key in values:
                raise Invalid(f"{path}:{n}: duplicate key {key}")
            else:
                values[key] = val
    return values


def load_service(root, name):
    path = os.path.join(root, name, "service.conf")
    if not SERVICE_DIR.match(name):
        raise Invalid(f"{root}/{name}: service folder must match {SERVICE_DIR.pattern}")
    v = parse_kv(path, SERVICE_KEYS, prefixes=("CONFIG_",))
    svc = v.get("SERVICE", "")
    if not SERVICE_NAME.match(svc) or svc.lower() != name:
        raise Invalid(f"{path}: SERVICE must be {name} in any capitalisation, starting with a capital "
                      f"(it names the rings <SERVICE>-Canary and <SERVICE>-Prod), got {svc!r}")
    if not DESCRIPTION.match(v.get("DESCRIPTION", "")):
        raise Invalid(f"{path}: DESCRIPTION missing or has unexpected characters")
    comps = v.get("COMPONENTS", "").split()
    if not comps:
        raise Invalid(f"{path}: COMPONENTS is empty")
    if len(set(comps)) != len(comps):
        raise Invalid(f"{path}: duplicate entry in COMPONENTS")
    for c in comps:
        if not COMPONENT.match(c):
            raise Invalid(f"{path}: malformed component name {c!r}")
    prefix = v.get("COMPONENT_PREFIX", "")
    config = {}
    for k, rx in v.items():
        if not k.startswith("CONFIG_"):
            continue
        var = k[len("CONFIG_"):]
        if not CONFIG_VAR.match(var):
            raise Invalid(f"{path}: malformed config name {k}")
        if not (rx.startswith("^") and rx.endswith("$")):
            raise Invalid(f"{path}: {k} must be an anchored regex (^...$)")
        try:
            config[var] = re.compile(rx)
        except re.error as e:
            raise Invalid(f"{path}: {k} is not a valid regex: {e}")
    custom = []
    if name == BASE:
        if prefix not in ("", BASE_PREFIX):
            raise Invalid(f"{path}: the Base service's COMPONENT_PREFIX is {BASE_PREFIX}, not {prefix!r}")
        for c in comps:
            if prefix and c.startswith(prefix):
                if not os.path.isfile(os.path.join(root, name, "components", c, "recipe.yaml")):
                    raise Invalid(f"{path}: component {c} has no components/{c}/recipe.yaml")
                custom.append(c)
            elif not c.startswith(PUBLIC_PREFIX):
                raise Invalid(f"{path}: Base deploys AWS-provided {PUBLIC_PREFIX}* components and its own "
                              f"{BASE_PREFIX}* components, not {c}")
    else:
        if not (prefix.startswith(COMPONENT_NAMESPACE) and prefix.endswith(".") and COMPONENT.match(prefix[:-1])):
            raise Invalid(f"{path}: COMPONENT_PREFIX must look like {COMPONENT_NAMESPACE}<service>., got {prefix!r}")
        for c in comps:
            if not c.startswith(prefix):
                raise Invalid(f"{path}: component {c} is outside COMPONENT_PREFIX {prefix}")
            if not os.path.isfile(os.path.join(root, name, "components", c, "recipe.yaml")):
                raise Invalid(f"{path}: component {c} has no components/{c}/recipe.yaml")
        custom = comps
    # Service components never run as root: what they need from the host is the
    # baseline (edge/host-prep.sh). Only Base platform components (HostUpdate,
    # which applies that baseline) may.
    if name != BASE:
        for c in custom:
            recipe = open(os.path.join(root, name, "components", c, "recipe.yaml"), encoding="utf-8").read()
            if re.search(r"^\s*RequiresPrivilege:\s*\"?(true|True|yes)\"?\s*(#.*)?$", recipe, re.M):
                raise Invalid(f"{path}: component {c} sets RequiresPrivilege: true; only Base platform components may run as root")
    if not os.path.isfile(os.path.join(root, name, "deployment.template.json")):
        raise Invalid(f"{root}/{name}: deployment.template.json is missing")
    return {"dir": name, "name": svc, "description": v["DESCRIPTION"], "prefix": prefix,
            "components": comps, "custom": custom, "config": config,
            "path": os.path.join(root, name),
            "canary": f"{svc}-Canary", "prod": f"{svc}-Prod"}


def load_registry(root=None):
    root = services_root(root)
    names = sorted(d for d in os.listdir(root) if os.path.isfile(os.path.join(root, d, "service.conf")))
    if BASE not in names:
        raise Invalid(f"{root}: the {BASE}/ service (platform components) is missing")
    reg = {n: load_service(root, n) for n in names}
    seen_prefix, owner = {}, {}
    for s in reg.values():
        if s["prefix"]:
            for other, p in seen_prefix.items():
                if s["prefix"].startswith(p) or p.startswith(s["prefix"]):
                    raise Invalid(f"COMPONENT_PREFIX {s['prefix']} ({s['dir']}) overlaps {p} ({other})")
            seen_prefix[s["dir"]] = s["prefix"]
        for c in s["components"]:
            if c in owner:
                raise Invalid(f"component {c} belongs to both {owner[c]} and {s['dir']}")
            owner[c] = s["dir"]
    return reg


def resolve_service(reg, name):
    for s in reg.values():
        if name and name.lower() in (s["dir"], s["name"].lower()):
            return s
    raise Invalid(f"unknown service {name!r} (registered: {', '.join(sorted(reg))})")


def resolve_ring(reg, ring):
    m = RING.match(ring or "")
    if m:
        for s in reg.values():
            if s["name"] == m.group(1):
                return s, m.group(2)
    rings = " ".join(r for s in reg.values() for r in (s["canary"], s["prod"]))
    raise Invalid(f"invalid ring {ring!r}: expected <Service>-Canary or <Service>-Prod of a registered service ({rings})")


def registry_cmd(fn):
    """Wrap a subcommand: load the registry, turn validation errors into exit 2."""
    def run(a):
        try:
            fn(a, load_registry(a.services))
        except (Invalid, OSError) as e:
            fail(str(e))
    return run


def cmd_services(a, reg):
    for s in sorted(reg.values(), key=lambda s: (s["dir"] != BASE, s["dir"])):
        print(f"{s['dir']}\t{s['name']}\t{s['description']}")


def cmd_service_info(a, reg):
    s = resolve_service(reg, a.service)
    print(f"SERVICE={s['name']}\nSERVICE_DIR={s['dir']}\nCOMPONENT_PREFIX={s['prefix']}\n"
          f"CANARY_RING={s['canary']}\nPROD_RING={s['prod']}")
    for c in s["components"]:
        print(f"COMPONENT={c}")
    for c in s["custom"]:
        print(f"CUSTOM={c}")
    for var in sorted(s["config"]):
        print(f"CONFIG_VAR={var}")


def cmd_ring_info(a, reg):
    s, stage = resolve_ring(reg, a.ring)
    print(f"SERVICE={s['name']}\nSERVICE_DIR={s['dir']}\nSTAGE={stage}\n"
          f"CANARY_RING={s['canary']}\nPROD_RING={s['prod']}")


def cmd_rings(a, reg):
    for s in sorted(reg.values(), key=lambda s: (s["dir"] != BASE, s["dir"])):
        print(f"{s['canary']}\n{s['prod']}")


def cmd_component_service(a, reg):
    for s in reg.values():
        if a.component in s["components"]:
            print(s["dir"])
            return
    raise Invalid(f"unknown component {a.component!r}: not in any service's COMPONENTS")




# --------------------------------------------------------------------------- policies
def env_req(key, rx):
    val = os.environ.get(key, "")
    if not rx.match(val):
        fail(f"{key} is missing or malformed: {val!r}")
    return val



# AWS IoT rejects policy documents over 2048 characters (whitespace excluded; a hard
# limit that CreatePolicy enforces). Sids are therefore short and statements merged;
# cmd_render_policy enforces the limit so tests catch an overrun before AWS does.
IOT_POLICY_MAX = 2048


def thing_policy():
    r = env_req("AWS_REGION", REGION)
    acct = env_req("ACCOUNT_ID", ACCOUNT)
    alias = env_req("TES_ALIAS", IAM_NAME)
    t = "${iot:Connection.Thing.ThingName}"
    iot = f"arn:aws:iot:{r}:{acct}"
    return {"Version": "2012-10-17", "Statement": [
        {"Sid": "Connect", "Effect": "Allow", "Action": "iot:Connect",
         # The nucleus opens extra connections named <thing>#2, <thing>#3, ...
         "Resource": [f"{iot}:client/{t}", f"{iot}:client/{t}#*"],
         "Condition": {"Bool": {"iot:Connection.Thing.IsAttached": "true"}}},
        # One statement for the three actions: Publish/Receive apply only to topic ARNs and
        # Subscribe only to topicfilter ARNs, so effective permissions are unchanged.
        # greengrass*/health/json covers the greengrass/ and greengrassv2/ health topics.
        {"Sid": "Topics", "Effect": "Allow",
         "Action": ["iot:Publish", "iot:Receive", "iot:Subscribe"],
         "Resource": [f"{iot}:topic/$aws/things/{t}/greengrass*/health/json",
                      f"{iot}:topic/$aws/things/{t}/jobs/*",
                      f"{iot}:topic/$aws/things/{t}/shadow/*",
                      f"{iot}:topicfilter/$aws/things/{t}/jobs/*",
                      f"{iot}:topicfilter/$aws/things/{t}/shadow/*"]},
        # Secure tunneling (SSH patch transport): IoT Core pushes the destination
        # token for a tunnel opened to this thing on $aws/things/<thing>/tunnels/notify.
        # Receive and subscribe only: the device may not publish here.
        {"Sid": "Tunnel", "Effect": "Allow", "Action": ["iot:Receive", "iot:Subscribe"],
         "Resource": [f"{iot}:topic/$aws/things/{t}/tunnels/notify",
                      f"{iot}:topicfilter/$aws/things/{t}/tunnels/notify"]},
        {"Sid": "Alias", "Effect": "Allow", "Action": "iot:AssumeRoleWithCertificate",
         "Resource": f"{iot}:rolealias/{alias}"},
        {"Sid": "GGDevice", "Effect": "Allow",
         "Action": ["greengrass:GetDeploymentConfiguration", "greengrass:ListThingGroupsForCoreDevice"],
         "Resource": f"{iot}:thing/{t}"},
        {"Sid": "GGArtifacts", "Effect": "Allow",
         "Action": "greengrass:GetComponentVersionArtifact",
         # AWS-provided components may be authorized against the "aws" account ARN or
         # the caller's own account ARN; "*" covers both in one string (size limit).
         "Resource": [f"arn:aws:greengrass:{r}:{acct}:components:{COMPONENT_NAMESPACE}*",
                      f"arn:aws:greengrass:{r}:*:components:aws.greengrass.*"]},
        # ResolveComponentCandidates has no resource-level permissions
        {"Sid": "GGResolve", "Effect": "Allow",
         "Action": "greengrass:ResolveComponentCandidates", "Resource": "*"},
    ]}



def tes_trust():
    return {"Version": "2012-10-17", "Statement": [{
        "Effect": "Allow", "Principal": {"Service": "credentials.iot.amazonaws.com"},
        "Action": "sts:AssumeRole"}]}


def tes_policy():
    r = env_req("AWS_REGION", REGION)
    acct = env_req("ACCOUNT_ID", ACCOUNT)
    art = env_req("ART_BUCKET", BUCKET)
    thing = "${credentials-iot:ThingName}"
    lg = f"arn:aws:logs:{r}:{acct}:log-group:/aws/greengrass/*"
    return {"Version": "2012-10-17", "Statement": [
        {"Sid": "ReadFleetArtifacts", "Effect": "Allow", "Action": "s3:GetObject",
         "Resource": f"arn:aws:s3:::{art}/{COMPONENT_NAMESPACE}*"},
        {"Sid": "ArtifactBucketLocation", "Effect": "Allow", "Action": "s3:GetBucketLocation",
         "Resource": f"arn:aws:s3:::{art}"},
        {"Sid": "DenyArtifactWrites", "Effect": "Deny",
         "Action": ["s3:PutObject", "s3:PutObjectAcl", "s3:PutObjectTagging", "s3:DeleteObject",
                    "s3:DeleteObjectVersion", "s3:AbortMultipartUpload"],
         "Resource": f"arn:aws:s3:::{art}/*"},
        {"Sid": "GreengrassLogGroups", "Effect": "Allow",
         "Action": ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:DescribeLogStreams"],
         "Resource": lg},
        {"Sid": "GreengrassOwnLogStreams", "Effect": "Allow", "Action": "logs:PutLogEvents",
         # LogManager names streams /<yyyy>/<mm>/<dd>/thing/<thing>
         "Resource": f"{lg}:log-stream:/*/thing/{thing}",
         "Condition": {"Null": {"credentials-iot:ThingName": "false"}}},
    ]}



def deny_insecure(bucket):
    return {"Sid": "DenyInsecureTransport", "Effect": "Deny", "Principal": "*", "Action": "s3:*",
            "Resource": [f"arn:aws:s3:::{bucket}", f"arn:aws:s3:::{bucket}/*"],
            "Condition": {"Bool": {"aws:SecureTransport": "false"}}}


def art_bucket_policy():
    art = env_req("ART_BUCKET", BUCKET)
    acct = env_req("ACCOUNT_ID", ACCOUNT)
    tes_role = env_req("TES_ROLE", IAM_NAME)
    return {"Version": "2012-10-17", "Statement": [
        deny_insecure(art),
        {"Sid": "DenyDeviceWrites", "Effect": "Deny", "Principal": "*",
         "Action": ["s3:PutObject", "s3:DeleteObject", "s3:DeleteObjectVersion", "s3:PutObjectAcl"],
         "Resource": f"arn:aws:s3:::{art}/*",
         "Condition": {"ArnLike": {"aws:PrincipalArn": f"arn:aws:iam::{acct}:role/{tes_role}"}}},
    ]}




POLICY_KINDS.update({"thing": lambda a: thing_policy(), "tes": lambda a: tes_policy(),
                     "tes-trust": lambda a: tes_trust(), "art-bucket": lambda a: art_bucket_policy()})


def cmd_render_policy(a):
    doc = POLICY_KINDS[a.kind](a)
    if a.kind == "thing":
        size = len(re.sub(r"\s", "", json.dumps(doc)))
        if size > IOT_POLICY_MAX:
            fail(f"IoT policy is {size} characters without whitespace; AWS allows {IOT_POLICY_MAX}")
    if not a.kind.endswith("trust") and "trust-" not in a.kind:
        problems = lint_policy(doc, WILDCARD_OK_BY_KIND.get(a.kind, frozenset()))
        if problems:
            fail("; ".join(problems))
    write_json(doc, a.out)


def as_list(x):
    return x if isinstance(x, list) else [x]





def lint_policy(doc, extra_ok=frozenset()):
    problems = []
    for s in doc.get("Statement", []):
        if s.get("Effect") != "Allow":
            continue
        actions = as_list(s.get("Action", []))
        for act in actions:
            if act == "*" or act.endswith(":*"):
                problems.append(f"{s.get('Sid', '?')}: wildcard action {act}")
        for res in as_list(s.get("Resource", [])):
            if res == "*" and not set(actions) <= (WILDCARD_RESOURCE_OK | set(extra_ok)):
                problems.append(f"{s.get('Sid', '?')}: Resource '*' for {actions}")
            if re.search(r":(logs|s3|iot):\*:\*:\*|arn:aws:logs:\*", res):
                problems.append(f"{s.get('Sid', '?')}: account-wide resource {res}")
    return problems


def cmd_check_policy(a):
    extra = set()
    for flag, actions in CHECK_POLICY_FLAGS.items():
        if getattr(a, flag.lstrip("-").replace("-", "_")):
            extra |= set(actions)
    with open(a.file, encoding="utf-8") as fh:
        problems = lint_policy(json.load(fh), extra)
    if problems:
        fail("; ".join(problems))
    print("ok")



# --------------------------------------------------------------------------- misc
def cmd_json_equal(a):
    with open(a.a, encoding="utf-8") as fa, open(a.b, encoding="utf-8") as fb:
        sys.exit(0 if json.load(fa) == json.load(fb) else 1)


def write_json(doc, out):
    text = json.dumps(doc, indent=2) + "\n"
    if out:
        with open(out, "w", encoding="utf-8") as fh:
            fh.write(text)
    else:
        sys.stdout.write(text)



def main(extend=None):
    """Run the CLI. `extend(sub, reg_parser)` lets a role add subcommands."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)

    def reg_parser(name, fn):
        s = sub.add_parser(name); s.add_argument("--services"); s.set_defaults(fn=registry_cmd(fn))
        return s
    reg_parser("services", cmd_services)
    reg_parser("service-info", cmd_service_info).add_argument("service")
    reg_parser("ring-info", cmd_ring_info).add_argument("ring")
    reg_parser("rings", cmd_rings)
    reg_parser("component-service", cmd_component_service).add_argument("component")
    s = sub.add_parser("render-policy")
    s.add_argument("kind", choices=sorted(POLICY_KINDS))
    for flag in POLICY_ARGS:
        s.add_argument(flag)
    s.add_argument("--out")
    s.set_defaults(fn=cmd_render_policy)
    s = sub.add_parser("check-policy"); s.add_argument("file")
    for flag in CHECK_POLICY_FLAGS:
        s.add_argument(flag, action="store_true")
    s.set_defaults(fn=cmd_check_policy)
    s = sub.add_parser("json-equal"); s.add_argument("a"); s.add_argument("b"); s.set_defaults(fn=cmd_json_equal)
    if extend:
        extend(sub, reg_parser)
    a = p.parse_args()
    a.fn(a)
