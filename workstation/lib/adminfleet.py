#!/usr/bin/env python3
"""IoT fleet helper, administrator workstation: the policies only an administrator
applies. Adds to shared/lib/fleetlib.py (read its docstring for the registry,
render-policy and check-policy basics):

  render-policy KIND [--out O]   KIND: station[-trust-ec2|-trust-rolesanywhere] |
                                 access-readonly | access-breakglass | access-iotadmin |
                                 trail-bucket --bucket B --trail T [--org-id O] |
                                 alert-topic --topic ARN | fleet-scp
  render-alert KIND [--out O]    EventBridge pattern: identity-center | elevated-session |
                                 organization | root
  check-policy --station FILE    lint the station role's policy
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
    thing groups (workstation Step 3.6 does), so the suffix wildcards add no reach."""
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



# --------------------------------------------------------------------------- people (Identity Center)
# The account administrator pastes these into the inline policies of three permission
# sets (docs/FIRST-TIME-SETUP.md, Part 2): operators look (read-only), the IoT
# administrator sets up IoT and verifies the console work, and a small break-glass group
# can only STOP things while the station is down. None can deploy, issue certificates,
# open tunnels, or change IAM.
# The console names an EC2 role's instance profile after the role.
STATION_PROFILE = "IoTFleetStationRole"


def access_readonly_policy():
    r = env_req("AWS_REGION", REGION)
    acct = env_req("ACCOUNT_ID", ACCOUNT)
    pol = env_req("DEVICE_POLICY", IAM_NAME)
    iot = f"arn:aws:iot:{r}:{acct}"
    gg = f"arn:aws:greengrass:{r}:{acct}"
    things = f"{iot}:thing/edge-*"
    rings = ring_arns(iot)
    fleet_logs = f"arn:aws:logs:{r}:{acct}:log-group:/aws/greengrass/*"
    return {"Version": "2012-10-17", "Statement": [
        {"Sid": "ViewFleetThings", "Effect": "Allow",
         "Action": ["iot:DescribeThing", "iot:ListThingPrincipals", "iot:ListThingGroupsForThing"],
         "Resource": things},
        {"Sid": "ViewRings", "Effect": "Allow",
         "Action": ["iot:DescribeThingGroup", "iot:ListThingsInThingGroup"], "Resource": rings},
        {"Sid": "ViewCertificates", "Effect": "Allow",
         "Action": ["iot:DescribeCertificate", "iot:ListPrincipalThings", "iot:ListAttachedPolicies"],
         "Resource": f"{iot}:cert/*"},
        {"Sid": "ViewDevicePolicy", "Effect": "Allow", "Action": ["iot:GetPolicy", "iot:ListPolicyVersions"],
         "Resource": f"{iot}:policy/{pol}"},
        {"Sid": "ViewTunnels", "Effect": "Allow", "Action": "iot:DescribeTunnel", "Resource": f"{iot}:tunnel/*"},
        {"Sid": "ViewDeviceJobs", "Effect": "Allow",
         "Action": ["iot:DescribeJob", "iot:DescribeJobExecution", "iot:ListJobExecutionsForThing",
                    "iot:ListJobExecutionsForJob"],
         "Resource": [things, f"{iot}:job/*"]},
        {"Sid": "ViewCoreDevices", "Effect": "Allow",
         "Action": ["greengrass:GetCoreDevice", "greengrass:ListEffectiveDeployments",
                    "greengrass:ListInstalledComponents"],
         "Resource": f"{gg}:coreDevices:edge-*"},
        {"Sid": "ViewDeployments", "Effect": "Allow", "Action": "greengrass:GetDeployment",
         "Resource": f"{gg}:deployments:*"},
        {"Sid": "ViewComponents", "Effect": "Allow",
         "Action": ["greengrass:DescribeComponent", "greengrass:ListComponentVersions"],
         "Resource": [f"{gg}:components:{COMPONENT_NAMESPACE}*", f"{gg}:components:aws.greengrass.*",
                      f"arn:aws:greengrass:{r}:aws:components:aws.greengrass.*"]},
        {"Sid": "FindLogGroups", "Effect": "Allow", "Action": "logs:DescribeLogGroups",
         "Resource": f"arn:aws:logs:{r}:{acct}:log-group:*"},
        {"Sid": "ReadFleetLogs", "Effect": "Allow",
         "Action": ["logs:DescribeLogStreams", "logs:GetLogEvents", "logs:FilterLogEvents",
                    "logs:StartLiveTail", "logs:StartQuery"],
         "Resource": fleet_logs},
        {"Sid": "ListWithoutResourceScope", "Effect": "Allow",
         "Action": sorted(ACCESS_READONLY_WILDCARD_OK), "Resource": "*"},
    ]}


