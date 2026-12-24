#!/usr/bin/env python3
"""IoT fleet helper, administrator workstation: the policies only the administrator
applies (simple lab: one AWS account, one person). Adds to shared/lib/fleetlib.py
(read its docstring for the registry, render-policy and check-policy basics):

  render-policy KIND [--out O]   KIND: station | station-trust-ec2 |
                                 station-trust-rolesanywhere --trust-anchor-arn ARN
  check-policy --station FILE    lint the station role's policy
Nothing here calls AWS.
"""
import os
import re
import sys

# The role-neutral code lives in shared/. Found relative to this file only (never
# from the environment), as an installed copy or in the checkout.
_HERE = os.path.dirname(os.path.abspath(__file__))
for _d in (os.path.join(_HERE, "..", "..", "shared", "lib"),):
    if os.path.isfile(os.path.join(_d, "fleetlib.py")):
        sys.path.insert(0, _d)
        break
else:
    sys.exit("ERROR: shared/lib/fleetlib.py not found")
import fleetlib  # noqa: E402
from fleetlib import *  # noqa: E402,F401,F403

fleetlib.SERVICES_CANDIDATES[:] = [os.path.join(_HERE, "..", "..", "mgt-station", "services")]

def ring_arns(iot):
    """Every ring: <Service>-Canary / <Service>-Prod. The station role cannot create
    thing groups (workstation Step 2.8 does), so the suffix wildcards add no reach."""
    return [f"{iot}:thinggroup/*-Canary", f"{iot}:thinggroup/*-Prod"]



def station_policy():
    """Least privilege for the station's iot-fleet role: enroll/rotate/retire
    fleet things, deploy to the rings, publish fleet components, open SSH
    tunnels to fleet things only. No IAM, no policy authoring."""
    r = env_req("AWS_REGION", REGION)
    acct = env_req("ACCOUNT_ID", ACCOUNT)
    art = env_req("ART_BUCKET", BUCKET)
    pol = env_req("DEVICE_POLICY", IAM_NAME)
    iot = f"arn:aws:iot:{r}:{acct}"
    gg = f"arn:aws:greengrass:{r}:{acct}"
    things = f"{iot}:thing/edge-*"
    rings = ring_arns(iot)
    return {"Version": "2012-10-17", "Statement": [
        {"Sid": "FleetThings", "Effect": "Allow",
         "Action": ["iot:CreateThing", "iot:DescribeThing", "iot:UpdateThing", "iot:DeleteThing",
                    "iot:ListThingPrincipals", "iot:ListThingGroupsForThing",
                    "iot:AttachThingPrincipal", "iot:DetachThingPrincipal"],
         "Resource": things},
        {"Sid": "RingMembership", "Effect": "Allow",
         "Action": ["iot:AddThingToThingGroup", "iot:RemoveThingFromThingGroup",
                    "iot:ListThingsInThingGroup", "iot:DescribeThingGroup"],
         "Resource": rings + [things]},
        {"Sid": "IssueCertificatesFromDeviceCSRs", "Effect": "Allow",
         "Action": ["iot:CreateCertificateFromCsr", "iot:DescribeEndpoint"], "Resource": "*"},
        {"Sid": "ManageCertificates", "Effect": "Allow",
         "Action": ["iot:DescribeCertificate", "iot:UpdateCertificate", "iot:ListPrincipalThings",
                    "iot:ListAttachedPolicies"],
         "Resource": f"{iot}:cert/*"},
        {"Sid": "AttachOnlyTheDevicePolicy", "Effect": "Allow",
         "Action": ["iot:AttachPolicy", "iot:DetachPolicy", "iot:ListTargetsForPolicy"],
         "Resource": [f"{iot}:policy/{pol}", f"{iot}:cert/*"]},
        {"Sid": "OpenSSHTunnelsToFleetThings", "Effect": "Allow", "Action": "iot:OpenTunnel",
         "Resource": [f"{iot}:tunnel/*", things],
         "Condition": {"ForAllValues:StringEquals": {"iot:TunnelDestinationService": ["SSH"]}}},
        {"Sid": "TagFleetTunnels", "Effect": "Allow", "Action": "iot:TagResource",
         "Resource": f"{iot}:tunnel/*",
         "Condition": {"StringEquals": {"aws:RequestTag/fleet": "iot-fleet"}}},
        {"Sid": "ManageFleetTunnels", "Effect": "Allow",
         "Action": ["iot:CloseTunnel", "iot:DescribeTunnel"], "Resource": f"{iot}:tunnel/*",
         "Condition": {"StringEquals": {"aws:ResourceTag/fleet": "iot-fleet"}}},
        {"Sid": "ListWithoutResourceScope", "Effect": "Allow",
         "Action": ["iot:ListTunnels", "greengrass:ListCoreDevices", "greengrass:ListComponents",
                    "greengrass:ListDeployments"], "Resource": "*"},
        {"Sid": "RingDeployments", "Effect": "Allow",
         "Action": ["greengrass:CreateDeployment", "greengrass:CancelDeployment", "greengrass:GetDeployment"],
         "Resource": rings + [f"{gg}:deployments:*"]},
        # Greengrass deployments are IoT jobs; the station's own jobs (iotfleet-*)
        # carry one-off device actions (iotctl device, iotctl rotate).
        {"Sid": "DeploymentJobs", "Effect": "Allow",
         "Action": ["iot:CreateJob", "iot:DescribeJob", "iot:UpdateJob", "iot:CancelJob",
                    "iot:DescribeJobExecution", "iot:CancelJobExecution",
                    "iot:ListJobExecutionsForThing", "iot:ListJobExecutionsForJob",
                    "iot:DescribeThingGroup", "iot:GetThingShadow", "iot:UpdateThingShadow",
                    "iot:DeleteThingShadow"],
         "Resource": rings + [things, f"{iot}:job/*"]},
        {"Sid": "FleetCoreDevices", "Effect": "Allow",
         "Action": ["greengrass:GetCoreDevice", "greengrass:DeleteCoreDevice",
                    "greengrass:ListEffectiveDeployments", "greengrass:ListInstalledComponents"],
         "Resource": f"{gg}:coreDevices:edge-*"},
        {"Sid": "PublishFleetComponents", "Effect": "Allow",
         "Action": ["greengrass:CreateComponentVersion", "greengrass:DescribeComponent",
                    "greengrass:ListComponentVersions"],
         "Resource": f"{gg}:components:{COMPONENT_NAMESPACE}*"},
        # Read-only on AWS-provided components. IAM evaluates these against the
        # caller's account ARN (arn:...:<account>:components:aws.greengrass.X).
        {"Sid": "ReadAwsComponents", "Effect": "Allow",
         "Action": ["greengrass:DescribeComponent", "greengrass:ListComponentVersions"],
         "Resource": [f"{gg}:components:aws.greengrass.*", f"arn:aws:greengrass:{r}:aws:components:aws.greengrass.*"]},
        {"Sid": "PublishArtifacts", "Effect": "Allow", "Action": ["s3:PutObject", "s3:GetObject"],
         "Resource": f"arn:aws:s3:::{art}/{COMPONENT_NAMESPACE}*"},
        # Without ListBucket, S3 answers HeadObject on a not-yet-uploaded artifact with
        # 403 instead of 404, and publish cannot tell "missing" from "forbidden".
        # No s3:prefix condition: HeadObject carries no prefix, so one would never match.
        {"Sid": "ListArtifacts", "Effect": "Allow", "Action": "s3:ListBucket",
         "Resource": f"arn:aws:s3:::{art}"},
        {"Sid": "ReadFleetLogs", "Effect": "Allow", "Action": ["logs:FilterLogEvents", "logs:StartLiveTail",
         "logs:DescribeLogStreams"], "Resource": f"arn:aws:logs:{r}:{acct}:log-group:/aws/greengrass/*"},
    ]}


