---
id: task-114
title: "LocalPrivacyShield: Password Manager Exclusion (ScreenCaptureKit/AX/OCR) & Automatic Secret Redaction"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - security
  - privacy
  - cua
  - screen-capture
priority: high
---

## Description

Add `LocalPrivacyShield` in `LocalBrainKit` and wire it across capture, AX, OCR, and page-reading pipelines so sensitive apps and secrets never enter LLM prompts, logs, or chat history across 100% Local, 100% Maple, and Hybrid modes:
1. Built-in password manager / credential vault exclusion list (`1Password`, `Bitwarden`, `Apple Passwords`, `KeePassXC`, `Dashlane`, `LastPass`, `NordPass`) excluded directly via `SCContentFilter(excludingApplications:)` and blocked from AX/OCR walks.
2. Deterministic secret redactor (`LocalPrivacyShield.redactSecrets(in:)`) masking API keys (`sk-`, `ghp_`, `gho_`, `AKIA`, `xoxb-`, `AIza`), Bearer tokens, JWTs, PEM private key blocks, SSNs, and Luhn-validated credit card numbers before any prompt or chat log is built.

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `LocalPrivacyShield` identifies password manager bundle IDs & app names (`isPrivacyExcludedApp`) and redacts API keys, JWTs, PEM blocks, Bearer tokens, SSNs, and Luhn-valid credit cards while leaving normal text and harmless numbers intact.
- [x] #2 `CompanionScreenCaptureUtility` excludes running privacy-excluded applications from `SCContentFilter(display:excludingWindows:)`.
- [x] #3 `DriveAgentRun` applies `LocalPrivacyShield.redactSecrets(in:)` before constructing prompts and refuses AX/screen observation of password managers.
- [x] #4 Unit tests cover all secret classes, Luhn false-positive resistance, password manager bundle/name matching, and zero TCC violations in `LocalBrainKit`.
<!-- AC:END -->