def access_iotadmin_policy():
    """The AWS IoT administrator's permission set: the read-only views, plus the
    fleet's IoT-side setup (device policy, role alias, rings) and read access to what
    the account administrator built in the console, so the verifier can compare it.
    No IAM changes, no Organizations, no Identity Center. Lifecycle work (certificates,
    deployments, jobs, tunnels) is denied to everyone but the station role by the SCP, so
    it goes through iotctl; nothing here grants it."""
    r = env_req("AWS_REGION", REGION)
    acct = env_req("ACCOUNT_ID", ACCOUNT)
    pol = env_req("DEVICE_POLICY", IAM_NAME)
    alias = env_req("TES_ALIAS", IAM_NAME)
    tes_role = env_req("TES_ROLE", IAM_NAME)
    art = env_req("ART_BUCKET", BUCKET)
    iot = f"arn:aws:iot:{r}:{acct}"
    iam = f"arn:aws:iam::{acct}"
    doc = access_readonly_policy()
    doc["Statement"] += [
        {"Sid": "DevicePolicy", "Effect": "Allow",
         "Action": ["iot:CreatePolicy", "iot:CreatePolicyVersion", "iot:DeletePolicyVersion",
                    "iot:SetDefaultPolicyVersion", "iot:GetPolicyVersion"],
         "Resource": f"{iot}:policy/{pol}"},
        {"Sid": "RoleAlias", "Effect": "Allow",
         "Action": ["iot:CreateRoleAlias", "iot:DescribeRoleAlias"],
         "Resource": f"{iot}:rolealias/{alias}"},
        {"Sid": "PassDeviceRoleToIoT", "Effect": "Allow", "Action": "iam:PassRole",
         "Resource": f"{iam}:role/{tes_role}",
         "Condition": {"StringEquals": {"iam:PassedToService": "credentials.iot.amazonaws.com"}}},
        {"Sid": "CreateRings", "Effect": "Allow",
         "Action": ["iot:CreateThingGroup", "iot:TagResource"], "Resource": ring_arns(iot)},
        {"Sid": "VerifyIamRoles", "Effect": "Allow",
         "Action": ["iam:GetRole", "iam:GetRolePolicy", "iam:ListRolePolicies"],
         "Resource": [f"{iam}:role/{tes_role}", f"{iam}:role/IoTFleetStationRole"]},
        {"Sid": "VerifyInstanceProfile", "Effect": "Allow", "Action": "iam:GetInstanceProfile",
         "Resource": f"{iam}:instance-profile/{STATION_PROFILE}"},
        {"Sid": "VerifyArtifactBucket", "Effect": "Allow",
         "Action": ["s3:GetBucketPolicy", "s3:GetBucketPublicAccessBlock", "s3:GetEncryptionConfiguration",
                    "s3:GetBucketVersioning", "s3:ListBucket"],
         "Resource": f"arn:aws:s3:::{art}"},
        {"Sid": "ReadArtifacts", "Effect": "Allow", "Action": ["s3:GetObject", "s3:GetObjectVersion"],
         "Resource": f"arn:aws:s3:::{art}/*"},
        {"Sid": "VerifyRolesAnywhere", "Effect": "Allow",
         "Action": ["rolesanywhere:GetTrustAnchor", "rolesanywhere:GetProfile"],
         "Resource": [f"arn:aws:rolesanywhere:{r}:{acct}:trust-anchor/*", f"arn:aws:rolesanywhere:{r}:{acct}:profile/*"]},
        {"Sid": "VerifyAlerts", "Effect": "Allow", "Action": "events:DescribeRule",
         "Resource": f"arn:aws:events:{r}:{acct}:rule/iot-fleet-access-*"},
        {"Sid": "VerifyAlertTopic", "Effect": "Allow",
         "Action": ["sns:GetTopicAttributes", "sns:ListSubscriptionsByTopic"],
         "Resource": f"arn:aws:sns:{r}:{acct}:iot-fleet-access-alerts"},
        {"Sid": "VerifyWithoutResourceScope", "Effect": "Allow",
         "Action": sorted(ACCESS_IOTADMIN_WILDCARD_OK - ACCESS_READONLY_WILDCARD_OK), "Resource": "*"},
    ]
    return doc


