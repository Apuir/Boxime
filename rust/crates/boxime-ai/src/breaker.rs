#[derive(Debug, Clone)]
pub struct CircuitBreaker {
    max_consecutive_timeouts: usize,
    consecutive: usize,
    open: bool,
}

impl Default for CircuitBreaker {
    fn default() -> Self {
        Self::new(5)
    }
}

impl CircuitBreaker {
    pub fn new(max_consecutive_timeouts: usize) -> Self {
        Self {
            max_consecutive_timeouts: max_consecutive_timeouts.max(1),
            consecutive: 0,
            open: false,
        }
    }
    pub fn is_open(&self) -> bool {
        self.open
    }
    pub fn record_timeout(&mut self) {
        self.consecutive = self.consecutive.saturating_add(1);
        self.open |= self.consecutive >= self.max_consecutive_timeouts;
    }
    pub fn record_hard_error(&mut self) {
        self.open = true;
    }
    pub fn record_success(&mut self) {
        self.consecutive = 0;
    }
    pub fn reset(&mut self) {
        self.open = false;
        self.consecutive = 0;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_explicit_reset_reenables() {
        let mut b = CircuitBreaker::default();
        for _ in 0..4 {
            b.record_timeout();
        }
        b.record_success();
        for _ in 0..4 {
            b.record_timeout();
        }
        assert!(!b.is_open());
        b.record_timeout();
        b.record_success();
        assert!(b.is_open());
        b.reset();
        assert!(!b.is_open());
        b.record_hard_error();
        assert!(b.is_open());
    }
}
