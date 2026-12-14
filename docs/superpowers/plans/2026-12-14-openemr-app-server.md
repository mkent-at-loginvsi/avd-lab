# OpenEMR App Server Implementation Plan

> **For agentic workers:** use superpowers:executing-plans. Steps use checkboxes.

**Goal:** Optional `openemr/` stack (Ubuntu + Docker OpenEMR, peered to the AVD VNet), Semaphore deploy/destroy templates, unpark ordering.
**Architecture:** Mirrors `appliance/`: Terraform stack + thin Ansible deploy/destroy playbooks, own state `openemr.tfstate`, RG tagged `managed_by=semaphore`.
**Tech Stack:** Terraform (azurerm ~> 3.100, random ~> 3.6), Ansible, cloud-init, Docker Compose.
**Spec:** docs/superpowers/specs/2026-12-14-openemr-app-server-design.md

## Global Constraints
- VNet `10.80.0.0/16`, subnet `10.80.1.0/24`, server private IP `10.80.1.4`; AVD VNet `10.60.0.0/16`.
- Default size `Standard_D2s_v4`; Ubuntu 22.04 LTS; 443/22 from `admin_source_cidr`, 443 from AVD VNet.
- Peering to `vnet-avdlab-*` (tag `managed_by=semaphore`), both directions; `peer_to_avd` default true; `avd_vnet_id` override.
- Destroy takes no prompts. Templates use repo 1, inventory 1, environment 1.

## Review Focus
- No AVD VNet exists at deploy: fail with clear message (precondition), not a cryptic index error.
- AVD lab destroyed before OpenEMR: OpenEMR destroy must still succeed.
- Passwords with special characters must survive cloud-init/compose (use env file, quoted).
- Reboot after park/unpark: containers come back (`restart: unless-stopped`, Docker enabled).

### Task 1: Terraform stack
Files: create `openemr/terraform/{versions,variables,main,peering,outputs}.tf`, `templates/cloud-init.yml`.
- [ ] Write stack per spec; `terraform init -backend=false && terraform validate` passes.
- [ ] Commit.

### Task 2: Ansible playbooks
Files: create `openemr/ansible/{deploy,destroy}.yml` (same shape as appliance; `tf_state` = `openemr.tfstate`).
- [ ] `ansible-playbook --syntax-check` passes for both. Commit.

### Task 3: Unpark ordering
Files: modify `ansible/park.yml` (`dcs` also matches name containing `openemr`; rename to `first`).
- [ ] Syntax check; dry-run logic reviewed. Commit.

### Task 4: Docs + push + Semaphore templates
- [ ] README section; push to main; create templates `OpenEMR - Deploy` / `OpenEMR - Destroy` via API (copy ids from template 4/5).
