# OpenAPI Sandbox/Live Two-Mode Account Model

This directory contains the definitive product specifications for the **Sandbox/Live two-mode account model** across OElite products.

## Specifications

| Specification | Description | Version | Status |
|---|---|---|---|
| [M2M-SANDBOX-LIVE-MODEL.md](M2M-SANDBOX-LIVE-MODEL.md) | The original M2M-specific specification for products like Origin Auth, Apex Billing, Orion, and Kortex. | 1.0.0-draft | Draft (pending Marcus + Ethan review) |
| [OPEN-API-SANDBOX-LIVE-MODEL.md](OPEN-API-SANDBOX-LIVE-MODEL.md) | The generalized specification for **ALL Open/public API applications**, including non-M2M products like those in the Venus family and future products. | 2.0.0-draft | Draft (pending Marcus + Emma review) |

## Overview

The **Sandbox/Live two-mode account model** is a standardized approach to account provisioning and capability management for OElite products that offer Open/public APIs. It ensures:

- **Zero human steps** for initial provisioning (Sandbox mode).
- **Human-initiated activation** for Live mode, ensuring accountability and compliance.
- **Additive capability unlock** when transitioning from Sandbox to Live mode.
- **Never-delete data retention** across transitions.
- **Configurable per-product activation checklists** for Live mode.

## Key Concepts

- **Sandbox Mode**: Immediate, full-ops capability for third-party systems to complete onboarding and integration without human intervention.
- **Live Mode**: Additive capability unlock requiring a human portal activation ceremony.
- **Two-Mode Lifecycle**: Provisioned → Sandbox → Live (optional human activation).
- **Never-Delete Data Retention**: All data, credentials, and history are retained across transitions.
- **Per-Mode Capability Model**: Sandbox and Live modes have distinct capability ceilings and access controls.

## Related Documentation

- `1_dotNet_coding_standards/19-M2M-INTEGRATION-STANDARD.md` — Normative parent for M2M products.
- `1_dotNet_coding_standards/20-SANDBOX-LIVE-MODE-STANDARD.md` — Engineering standard for all public-API platforms.
- `agents/skills/sandbox-live-mode-standard/SKILL.md` — Loadable skill for sandbox/live mode implementation.
- `agents/skills/m2m-product-standard/SKILL.md` — Loadable skill for M2M product work.

## Usage

- **For M2M products**: Use [M2M-SANDBOX-LIVE-MODEL.md](M2M-SANDBOX-LIVE-MODEL.md) as the authoritative specification.
- **For non-M2M Open/public API applications**: Use [OPEN-API-SANDBOX-LIVE-MODEL.md](OPEN-API-SANDBOX-LIVE-MODEL.md) as the authoritative specification.

## Review Status

- **M2M-SANDBOX-LIVE-MODEL.md**: Pending review by Marcus and Ethan.
- **OPEN-API-SANDBOX-LIVE-MODEL.md**: Pending review by Marcus and Emma.

---
