---
title: "Read a gate-chair verdict"
---

# Read a gate-chair verdict

The host invokes `gate-chair` during a consensus or harness review. Look at this stage when a reviewer’s finding survives, changes or disappears between the first review and verification.

## Find the evidence {#inputs}

The chair receives the plan or cumulative diff and the individual findings. It checks the cited passage or change, combines duplicate reports and writes the verified findings to `digest.md`. Each entry identifies the claim, severity, location and reviewers who raised it.

## Follow a finding through verification {#verdict}

Open a cited location and check whether it supports the claim. At round close the host receives `PASS` or `FINDINGS-REMAIN`, the digest or surviving entries, and any missing responses. A remaining Critical or Major finding keeps the round open for fixes. The host owns retries and commits. [Consensus and harness entry points](/docs/co-agent/commands/#co-agent-2)