def access_breakglass_policy():
    r = env_req("AWS_REGION", REGION)
    acct = env_req("ACCOUNT_ID", ACCOUNT)
    iot = f"arn:aws:iot:{r}:{acct}"
    gg = f"arn:aws:greengrass:{r}:{acct}"
    things = f"{iot}:thing/edge-*"
    rings = ring_arns(iot)
    return {"Version": "2012-10-17", "Statement": [
        # UpdateCertificate can't be limited to INACTIVE/REVOKED by IAM; it can also
        # reactivate an INACTIVE certificate. Every use alerts (Step 2.14).
        {"Sid": "DeactivateOrRevokeCertificates", "Effect": "Allow",
         "Action": ["iot:UpdateCertificate", "iot:DescribeCertificate", "iot:ListPrincipalThings"],
         "Resource": f"{iot}:cert/*"},
        {"Sid": "FindFleetCertificates", "Effect": "Allow",
         "Action": ["iot:ListThingPrincipals", "iot:ListThingsInThingGroup"], "Resource": rings + [things]},
        {"Sid": "CancelRingDeployments", "Effect": "Allow",
         "Action": ["greengrass:CancelDeployment", "greengrass:GetDeployment"],
         "Resource": rings + [f"{gg}:deployments:*"]},
        {"Sid": "CancelDeploymentJobs", "Effect": "Allow", "Action": ["iot:CancelJob", "iot:DescribeJob"],
         "Resource": rings + [f"{iot}:job/*"]},
        {"Sid": "CloseTunnels", "Effect": "Allow", "Action": ["iot:CloseTunnel", "iot:DescribeTunnel"],
         "Resource": f"{iot}:tunnel/*"},
        {"Sid": "DisableStationRolesAnywhere", "Effect": "Allow",
         "Action": ["rolesanywhere:DisableTrustAnchor", "rolesanywhere:DisableProfile",
                    "rolesanywhere:GetTrustAnchor", "rolesanywhere:GetProfile"],
         "Resource": [f"arn:aws:rolesanywhere:{r}:{acct}:trust-anchor/*",
                      f"arn:aws:rolesanywhere:{r}:{acct}:profile/*"]},
        {"Sid": "DetachStationInstanceProfile", "Effect": "Allow",
         "Action": "ec2:DisassociateIamInstanceProfile", "Resource": f"arn:aws:ec2:{r}:{acct}:instance/*",
         "Condition": {"ArnEquals": {"ec2:InstanceProfile": f"arn:aws:iam::{acct}:instance-profile/{STATION_PROFILE}"}}},
        {"Sid": "ListWithoutResourceScope", "Effect": "Allow",
         "Action": sorted(ACCESS_BREAKGLASS_WILDCARD_OK), "Resource": "*"},
    ]}


def trail_bucket_policy(bucket, trail, org_id=None):
    """Bucket policy for a CloudTrail trail in ACCOUNT_ID. With org_id: an
    organization trail, which also writes under AWSLogs/<org id>/."""
    r = env_req("AWS_REGION", REGION)
    acct = env_req("ACCOUNT_ID", ACCOUNT)
    if org_id is not None and not re.match(r"^o-[a-z0-9]{10,32}$", org_id):
        fail(f"invalid organization id {org_id!r}")
    src = {"StringEquals": {"aws:SourceArn": f"arn:aws:cloudtrail:{r}:{acct}:trail/{trail}"}}
    prefixes = [f"arn:aws:s3:::{bucket}/AWSLogs/{acct}/*"]
    if org_id:
        prefixes.append(f"arn:aws:s3:::{bucket}/AWSLogs/{org_id}/*")
    return {"Version": "2012-10-17", "Statement": [
        deny_insecure(bucket),
        {"Sid": "CloudTrailAclCheck", "Effect": "Allow", "Principal": {"Service": "cloudtrail.amazonaws.com"},
         "Action": "s3:GetBucketAcl", "Resource": f"arn:aws:s3:::{bucket}", "Condition": src},
        {"Sid": "CloudTrailWrite", "Effect": "Allow", "Principal": {"Service": "cloudtrail.amazonaws.com"},
         "Action": "s3:PutObject", "Resource": prefixes if org_id else prefixes[0],
         "Condition": {"StringEquals": {"s3:x-amz-acl": "bucket-owner-full-control",
                                        "aws:SourceArn": src["StringEquals"]["aws:SourceArn"]}}},
    ]}


