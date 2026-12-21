package version

import (
	"fmt"
	"strings"
)

// Direction identifies the kind of version transition.
type Direction string

const (
	DirectionUpgrade   Direction = "upgrade"
	DirectionDowngrade Direction = "downgrade"
	DirectionReinstall Direction = "reinstall"
)

// TransitionRequest describes a requested upgrade, downgrade, or reinstall operation.
type TransitionRequest struct {
	CurrentVersion        string
	TargetVersion         string
	Platform              string // "android", "windows", "linux", "web"
	CurrentDriftSchema    int
	TargetDriftSchema     int
	CurrentAuthSchema     int
	TargetAuthSchema      int
	CurrentAPIVersion     int
	TargetAPIVersion      int
	TargetAvailable       bool
	TargetHasChecksum     bool
	TargetBreaking        bool
	TargetMinCompatFrom   string
	ReversibleMigrations  bool
	ExplicitConfirmBackup bool
}

// CompatibilityReport captures the full safety evaluation of a version transition.
type CompatibilityReport struct {
	Allowed                    bool      `json:"allowed"`
	Direction                  Direction `json:"direction"`
	CurrentVersion             string    `json:"current_version"`
	TargetVersion              string    `json:"target_version"`
	Platform                   string    `json:"platform,omitempty"`
	RequiresBackup             bool      `json:"requires_backup"`
	RequiresExplicitConfirm    bool      `json:"requires_explicit_confirmation"`
	DatabaseRollbackRequired   bool      `json:"database_rollback_required"`
	PlatformReinstallRequired  bool      `json:"platform_reinstall_required"`
	Blockers                   []string  `json:"blockers,omitempty"`
	Warnings                   []string  `json:"warnings,omitempty"`
	RecoveryInstructions       string    `json:"recovery_instructions,omitempty"`
}