def station_trust(mode, anchor=""):
    if mode == "ec2":
        return {"Version": "2012-10-17", "Statement": [{"Effect": "Allow",
                "Principal": {"Service": "ec2.amazonaws.com"}, "Action": "sts:AssumeRole"}]}
    if not re.match(r"^arn:aws[a-z-]*:rolesanywhere:[a-z0-9-]+:[0-9]{12}:trust-anchor/[0-9a-f-]{36}$", anchor):
        fail("rolesanywhere trust needs --trust-anchor-arn")
    return {"Version": "2012-10-17", "Statement": [{"Effect": "Allow",
            "Principal": {"Service": "rolesanywhere.amazonaws.com"},
            "Action": ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"],
            "Condition": {"ArnEquals": {"aws:SourceArn": anchor}}}]}


# Station role: AWS actions with no resource-level permissions
STATION_WILDCARD_OK = {
    "iot:CreateCertificateFromCsr", "iot:DescribeEndpoint", "iot:ListThings",
    "greengrass:ListCoreDevices", "greengrass:ListComponents", "greengrass:ListDeployments",
    "iot:ListTunnels", "iot:ListThingGroups",
}
fleetlib.WILDCARD_OK_BY_KIND.update({"station": STATION_WILDCARD_OK})
fleetlib.CHECK_POLICY_FLAGS["--station"] = STATION_WILDCARD_OK
fleetlib.POLICY_ARGS += ["--trust-anchor-arn"]
fleetlib.POLICY_KINDS.update({
    "station": lambda a: station_policy(),
    "station-trust-ec2": lambda a: station_trust("ec2"),
    "station-trust-rolesanywhere": lambda a: station_trust("rolesanywhere", a.trust_anchor_arn or ""),
})


if __name__ == "__main__":
    fleetlib.main()