def alert_topic_policy(topic):
    acct = env_req("ACCOUNT_ID", ACCOUNT)
    m = re.match(r"^arn:aws[a-z-]*:sns:([a-z0-9-]+):([0-9]{12}):iot-fleet-access-alerts$", topic or "")
    if not m or m.group(2) != acct:
        fail("alert-topic needs --topic <arn of iot-fleet-access-alerts in this account>")
    return {"Version": "2012-10-17", "Statement": [
        {"Sid": "AccountOwner", "Effect": "Allow", "Principal": {"AWS": f"arn:aws:iam::{acct}:root"},
         "Action": ["sns:GetTopicAttributes", "sns:SetTopicAttributes", "sns:Subscribe",
                    "sns:ListSubscriptionsByTopic", "sns:Publish", "sns:DeleteTopic"], "Resource": topic},
        {"Sid": "FleetAccessAlertRules", "Effect": "Allow", "Principal": {"Service": "events.amazonaws.com"},
         "Action": "sns:Publish", "Resource": topic,
         "Condition": {"ArnLike": {"aws:SourceArn": f"arn:aws:events:{m.group(1)}:{acct}:rule/iot-fleet-access-*"}}},
    ]}


# Service control policy for the fleet MEMBER account (attached by the account administrator in the console). SCPs
# don't apply to an Organization's management account, which is why the fleet
# lives in a member account. Two rules:
#   1. only the station role may START anything on the Pis: deployments,
#      component versions, jobs, tunnels, certificates, policy and ring changes.
#      Break-glass actions (cancel, deactivate, close, disable) stay possible.
#   2. only an AdministratorAccess session (the account administrator) may change the
#      fleet account's access alerts. The trail is the organization trail, which a member
#      account can't touch.
# Every path to running code on a Pi, giving a device a working certificate, or
# entering a tunnel. The station's own policy uses only the first eight; the
# rest (other ways to create certificates, attach policies or provision
# things, and taking over an open tunnel) nobody needs.
SCP_STATION_ONLY = ["greengrass:CreateDeployment", "greengrass:CreateComponentVersion", "iot:CreateJob",
                    "iot:OpenTunnel", "iot:CreateCertificateFromCsr", "iot:AttachPolicy",
                    "iot:AttachThingPrincipal", "iot:AddThingToThingGroup",
                    "iot:AttachPrincipalPolicy", "iot:CreateKeysAndCertificate", "iot:RegisterCertificate",
                    "iot:RegisterCertificateWithoutCA", "iot:RegisterThing", "iot:StartThingRegistrationTask",
                    "iot:CreateProvisioningTemplate", "iot:RotateTunnelAccessToken"]


def fleet_scp():
    acct = env_req("ACCOUNT_ID", ACCOUNT)
    station = f"arn:aws:iam::{acct}:role/IoTFleetStationRole"
    admin = f"arn:aws:iam::{acct}:role/aws-reserved/sso.amazonaws.com/*AWSReservedSSO_AdministratorAccess_*"
    return {"Version": "2012-10-17", "Statement": [
        {"Sid": "OnlyTheStationStartsThingsOnPis", "Effect": "Deny", "Action": SCP_STATION_ONLY,
         "Resource": "*", "Condition": {"ArnNotLike": {"aws:PrincipalArn": station}}},
        {"Sid": "OnlyAdministratorsChangeFleetAudit", "Effect": "Deny",
         "Action": ["events:DeleteRule", "events:DisableRule",
                    "events:PutRule", "events:PutTargets", "events:RemoveTargets",
                    "sns:DeleteTopic", "sns:SetTopicAttributes", "sns:Unsubscribe"],
         "Resource": [f"arn:aws:events:*:{acct}:rule/iot-fleet-access-*",
                      f"arn:aws:sns:*:{acct}:iot-fleet-access-alerts"],
         "Condition": {"ArnNotLike": {"aws:PrincipalArn": admin}}},
        {"Sid": "StayInTheOrganization", "Effect": "Deny", "Action": "organizations:LeaveOrganization",
         "Resource": "*"},
    ]}


# EventBridge patterns for the access alerts (CloudTrail management events).
# Sessions that alert (elevated-session): the fleet's administrator set,
# break-glass, and the management account's own administrator set.
ADMIN_SETS = ["AdministratorAccess", "IoTFleetBreakGlass", "IoTFleetOrgAdministrator"]


