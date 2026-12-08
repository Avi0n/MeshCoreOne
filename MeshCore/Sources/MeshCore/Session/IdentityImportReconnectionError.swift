// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

/// Outcomes specific to the private-key exchange's admission and first response.
public enum IdentityImportReconnectionError: Error, Sendable {
  case uncertainResponseHistory
  case rejected(MeshCoreError)
}