// EvaluateTransition verifies whether upgrading, downgrading, or reinstalling from
// CurrentVersion to TargetVersion is technically safe.
// It never assumes a numerically lower version is automatically compatible.
func EvaluateTransition(req TransitionRequest) (CompatibilityReport, error) {
	cur, err := ParseSemVer(req.CurrentVersion)
	if err != nil {
		return CompatibilityReport{}, fmt.Errorf("invalid current version: %w", err)
	}
	tgt, err := ParseSemVer(req.TargetVersion)
	if err != nil {
		return CompatibilityReport{}, fmt.Errorf("invalid target version: %w", err)
	}

	report := CompatibilityReport{
		Allowed:        true,
		CurrentVersion: cur.String(),
		TargetVersion:  tgt.String(),
		Platform:       strings.ToLower(strings.TrimSpace(req.Platform)),
	}

	cmp := tgt.Compare(cur)
	switch {
	case cmp > 0:
		report.Direction = DirectionUpgrade
	case cmp < 0:
		report.Direction = DirectionDowngrade
	default:
		report.Direction = DirectionReinstall
	}

	if !req.TargetAvailable {
		report.Allowed = false
		report.Blockers = append(report.Blockers, fmt.Sprintf("target release %s is not available for download or restore", tgt.String()))
		return report, nil
	}

	if !req.TargetHasChecksum {
		report.Warnings = append(report.Warnings, fmt.Sprintf("target release %s has no recorded SHA-256 checksum; integrity cannot be cryptographically verified", tgt.String()))
	}

	// API version incompatibility check (both directions).
	if req.CurrentAPIVersion > 0 && req.TargetAPIVersion > 0 && req.TargetAPIVersion != req.CurrentAPIVersion {
		report.Allowed = false
		report.Blockers = append(report.Blockers, fmt.Sprintf("API version mismatch: current API v%d vs target API v%d", req.CurrentAPIVersion, req.TargetAPIVersion))
	}

	// Upgrade checks.
	if report.Direction == DirectionUpgrade {
		if req.TargetBreaking {
			report.RequiresBackup = true
			report.RequiresExplicitConfirm = true
			report.Warnings = append(report.Warnings, fmt.Sprintf("release %s contains breaking changes (review migration and auth notes before upgrading)", tgt.String()))
		}
		if req.TargetMinCompatFrom != "" {
			minFrom, err := ParseSemVer(req.TargetMinCompatFrom)
			if err == nil && cur.Compare(minFrom) < 0 {
				report.Warnings = append(report.Warnings, fmt.Sprintf("upgrading from %s skips minimum direct compatibility baseline %s; re-authentication or data migration may be required", cur.String(), minFrom.String()))
				report.RequiresBackup = true
			}
		}
		if req.TargetDriftSchema > req.CurrentDriftSchema || req.TargetAuthSchema > req.CurrentAuthSchema {
			report.RequiresBackup = true
		}
		return report, nil
	}

	// Reinstall checks.
	if report.Direction == DirectionReinstall {
		report.RequiresBackup = true
		report.Warnings = append(report.Warnings, fmt.Sprintf("reinstalling same version %s; backup recommended before proceeding", tgt.String()))
		return report, nil
	}

	// Downgrade checks (strict safety gates).
	report.RequiresBackup = true
	report.RequiresExplicitConfirm = true

	// Cross-major downgrade requires explicit manual verification and backup.
	if cur.Major.Cmp(tgt.Major) > 0 {
		report.Warnings = append(report.Warnings, fmt.Sprintf("cross-major downgrade from %s to %s crosses breaking architecture/security boundaries", cur.String(), tgt.String()))
		if !req.ExplicitConfirmBackup {
			report.Allowed = false
			report.Blockers = append(report.Blockers, fmt.Sprintf("cross-major downgrade from %s to %s requires verified backup and explicit confirmation", cur.String(), tgt.String()))
		}
	}

	// Client Drift schema downgrade safety.
	if req.CurrentDriftSchema > req.TargetDriftSchema {
		report.DatabaseRollbackRequired = true
		if !req.ReversibleMigrations {
			report.Allowed = false
			report.Blockers = append(report.Blockers, fmt.Sprintf("irreversible client Drift schema downgrade: installed schema v%d > target schema v%d", req.CurrentDriftSchema, req.TargetDriftSchema))
			report.RecoveryInstructions = "Restore a pre-upgrade database backup matching the target schema version before installing the older client."
		} else {
			report.Warnings = append(report.Warnings, fmt.Sprintf("client Drift schema will roll back from v%d to v%d using a verified backup", req.CurrentDriftSchema, req.TargetDriftSchema))
		}
	}

	// Backend auth/SQLite schema downgrade safety.
	if req.CurrentAuthSchema > req.TargetAuthSchema {
		report.DatabaseRollbackRequired = true
		if !req.ReversibleMigrations {
			report.Allowed = false
			report.Blockers = append(report.Blockers, fmt.Sprintf("irreversible backend SQLite schema downgrade: installed auth schema v%d > target auth schema v%d", req.CurrentAuthSchema, req.TargetAuthSchema))
			report.RecoveryInstructions = "Use POST /api/v1/system/updates/rollback with a pre-upgrade snapshot taken before the schema upgrade, or manually restore ./data/release_snapshots/<id>/."
		} else {
			report.Warnings = append(report.Warnings, fmt.Sprintf("backend auth schema will roll back from v%d to v%d using a verified backup", req.CurrentAuthSchema, req.TargetAuthSchema))
		}
	}

	// Android OS package manager blocks in-place versionCode downgrades.
	if report.Platform == "android" {
		report.PlatformReinstallRequired = true
		report.Warnings = append(report.Warnings, "Android PackageInstaller blocks in-place downgrades when versionCode is lower; use 'adb install -r -d <apk>' or backup data, uninstall, and install the older APK.")
		if report.RecoveryInstructions == "" {
			report.RecoveryInstructions = "Sync/back up local Drift data, verify the target APK SHA-256, then either run 'adb install -r -d lifeos-<ver>.apk' or uninstall and install the target APK."
		}
	}

	if report.RecoveryInstructions == "" {
		report.RecoveryInstructions = "Restore the pre-downgrade snapshot created under ./data/release_snapshots/ (backend) or rollback/<version>/ (Windows client) if startup fails."
	}

	return report, nil
}
