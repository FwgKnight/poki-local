//! Windows automation adapter skeleton behind the shared `Platform` trait (Phase 12).
//!
//! Honest status: NO automation capability is implemented. Every `perform` call returns
//! `PlatformError::Unsupported` (the explicit NotSupported answer). UI Automation and
//! accessibility inspection need a real Windows PC and the Windows crates; nothing here pretends
//! to launch apps, capture screens, inspect windows or send input.

use crate::traits::{Capability, Platform, PlatformError, PlatformKind};

/// Capabilities the Windows edition plans to implement through UI Automation and accessibility.
pub const PLANNED_AUTOMATION_CAPABILITIES: &[Capability] = &[
    Capability::AppLaunch,
    Capability::ScreenCapture,
    Capability::AccessibilityInspection,
    Capability::InputExecution,
    Capability::ResourceMonitoring,
];

/// Metadata describing one top-level window. Filled only by a real Windows implementation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WindowInfo {
    pub title: String,
    pub process_id: u32,
    pub bounds: (i32, i32, i32, i32),
}

/// Implementation state per capability. Never returns "supported" from this source skeleton.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AutomationStatus {
    /// The source skeleton exists; a real Windows UI Automation implementation is missing.
    NotSupported,
    /// Implemented and tested on a real Windows PC. Never returned by this skeleton.
    Implemented,
}

pub struct WindowsAutomationAdapter {
    // Kept private so no caller can claim a backend was linked when it was not.
    _private: (),
}

impl WindowsAutomationAdapter {
    pub fn new() -> Self {
        Self { _private: () }
    }

    /// True only when built for Windows with the UI Automation bindings linked. Always false in
    /// this source tree, including when the Rust tests run on Linux.
    pub fn ui_automation_linked(&self) -> bool {
        false
    }

    /// Explicit status for one capability.
    pub fn status(&self, capability: Capability) -> AutomationStatus {
        let _ = capability;
        AutomationStatus::NotSupported
    }

    /// The reason text shown to callers for a capability that is not implemented.
    pub fn requirement(&self, capability: Capability) -> &'static str {
        match capability {
            Capability::AppLaunch => "Not supported: launching apps needs Windows Shell APIs on a real Windows PC.",
            Capability::ScreenCapture => "Not supported: screen capture needs the Windows Graphics Capture API on a real Windows PC.",
            Capability::AccessibilityInspection => "Not supported: UI Automation tree inspection is not implemented yet; it needs the Windows UI Automation bindings on a real Windows PC.",
            Capability::InputExecution => "Not supported: keyboard and mouse input through UI Automation or SendInput is not implemented yet.",
            Capability::ResourceMonitoring => "Not supported: Windows memory and thermal counters are not implemented yet.",
            Capability::DeviceInfo => "Not supported: Windows device information is not implemented yet.",
            Capability::FileAccess => "Not supported: Windows file adapters are not implemented yet.",
            Capability::Notifications => "Not supported: Windows notifications are not implemented yet.",
            Capability::LocalStorage => "Not supported: use poki-core::store and settings_file directly for local storage.",
            Capability::ModelInference => "Not supported: local inference needs llama.cpp linked on a real Windows PC.",
            Capability::SecureCredentialStorage => "Not supported: Windows credential storage is not implemented yet.",
        }
    }

    /// Lists top-level windows through UI Automation. Not implemented: explicit error, never empty
    /// success (an empty list could be mistaken for "no windows").
    pub fn list_windows(&self) -> Result<Vec<WindowInfo>, PlatformError> {
        Err(PlatformError::Unsupported(Capability::AccessibilityInspection))
    }

    /// Reads the accessible elements of a window. Not implemented: explicit error.
    pub fn accessibility_tree(&self, _window: &WindowInfo) -> Result<Vec<String>, PlatformError> {
        Err(PlatformError::Unsupported(Capability::AccessibilityInspection))
    }
}

impl Default for WindowsAutomationAdapter {
    fn default() -> Self {
        Self::new()
    }
}

impl Platform for WindowsAutomationAdapter {
    fn kind(&self) -> PlatformKind {
        PlatformKind::Windows
    }

    /// Nothing is claimed as supported from the skeleton. A real Windows build must override this
    /// only for capabilities it implements and passes tests for.
    fn supports(&self, _capability: Capability) -> bool {
        false
    }

    fn perform(&self, capability: Capability) -> Result<(), PlatformError> {
        Err(PlatformError::Unsupported(capability))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn skeleton_never_claims_automation_and_returns_explicit_not_supported() {
        let adapter = WindowsAutomationAdapter::new();
        assert_eq!(adapter.kind(), PlatformKind::Windows);
        assert!(!adapter.ui_automation_linked(), "No Windows bindings are linked in this source tree");
        for capability in Capability::ALL {
            assert!(!adapter.supports(capability), "{capability:?} must not be claimed as supported");
            assert_eq!(
                adapter.perform(capability),
                Err(PlatformError::Unsupported(capability)),
                "{capability:?} must fail with explicit Unsupported, never Ok(())"
            );
            assert_eq!(adapter.status(capability), AutomationStatus::NotSupported);
            assert!(adapter.requirement(capability).contains("Not supported"), "{capability:?}");
            if PLANNED_AUTOMATION_CAPABILITIES.contains(&capability) {
                assert!(adapter.requirement(capability).contains("real Windows PC") || adapter.requirement(capability).contains("not implemented"));
            }
        }
        assert_eq!(PLANNED_AUTOMATION_CAPABILITIES.len(), 5);
    }

    #[test]
    fn list_windows_and_accessibility_tree_fail_explicitly() {
        let adapter = WindowsAutomationAdapter::default();
        assert_eq!(adapter.list_windows(), Err(PlatformError::Unsupported(Capability::AccessibilityInspection)));
        let window = WindowInfo { title: "Untitled".into(), process_id: 0, bounds: (0, 0, 0, 0) };
        assert_eq!(adapter.accessibility_tree(&window), Err(PlatformError::Unsupported(Capability::AccessibilityInspection)));
    }
}