def alert_pattern(kind):
    acct = env_req("ACCOUNT_ID", ACCOUNT)
    api = "AWS API Call via CloudTrail"
    if kind == "identity-center":
        return {"detail-type": [api], "detail": {
            "eventSource": ["sso.amazonaws.com", "identitystore.amazonaws.com"],
            "eventName": ["CreateAccountAssignment", "DeleteAccountAssignment",
                          "CreatePermissionSet", "UpdatePermissionSet", "DeletePermissionSet",
                          "PutInlinePolicyToPermissionSet", "DeleteInlinePolicyFromPermissionSet",
                          "AttachManagedPolicyToPermissionSet", "DetachManagedPolicyFromPermissionSet",
                          "AttachCustomerManagedPolicyReferenceToPermissionSet",
                          "PutPermissionsBoundaryToPermissionSet",
                          "CreateGroupMembership", "DeleteGroupMembership"]}}
    if kind == "elevated-session":
        return {"detail-type": [api], "detail": {
            "eventSource": ["sts.amazonaws.com"], "eventName": ["AssumeRoleWithSAML"],
            "requestParameters": {"roleArn": [
                {"wildcard": f"arn:aws:iam::{acct}:role/aws-reserved/sso.amazonaws.com/*AWSReservedSSO_{s}_*"}
                for s in ADMIN_SETS]}}}
    if kind == "organization":
        return {"detail-type": [api], "detail": {
            "eventSource": ["organizations.amazonaws.com"],
            "eventName": ["CreatePolicy", "UpdatePolicy", "DeletePolicy", "AttachPolicy", "DetachPolicy",
                          "EnablePolicyType", "DisablePolicyType", "RegisterDelegatedAdministrator",
                          "DeregisterDelegatedAdministrator", "MoveAccount",
                          "RemoveAccountFromOrganization", "LeaveOrganization"]}}
    if kind == "root":
        return {"detail-type": [api, "AWS Console Sign In via CloudTrail"],
                "detail": {"userIdentity": {"type": ["Root"]}}}
    fail(f"unknown alert {kind}")


def cmd_render_alert(a):
    write_json(alert_pattern(a.kind), a.out)



# Station role: AWS actions with no resource-level permissions
STATION_WILDCARD_OK = {
    "iot:CreateCertificateFromCsr", "iot:DescribeEndpoint", "iot:ListThings",
    "greengrass:ListCoreDevices", "greengrass:ListComponents", "greengrass:ListDeployments",
    "iot:ListTunnels", "iot:ListThingGroups",
}
# Permission sets for people: list/query actions with no resource-level permissions
ACCESS_READONLY_WILDCARD_OK = {
    "iot:ListThings", "iot:ListThingGroups", "iot:ListCertificates", "iot:ListTunnels", "iot:ListPolicies",
    "greengrass:ListCoreDevices", "greengrass:ListDeployments", "greengrass:ListComponents",
    "logs:GetQueryResults", "logs:StopQuery", "logs:DescribeQueries",
    "cloudtrail:LookupEvents",
}
ACCESS_IOTADMIN_WILDCARD_OK = ACCESS_READONLY_WILDCARD_OK | {
    "iot:ListRoleAliases", "rolesanywhere:ListTrustAnchors", "rolesanywhere:ListProfiles",
    "cloudtrail:DescribeTrails", "cloudtrail:GetTrailStatus",
}
ACCESS_BREAKGLASS_WILDCARD_OK = {
    "iot:ListThings", "iot:ListCertificates", "iot:ListTunnels", "greengrass:ListDeployments",
    "rolesanywhere:ListTrustAnchors", "rolesanywhere:ListProfiles", "ec2:DescribeIamInstanceProfileAssociations",
}

fleetlib.WILDCARD_OK_BY_KIND.update({"station": STATION_WILDCARD_OK, "access-readonly": ACCESS_READONLY_WILDCARD_OK,
                                     "access-breakglass": ACCESS_BREAKGLASS_WILDCARD_OK,
                                     "access-iotadmin": ACCESS_IOTADMIN_WILDCARD_OK})
fleetlib.CHECK_POLICY_FLAGS["--station"] = STATION_WILDCARD_OK
fleetlib.POLICY_ARGS += ["--trust-anchor-arn", "--bucket", "--trail", "--topic", "--org-id"]
fleetlib.POLICY_KINDS.update({
    "station": lambda a: station_policy(),
    "station-trust-ec2": lambda a: station_trust("ec2"),
    "station-trust-rolesanywhere": lambda a: station_trust("rolesanywhere", a.trust_anchor_arn or ""),
    "access-readonly": lambda a: access_readonly_policy(), "access-breakglass": lambda a: access_breakglass_policy(),
    "access-iotadmin": lambda a: access_iotadmin_policy(),
    "alert-topic": lambda a: alert_topic_policy(a.topic), "fleet-scp": lambda a: fleet_scp(),
    "trail-bucket": lambda a: trail_bucket_policy(a.bucket or fail("trail-bucket needs --bucket"),
                                                  a.trail or fail("trail-bucket needs --trail"), a.org_id)})


def extend(sub, reg_parser):
    s = sub.add_parser("render-alert"); s.add_argument("kind", choices=["identity-center", "elevated-session", "organization", "root"])
    s.add_argument("--out"); s.set_defaults(fn=cmd_render_alert)


if __name__ == "__main__":
    fleetlib.main(extend)
