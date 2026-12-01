---
version: 2
name: cross-cutting-persistence-abc123
description: "Persistence goes through the repository layer"
metadata:
  actual:
    adr_id: 11111111-2222-3333-4444-555555555555
    status: accepted
  scope:
    root: .
    paths:
      - src/**
---

# Persistence goes through the repository layer

Scope: applies to `src/**`.

### Rules
- **R-001** MUST: route all persistence through src/persistence/repository.ts.
