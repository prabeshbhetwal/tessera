#!/usr/bin/env bash
# Native checks of the window actor, split watchers and workspace recovery, with an isolated AX frame boundary:
# no desktop windows are moved.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/core-objects.sh
SCRATCH="${TESSERA_RELIABILITY_SCRATCH:-$CORE_SCRATCH}"
build_core "$SCRATCH" --jobs 2
xcrun swiftc -parse-as-library -swift-version 6 -I "$MODULES" \
  Tessera/Services/WindowService.swift Tessera/Services/WindowService+Anchoring.swift Tessera/Services/WindowService+Undo.swift Tessera/Services/WindowService+Redo.swift Tessera/Services/WindowService+Restore.swift Tessera/Services/UndoStepChanges.swift Tessera/Services/WindowService+PlacementHistory.swift \
  Tessera/Services/WindowService+Placement.swift Tessera/Services/WindowService+Visible.swift Tessera/Services/WindowService+Inspect.swift Tessera/Services/WindowService+Failures.swift Tessera/Services/WindowService+SizeLimits.swift Tessera/Services/WindowMutationContext.swift Tessera/Services/WindowTopology.swift \
  Tessera/Services/SPI+Workspaces.swift \
  Tessera/Services/WindowLifecycleMonitor.swift Tessera/Services/AX.swift Tessera/Services/AXWindowObservation.swift Tessera/Services/WindowUndoHistory.swift Tessera/Services/SPI.swift \
  Tessera/Services/DisplayService.swift Tessera/Services/SplitWatcher.swift Tessera/Services/SplitWatcher+Baseline.swift Tessera/Services/SplitWatcher+Save.swift \
  Tessera/Services/SplitWatchers.swift Tessera/Services/SplitWatchers+Rearm.swift Tessera/Services/SplitWatchers+ObstructedClose.swift \
  Tessera/Services/SplitWatchers+ClosePlan.swift Tessera/Services/SplitWatchers+Departures.swift \
  Tessera/Services/SplitWorkspaceStore.swift Tessera/Services/SplitWatchers+Contexts.swift Tessera/Services/SplitWatchers+Resume.swift \
  Tessera/Services/SplitWatchers+Startup.swift Tessera/Services/SplitWatchers+Pause.swift Tessera/Services/SplitWatchers+Notifications.swift \
  Tessera/Services/SplitWatchers+Manual.swift Tessera/Services/SplitWatchers+Rollback.swift Tessera/Services/SplitWatchers+Redo.swift \
  Tessera/Services/SplitWatchers+Configuration.swift Tessera/Services/SplitWatchers+Convergence.swift Tessera/Services/WindowLayoutPolicy.swift \
  Tessera/Services/SplitWatchers+Solo.swift Tessera/Services/SplitWatchers+Fill.swift Tessera/Services/SplitWatchers+StoppedFill.swift Tessera/Services/SplitWatchers+Abandon.swift Tessera/Services/HandPause.swift Tessera/Services/SplitWatchers+MouseWait.swift Tessera/Services/SplitWatchers+Rescan.swift Tessera/Services/TesseraSettings+LearnedFrames.swift Tessera/Services/SplitWatchers+Join.swift Tessera/Services/SplitWatchers+JoinLook.swift Tessera/Services/SplitWatchers+Presence.swift Tessera/Services/MinimisedWindows.swift \
  Tessera/Services/WindowService+Desk.swift Tessera/Services/DeskRecorder.swift Tessera/Services/DeskFile.swift Tessera/Services/WindowDragWatch.swift Tessera/Services/WindowFacts.swift Tessera/Services/WindowService+Together.swift Tessera/Help/HelpEvent+App.swift Tessera/Help/CommandExecutor+HelpEvents.swift Tessera/Help/HelpCenter.swift Tessera/Help/HelpCenter+Actions.swift Tessera/Help/HelpInterruptions.swift \
  Tessera/App/SettingsModel.swift Tessera/App/RestoredDesk.swift Tessera/App/CommandBridge.swift Tessera/App/CommandCommit.swift Tessera/App/SnapPreviewFollower.swift Tessera/App/CommandExecutor*.swift \
  scripts/verify-window-reliability.swift scripts/verify-split-lifecycle.swift scripts/verify-pending-split-lifecycle.swift scripts/verify-display-placement.swift scripts/verify-window-context.swift scripts/verify-workspace-recovery.swift \
  scripts/verify-obstructed-close.swift scripts/verify-recovery-retries.swift scripts/verify-reserved-tiles.swift scripts/verify-snap-vacancies.swift scripts/verify-snap-settlement.swift scripts/verify-vacancy-identity.swift \
  scripts/verify-window-policies.swift scripts/verify-workspace-transactions.swift scripts/verify-close-priority.swift scripts/verify-close-gaps.swift scripts/verify-constrained-row.swift scripts/verify-compact-tiling.swift scripts/verify-snap-balancing.swift scripts/verify-split-reopen.swift scripts/verify-solo-layout.swift \
  scripts/verify-executor-fixture.swift scripts/verify-paused-tiling.swift scripts/verify-layouts.swift scripts/verify-desk-recorder.swift scripts/verify-desk-history.swift scripts/verify-desk-presses.swift scripts/verify-desk-file.swift scripts/verify-arrange-by-hand.swift scripts/verify-snap-preview.swift scripts/verify-snap-following.swift scripts/verify-snap-apps.swift scripts/verify-undo-learning.swift scripts/verify-placement-undo.swift scripts/verify-undo-races.swift scripts/verify-redo.swift scripts/verify-redo-limits.swift scripts/verify-redo-presses.swift scripts/verify-redo-care.swift scripts/verify-redo-steps.swift scripts/verify-redo-layouts.swift scripts/verify-command-takeover.swift scripts/verify-saved-splits.swift scripts/verify-blocked-recovery.swift scripts/verify-held-mouse.swift scripts/verify-mouse-during-move.swift scripts/verify-drag-limits.swift scripts/verify-idle-checks.swift scripts/verify-help-outcomes.swift scripts/verify-help-reports.swift \
  Tessera/Services/WindowDragMonitor.swift Tessera/Services/DragCancellation.swift Tessera/Services/SystemTiling.swift Tessera/Services/WindowService+Drag.swift Tessera/App/WindowDragController.swift \
  Tessera/Overlay/HexColor.swift Tessera/Overlay/VoiceOverAnnouncement.swift scripts/verify-drag-hand.swift scripts/verify-drag-cost.swift scripts/verify-drag-review.swift scripts/verify-drag-newer.swift scripts/verify-drag-last.swift scripts/verify-drag-recovery.swift scripts/verify-drag-fill.swift scripts/verify-window-drags.swift \
  "${CORE_OBJECTS[@]}" -o "$SCRATCH/verify-window-reliability"
"$SCRATCH/verify-window-reliability"
