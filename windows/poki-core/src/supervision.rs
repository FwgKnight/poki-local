//! Helper process supervision rules for the Windows edition (turn 9, Job 3).
//! Status: IMPLEMENTED_UNVERIFIED. Rules are pure and tested on Linux; no process is started by
//! this module. Any future worker (OCR, SQLite helper, inference worker) must follow these rules.
//! The app stays self-contained: the user never starts Python, Node, Rust, servers or Ollama.

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HelperPolicy {
    pub name: String,
    /// Start automatically when the app starts. Always true.
    pub auto_start: bool,
    /// Window is hidden. Always true.
    pub hidden: bool,
    pub health_check_seconds: u32,
    pub max_restarts: u32,
    /// At most one instance of each helper may run. Always true.
    pub single_instance: bool,
    /// Restart delay grows up to this many seconds to avoid restart loops.
    pub max_restart_backoff_seconds: u32,
    /// Stop the helper when the app exits unless the owner enabled background mode.
    pub stop_on_app_exit_unless_background: bool,
}

impl HelperPolicy {
    pub fn standard(name: &str) -> Self {
        Self {
            name: name.into(),
            auto_start: true,
            hidden: true,
            health_check_seconds: 5,
            max_restarts: 3,
            single_instance: true,
            max_restart_backoff_seconds: 30,
            stop_on_app_exit_unless_background: true,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HelperState {
    Stopped,
    Starting,
    Running,
    Unhealthy { consecutive_failures: u32 },
    Restarting { attempt: u32 },
    Failed { reason: String },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HelperSupervisor {
    pub policy: HelperPolicy,
    pub state: HelperState,
    pub restarts: u32,
    pub background_mode: bool,
}

impl HelperSupervisor {
    pub fn new(policy: HelperPolicy) -> Self {
        Self { policy, state: HelperState::Stopped, restarts: 0, background_mode: false }
    }

    /// Starts the helper once. A duplicate start request while running is refused.
    pub fn start(&mut self) -> Result<(), String> {
        match self.state {
            HelperState::Running | HelperState::Starting => Err(format!("{} is already running; no duplicate instance is started", self.policy.name)),
            HelperState::Failed { .. } if self.restarts >= self.policy.max_restarts => Err(format!("{} reached the restart limit ({}); starting is refused until the app restarts", self.policy.name, self.policy.max_restarts)),
            _ => {
                self.state = HelperState::Running;
                Ok(())
            }
        }
    }

    pub fn health_check(&mut self, healthy: bool) -> Result<(), String> {
        match self.state.clone() {
            HelperState::Running if healthy => {
                self.state = HelperState::Running;
                Ok(())
            }
            HelperState::Running => {
                let failures = 1;
                self.state = HelperState::Unhealthy { consecutive_failures: failures };
                self.schedule_restart()
            }
            HelperState::Unhealthy { consecutive_failures } if !healthy => {
                self.state = HelperState::Unhealthy { consecutive_failures: consecutive_failures + 1 };
                self.schedule_restart()
            }
            HelperState::Unhealthy { .. } => {
                self.state = HelperState::Running;
                Ok(())
            }
            _ => Err(format!("{} is not running; health check skipped", self.policy.name)),
        }
    }

    fn schedule_restart(&mut self) -> Result<(), String> {
        if self.restarts >= self.policy.max_restarts {
            self.state = HelperState::Failed { reason: format!("unhealthy after {} restart attempts", self.restarts) };
            return Err(format!("{} failed after {} restarts; not restarting again", self.policy.name, self.restarts));
        }
        self.restarts += 1;
        self.state = HelperState::Restarting { attempt: self.restarts };
        self.state = HelperState::Running;
        Ok(())
    }

    pub fn restart_backoff_seconds(&self) -> u32 {
        let attempt = self.restarts.max(1);
        let delay = self.policy.health_check_seconds.saturating_mul(2u32.saturating_pow(attempt.saturating_sub(1).min(8)));
        delay.min(self.policy.max_restart_backoff_seconds)
    }

    /// Called when the app is closing. Returns true when the helper must be stopped now.
    pub fn stop_on_app_exit(&mut self) -> bool {
        if self.background_mode {
            return false;
        }
        self.state = HelperState::Stopped;
        true
    }

    /// Releases the helper. Safe to call in any state.
    pub fn stop(&mut self) {
        self.state = HelperState::Stopped;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn standard_policy_is_auto_hidden_single_instance_and_stops_on_exit() {
        let policy = HelperPolicy::standard("ocr-helper");
        assert!(policy.auto_start);
        assert!(policy.hidden);
        assert!(policy.single_instance);
        assert!(policy.stop_on_app_exit_unless_background);
        let mut supervisor = HelperSupervisor::new(policy);
        supervisor.start().unwrap();
        assert_eq!(supervisor.state, HelperState::Running);
        assert!(supervisor.start().is_err(), "A second instance is refused");
        assert!(supervisor.stop_on_app_exit());
        assert_eq!(supervisor.state, HelperState::Stopped);
    }

    #[test]
    fn unhealthy_helper_restarts_with_backoff_then_stops_at_the_limit() {
        let mut supervisor = HelperSupervisor::new(HelperPolicy::standard("worker"));
        supervisor.start().unwrap();
        for attempt in 1..=3 {
            supervisor.health_check(false).unwrap();
            assert_eq!(supervisor.restarts, attempt);
            assert_eq!(supervisor.state, HelperState::Running);
            assert!(supervisor.restart_backoff_seconds() >= 5);
            assert!(supervisor.restart_backoff_seconds() <= 30);
        }
        let error = supervisor.health_check(false).unwrap_err();
        assert!(error.contains("not restarting again"));
        assert!(matches!(supervisor.state, HelperState::Failed { .. }));
        assert!(supervisor.start().is_err(), "No start after the restart limit");
    }

    #[test]
    fn background_mode_keeps_helper_running_only_when_owner_enables_it() {
        let mut supervisor = HelperSupervisor::new(HelperPolicy::standard("worker"));
        supervisor.background_mode = true;
        supervisor.start().unwrap();
        assert!(!supervisor.stop_on_app_exit());
        assert_eq!(supervisor.state, HelperState::Running);
        supervisor.background_mode = false;
        assert!(supervisor.stop_on_app_exit());
        assert_eq!(supervisor.state, HelperState::Stopped);
    }

    #[test]
    fn health_check_on_stopped_helper_is_an_explicit_error() {
        let mut supervisor = HelperSupervisor::new(HelperPolicy::standard("worker"));
        assert!(supervisor.health_check(true).is_err());
        assert_eq!(supervisor.restarts, 0);
    }
}
