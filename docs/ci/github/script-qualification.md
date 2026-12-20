# qualification.yml

<!-- workflow-source-sha256: 182062555F0B28EF1141652973D7666E12675F658E43F9BF8FAE3800017A9F8E -->

## Purpose

Explicit full Git capability qualification on a separately provisioned self-hosted runner.

Native orchestration and test/smoke steps select checksum-pinned GA PowerShell through the local setup-powershell action. Linux guest images retain their own reviewed lock (7.7.1; Alpine ARM64 built from source). The setup changes only the job PATH; it does not install a machine-wide host or enable optional Preview.

## Triggers

Manual workflow_dispatch only; no develop or publication dependency.

## Execution and limits

This manual path declares a separately provisioned self-hosted Linux/Podman/KVM runner. Its full capability runner remains deliberately unimplemented and fails closed; it cannot currently establish exhaustive Git qualification. It is independent of the hosted production matrix with optional Preview and has no release/develop dependency. See [execution boundaries](../execution-model.md).

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/qualification.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: workflow_dispatch"]
    job_qualification["qualification"]
    event --> job_qualification
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| qualification | runner self-hosted, linux, x64, podman, kvm |  | default success condition | [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md), [`./scripts/Invoke-GitQualification.ps1`](../../scripts/Invoke-GitQualification.md) |

<!-- workflow-generated:end -->

## Scripts and effects

An optional shared resource-archive cache precedes preparation. Cache hits do not qualify the self-hosted runner or bypass resource hash verification.

Requires self-hosted Linux x64 labels podman and kvm, validates discovered project manifests and restores pinned external resources, then calls Invoke-GitQualification with QUIETCLI_QUALIFICATION_CONFIG. Qualification artifacts upload with always(). Internal sources use the checked-out Git revision and generated execution evidence, without a committed workspace source snapshot.

## Validation and limits

Invoke-GitQualification is deliberately unimplemented and fails closed. Runner labels declare prerequisites, not proof of an installed/working Podman/KVM or completed full qualification. This workflow is distinct from the normal GitHub-hosted CI.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
